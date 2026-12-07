import Foundation
import Testing
@testable import MaterialLibrary

struct TitleGroupingTests {
    private struct Fixture {
        var ledger = LibraryLedger()

        mutating func add(_ path: String, title: String = "", version: String = "",
                          favorite: Bool = false, manual: Bool = false) {
            let work = Work(title: title)
            let edition = Edition(workID: work.id, version: version, favorite: favorite)
            let file = FileAsset(editionID: edition.id, url: URL(filePath: "/fixture/\(path)"),
                                 identity: path, locations: [UUID(): path], modified: nil, manual: manual)
            ledger.works[work.id] = work
            ledger.editions[edition.id] = edition
            ledger.assets[file.id] = file
        }

        var index: LibraryIndex { LibraryIndex(ledger: ledger, cache: LibraryCache()) }
    }

    @Test func groupsFormatsForDisplayOnly() throws {
        var f = Fixture()
        f.add("教材.songproj")
        f.add("教材.docx")
        f.add("教材.pdf")
        let index = f.index
        let groups = try index.displayGroups("")
        let group = try #require(groups.first)
        #expect(groups.count == 1 && group.title == "教材")
        #expect(group.rows.map(\.title) == ["教材.pdf", "教材.docx", "教材.songproj"])
        #expect(group.id == group.rows.first?.id)
        let individual = try index.displayGroups("", grouped: false)
        #expect(individual.allSatisfy { $0.rows.count == 1 })
        #expect(try individual.map(\.id) == index.search("").map(\.id))
        #expect(Set(individual.map(\.id)) == Set(group.rows.map(\.id)))
    }

    @Test func ambiguityIsCheckedAfterFiltering() throws {
        var f = Fixture()
        f.add("同名.pdf", favorite: true)
        f.add("控え/同名.pdf")
        f.add("同名.doc", favorite: true)
        f.add("同名.songproj", favorite: true)
        let index = f.index
        #expect(try index.displayGroups("").count == 4)
        let favorites = try index.displayGroups("", scope: .favorites)
        #expect(favorites.count == 1 && favorites.first?.rows.count == 3)
        let word = try index.displayGroups(".doc")
        #expect(word.flatMap(\.rows).map(\.title) == ["同名.doc"])
        f.add("同名.docx")
        #expect(try f.index.displayGroups(".doc").count == 2)
    }

    @Test func preservesManualOrganizationAndDistinctVersions() throws {
        var f = Fixture()
        f.add("曲.pdf", title: "曲")
        f.add("曲.docx")
        f.add("別曲.pdf", version: "授業用")
        f.add("別曲.songproj")
        f.add("手動.doc", manual: true)
        f.add("手動.pdf")
        f.add("ソ連国歌-1977年版.pdf")
        f.add("ソ連国歌-短縮版.docx")
        f.add("ソ連国歌.songproj")
        let groups = try f.index.displayGroups("")
        #expect(groups.count == 9 && groups.allSatisfy { $0.rows.count == 1 })
    }

    @Test func onlyABareProjectAnchorsExportSuffixes() throws {
        var f = Fixture()
        f.add("見本_原文併記.pdf")
        f.add("見本_歌唱練習.docx")
        #expect(try f.index.displayGroups("").count == 2)
        f.add("見本.songproj")
        let groups = try f.index.displayGroups("")
        #expect(groups.count == 1 && groups.first?.title == "見本")
        #expect(groups.first?.rows.map(\.title) == ["見本_原文併記.pdf", "見本_歌唱練習.docx", "見本.songproj"])
        #expect(try f.index.displayGroups("見本_").count == 2)
    }

    @Test func retainsVersionAfterWorksheetLabelAndPrefersAnExactProjectName() throws {
        var f = Fixture()
        f.add("見本.songproj")
        f.add("見本_原文併記_22行.pdf")
        f.add("見本_22行.songproj")
        let shortened = try #require(f.index.displayGroups("").first { $0.title == "見本_22行" })
        #expect(shortened.rows.map(\.title) == ["見本_原文併記_22行.pdf", "見本_22行.songproj"])
        f.add("見本_原文併記_22行.songproj")
        let exact = try #require(f.index.displayGroups("").first { $0.title == "見本_原文併記_22行" })
        #expect(exact.rows.map(\.title) == ["見本_原文併記_22行.pdf", "見本_原文併記_22行.songproj"])
    }
}
