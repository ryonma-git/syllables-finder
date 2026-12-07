import CryptoKit
import Foundation
import SongCore
import Testing
@testable import MaterialLibrary

struct ScannerTests {
    private let fm = FileManager.default

    private func fixture() throws -> URL {
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    @discardableResult
    private func put(_ name: String, in base: URL, data: Data = Data("検証用".utf8)) throws -> URL {
        let url = base.appendingPathComponent(name, isDirectory: false)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func scan(_ source: LibrarySource) throws -> ScanResult {
        try LibraryScanner.scan(source, previous: [:], isOpen: { _ in false })
    }

    private func snapshot(_ base: URL) throws -> [String: String] {
        var result = [String: String]()
        for path in try fm.subpathsOfDirectory(atPath: base.path) {
            let url = base.appendingPathComponent(path)
            let attrs = try fm.attributesOfItem(atPath: url.path)
            let type = try #require(attrs[.type] as? FileAttributeType)
            let date = try #require(attrs[.modificationDate] as? Date)
            let hash = type == .typeRegular ? String(describing: SHA256.hash(data: try Data(contentsOf: url))) : type.rawValue
            result[path] = "\(date.timeIntervalSince1970) \(hash)"
        }
        return result
    }

    @Test func scopedScanPreservesFilesAndSeparatesCopies() throws {
        let base = try fixture()
        defer { try? fm.removeItem(at: base) }
        let root = base.appendingPathComponent("登録", isDirectory: true)
        let named = ["2026-11-27/世界の歌/ソ連国歌-1977年版.pdf",
                     "2026-11-27/世界の歌/ロシア国歌-発音確認版.pdf",
                     "控え/ソ連国歌-1977年版.pdf", "旧版/ソ連国歌-短縮版.pdf", "資料.docx", "旧資料.doc"]
        for path in named { try put(path, in: root) }
        for path in [".hidden.pdf", "~$資料.docx", "Backups.backupdb/除外.pdf", "別アプリ.app/Contents/除外.pdf",
                     "原本.songproj/source/添付.pdf", "原本.songproj/source/添付.docx"] {
            try put(path, in: root)
        }
        var song = SongDocument()
        song.metadata = .init(title: "同名のテスト", sourceLanguage: "ja")
        let payload = try song.encoded()
        for name in ["原本", "複製"] { try put("\(name).songproj/document.json", in: root, data: payload) }
        song.metadata.title = "変更したテスト"
        try put("分岐.songproj/document.json", in: root, data: song.encoded())
        try put("破損.songproj/document.json", in: root)
        try put("将来.songproj/document.json", in: root, data: Data(#"{"schemaVersion":999}"#.utf8))
        let outside = try put("別の場所/資料.pdf", in: base)
        let alias = root.appendingPathComponent("エイリアス.pdf")
        try URL.writeBookmarkData(outside.bookmarkData(options: .suitableForBookmarkFile),
                                  to: alias)
        let link = root.appendingPathComponent("リンク.pdf")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("他の場所"), withDestinationURL: outside.deletingLastPathComponent())
        let unsafe = root.appendingPathComponent("不正.songproj", isDirectory: true)
        try fm.createDirectory(at: unsafe, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: unsafe.appendingPathComponent("document.json"),
                                  withDestinationURL: root.appendingPathComponent("原本.songproj/document.json"))
        let before = try snapshot(base)
        #expect(throws: (any Error).self) { try LibraryScanner.register(alias) }
        #expect(throws: (any Error).self) { try LibraryScanner.register(link) }
        #expect(throws: (any Error).self) { try LibraryScanner.register(root.appendingPathComponent("他の場所/資料.pdf")) }
        let result = try scan(LibraryScanner.register(root))
        #expect(result.complete)
        #expect(result.entries.count == named.count + 6)
        for name in named {
            #expect(result.entries.contains { $0.url.path.hasSuffix("/" + name) && $0.status == .available })
        }
        let docs = result.entries.filter { $0.metadata?.documentID == song.id }
        #expect(Set(docs.map(\.identity)).count == 3)
        #expect(docs.allSatisfy { $0.metadata?.revision == song.revision && $0.metadata?.language == "日本語" })
        #expect(result.entries.first { $0.url.lastPathComponent == "破損.songproj" }?.status == .damaged)
        #expect(result.entries.first { $0.url.lastPathComponent == "将来.songproj" }?.status == .unsupported)
        #expect(result.entries.first { $0.url.lastPathComponent == "不正.songproj" }?.status == .damaged)
        var ledger = LibraryLedger(), cache = LibraryCache()
        ledger.sources[result.source.id] = result.source
        try ledger.merge([result], cache: &cache)
        let pdf = try #require(ledger.assets.values.first { $0.kind == .pdf })
        let other = try #require(ledger.assets.values.first { $0.kind == .word })
        try ledger.change(.moveFile(other.id, toEdition: pdf.editionID))
        try ledger.change(.favorite(pdf.editionID))
        try ledger.change(.createCollection("テスト"))
        let collection = try #require(ledger.collections.keys.first)
        try ledger.change(.membership(pdf.editionID, collection, true))
        try ledger.change(.moveFile(other.id, toEdition: nil))
        try ledger.change(.exclude(pdf.id))
        try ledger.merge([try scan(result.source)], cache: &cache)
        #expect(!ledger.assets.values.contains { $0.identity == pdf.identity })
        try ledger.change(.removeSource(result.source.id))
        #expect(ledger.assets.isEmpty)
        #expect(try snapshot(base) == before)
    }

    @Test func deferredOpenDocumentAndIncrementalChangeInsidePackage() throws {
        let base = try fixture()
        defer { try? fm.removeItem(at: base) }
        var song = SongDocument()
        song.metadata.title = "旧"
        let json = try put("資料.songproj/document.json", in: base, data: song.encoded())
        let source = try LibraryScanner.register(json.deletingLastPathComponent())
        #expect(!source.folder)
        let item = try #require(try scan(source).entries.first)
        let first = try #require(item.metadata)
        let previous = [item.identity: first]
        song.metadata.title = "新"
        try song.encoded().write(to: json)
        let pending = try LibraryScanner.scan(source, previous: previous, isOpen: { _ in true })
        #expect(pending.entries.first?.status == .pending)
        #expect(pending.entries.first?.metadata?.title == "旧")
        let refreshed = try LibraryScanner.scan(source, previous: previous, isOpen: { _ in false })
        #expect(refreshed.entries.first?.metadata?.title == "新")
        #expect(refreshed.entries.first?.metadata?.stamp != first.stamp)
        #expect(refreshed.entries.first?.identity == item.identity)
        try LibraryScanner.verify(item.url, identity: item.identity)
    }

    @Test func movedRootAndNameReuse() throws {
        let base = try fixture()
        defer { try? fm.removeItem(at: base) }
        let file = try put("場所/資料.pdf", in: base)
        let source = try LibraryScanner.register(file.deletingLastPathComponent())
        let first = try #require(try scan(source).entries.first)
        let moved = base.appendingPathComponent("移動先", isDirectory: true)
        try fm.moveItem(at: source.url, to: moved)
        let found = try scan(source)
        #expect(found.source.url.lastPathComponent == "移動先")
        #expect(found.entries.first?.identity == first.identity)
        let newURL = moved.appendingPathComponent("資料.pdf")
        let individual = try LibraryScanner.register(newURL)
        try fm.removeItem(at: newURL)
        try put("資料.pdf", in: moved)
        #expect(throws: (any Error).self) { try LibraryScanner.verify(newURL, identity: first.identity) }
        let replaced = try scan(individual)
        #expect(!replaced.complete)
        #expect(replaced.entries.isEmpty)
        #expect(try scan(found.source).entries.first?.identity != first.identity)
    }

    @Test func cancellationAndPartialFailureKeepScopeIncomplete() async throws {
        let base = try fixture()
        defer { try? fm.removeItem(at: base) }
        try put("登録/公開資料.pdf", in: base)
        let restricted = try put("登録/一時的に読めない/資料.pdf", in: base).deletingLastPathComponent()
        let source = try LibraryScanner.register(restricted.deletingLastPathComponent())
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try LibraryScanner.scan(source, previous: [:], isOpen: { _ in false })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: restricted.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: restricted.path) }
        let partial = try scan(source)
        #expect(!partial.complete)
        #expect(partial.source.status == .denied)
        #expect(partial.entries.count == 1)
        #expect(partial.entries.first?.url.lastPathComponent == "公開資料.pdf")
    }
}
