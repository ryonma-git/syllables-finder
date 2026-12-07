import Foundation
import Testing
@testable import MaterialLibrary

struct LibrarySearchTests {
    private struct Fixture {
        var ledger = LibraryLedger()
        var cache = LibraryCache()
        let root = UUID()

        @discardableResult
        mutating func add(_ path: String, title: String = "", version: String = "", aliases: [String] = [],
                          language: String = "", favorite: Bool = false, recent: Date? = nil,
                          collections: Set<UUID> = []) -> UUID {
            let work = Work(title: title, aliases: aliases)
            let edition = Edition(workID: work.id, version: version, language: language,
                                  favorite: favorite, recent: recent, collections: collections)
            let file = FileAsset(editionID: edition.id, url: URL(filePath: "/fixture/\(path)"),
                                 identity: UUID().uuidString, locations: [root: path], modified: .now)
            ledger.works[work.id] = work
            ledger.editions[edition.id] = edition
            ledger.assets[file.id] = file
            return edition.id
        }

        var index: LibraryIndex { LibraryIndex(ledger: ledger, cache: cache) }
    }

    @Test func japaneseFileNamesAndShortLiteralTokens() throws {
        var fixture = Fixture()
        let soviet = fixture.add("2026-11-27/世界の歌/ソ連国歌-1977年版.pdf")
        let russian = fixture.add("2026-11-27/世界の歌/ロシア国歌-発音確認版.pdf")
        let copy = fixture.add("控え/ソ連国歌-1977年版.pdf")
        let short = fixture.add("旧版/ソ連国歌-短縮版.pdf")
        let index = fixture.index
        let rows = try index.search("ソ連")
        #expect(Set(rows.map(\.id)) == [soviet, copy, short])
        #expect(rows.allSatisfy { $0.match.contains("ファイル名") && $0.language == "不明" })
        #expect(try index.search("連").count == 3)
        #expect(try index.search("連国歌-1977").count == 2)
        #expect(try index.search("ソ連 １９７７").first?.title == "ソ連国歌-1977年版.pdf")
        #expect(try index.search("ロシア").map(\.id) == [russian])
        #expect(try index.search("ソ連 発音").isEmpty)
        #expect(try index.search("USSR").isEmpty)
        #expect(try index.search("ソビエト").isEmpty)
    }

    @Test func searchOnlyFoldsWidthCaseWhitespaceAndCanonicalComposition() throws {
        var fixture = Fixture()
        let id = fixture.add("Sheet 100%_'.doc", title: "ソ連国歌", version: "1977年版",
                             aliases: ["ソビエト", "USSR", "СССР", "École", "ガイド", "Blue Moon"])
        let index = fixture.index
        for term in ["ソビエト", "UssR", "ＵｓＳＲ", "ссср", "E\u{301}COLE", "ｶﾞｲﾄﾞ", "Blue　　MOON"] {
            let result = try index.search(term)
            #expect(result.map(\.id) == [id])
            #expect(result.first?.match.contains("別名") == true)
        }
        for term in ["CCCP", "Ecole", "' OR 1=1 --", ".*", "%Z", "ソビエト -1977"] {
            #expect(try index.search(term).isEmpty)
        }
        #expect(try index.search("%_'").first?.formats == "Word")
        let row = try #require(index.search("  ソ連　 \t１９７７ ").first)
        #expect(row.match.contains("曲名") && row.match.contains("版名"))
        #expect(row.title == "ソ連国歌" && row.version == "1977年版")
    }

    @Test func ranksPrimaryFieldsAheadOfClassificationAndScopesByEdition() throws {
        var fixture = Fixture()
        let grade = UUID(), event = UUID()
        fixture.ledger.collections = [grade: "５年", event: "行事"]
        let classified = fixture.add("A.pdf", language: "行事", recent: .now, collections: [event])
        let partial = fixture.add("B.pdf", title: "冬の行事", favorite: true, collections: [grade, event])
        let prefix = fixture.add("行事一覧.docx")
        let exact = fixture.add("D.songproj", aliases: ["行事"], recent: .distantPast)
        let index = fixture.index
        #expect(try index.search("行事").map(\.id) == [exact, prefix, partial, classified])
        #expect(try index.search("", scope: .collection(grade)).map(\.id) == [partial])
        #expect(try index.search("5年", scope: .collection(event)).map(\.id) == [partial])
        #expect(try index.search("", scope: .favorites).map(\.id) == [partial])
        #expect(try index.search("", scope: .recent).map(\.id) == [classified, exact])
        #expect(try index.search("", scope: .source(fixture.root)).count == 4)
        #expect(try index.search("", scope: .source(UUID())).isEmpty)
        #expect(try index.search("行事", sort: .title).first?.id == classified)
    }

    @Test func groupedFilesAndStaleCacheRespectCurrentMetadata() throws {
        var fixture = Fixture()
        let edition = fixture.add("手元.pdf", aliases: ["旧名称"])
        let id = try #require(fixture.ledger.editions[edition]?.workID)
        let otherRoot = UUID()
        let file = FileAsset(editionID: edition, url: URL(filePath: "/fixture/編集.songproj"),
                             identity: "second", locations: [otherRoot: "編集.songproj"], modified: nil)
        fixture.ledger.assets[file.id] = file
        fixture.cache.metadata[file.id] = LibraryMetadata(title: "原題", language: "fr")
        fixture.cache.keys = fixture.index.keys
        let old = fixture.index
        #expect(try old.search("旧名称 フランス語").first?.language == "フランス語")
        #expect(try old.search("原題 手元 編集", scope: .source(otherRoot)).first?.assetIDs.count == 2)
        fixture.ledger.works[id]?.aliases = ["新名称"]
        fixture.ledger.editions[edition]?.language = "和語"
        fixture.cache.metadata[file.id]?.title = "原題変更後"
        let current = fixture.index
        #expect(try current.search("旧名称").isEmpty)
        #expect(try current.search("フランス語").isEmpty)
        #expect(try current.search("新名称 和語 変更後").map(\.id) == [edition])
        fixture.cache = LibraryCache()
        #expect(try fixture.index.search("新名称").map(\.id) == [edition])
    }

    @Test func cancelledSearchDoesNotPublishResults() async throws {
        var fixture = Fixture()
        fixture.add("教材.pdf")
        let index = fixture.index
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try index.search("教材")
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
