import CryptoKit
import Foundation
import SongCore
import Testing
@testable import MaterialLibrary

struct CatalogTests {
    private struct Materials {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var root: URL { home.appendingPathComponent("教材", isDirectory: true) }
        var cache: URL { home.appendingPathComponent("Caches") }
        var store: LibraryStore { LibraryStore(directory: home.appendingPathComponent("Support"), cacheDirectory: cache) }
        let group = "2026-11-27/世界の歌"
        let original = "ソ連国歌-1977年版.pdf"

        @discardableResult
        func write(_ name: String, _ data: Data = Data("検証用の資料".utf8)) throws -> URL {
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
            return url
        }

        func makeFiles() throws {
            for path in ["\(group)/\(original)", "\(group)/ロシア国歌-発音確認版.pdf",
                         "控え/\(original)", "旧版/ソ連国歌-短縮版.pdf", "資料.docx", "旧資料.doc",
                         "原本.songproj/添付/印刷用.pdf"] {
                try write(path)
            }
            var song = SongDocument()
            song.metadata.title = "同一タイトル"
            let content = try song.encoded()
            for name in ["原本", "複製"] { try write("\(name).songproj/document.json", content) }
            song.metadata.title = "別の内容"
            try write("分岐.songproj/document.json", song.encoded())
        }

        func fingerprint() throws -> [String: String] {
            let fm = FileManager.default
            var result: [String: String] = [:]
            for path in [""] + (try fm.subpathsOfDirectory(atPath: root.path)) {
                let file = root.appendingPathComponent(path)
                let attrs = try fm.attributesOfItem(atPath: file.path)
                let modified = try #require(attrs[.modificationDate] as? Date)
                let type = try #require(attrs[.type] as? FileAttributeType)
                let digest = type == .typeRegular ? String(describing: SHA256.hash(data: try Data(contentsOf: file))) : type.rawValue
                result[path] = "\(modified.timeIntervalSince1970.bitPattern) \(digest)"
            }
            return result
        }

        func cleanUp() { try? FileManager.default.removeItem(at: home) }
    }

    private func asset(_ snapshot: LibrarySnapshot, _ suffix: String) throws -> FileAsset {
        try #require(snapshot.ledger.assets.values.first { $0.url.path.hasSuffix("/" + suffix) })
    }

    private func refresh(_ store: LibraryStore) async throws -> LibrarySnapshot {
        try await store.refresh(isOpen: { _ in false })
    }

    @Test func manualRelationshipsAndHistorySurviveIndexLossWithoutChangingFiles() async throws {
        let f = Materials(), now = Date(timeIntervalSince1970: 1_000)
        defer { f.cleanUp() }
        try f.makeFiles()
        let before = try f.fingerprint()
        let store = f.store
        _ = try await store.apply(.add([f.root]))
        let first = try await refresh(store)
        #expect(first.ledger.assets.count == 9)
        #expect(first.ledger.works.count == 9 && first.ledger.editions.count == 9)
        let matches = try first.index.search("ソ連 1977")
        #expect(matches.count == 2 && matches.allSatisfy { $0.title == f.original })
        #expect(try first.index.search("", scope: .recent).isEmpty)
        let projects = first.ledger.assets.values.filter { $0.kind == .project }
        #expect(projects.count == 3)
        #expect(Set(projects.compactMap { first.cache.metadata[$0.id]?.documentID }).count == 1)
        #expect(Set(projects.compactMap { first.cache.metadata[$0.id]?.revision }).count == 1)
        let files = Array(first.ledger.assets.values)
        for file in files {
            let edition = try #require(first.ledger.editions[file.editionID])
            #expect(first.ledger.candidates(for: edition, among: files).map(\.id) == [file.id])
        }

        let pdf = try asset(first, f.group + "/" + f.original)
        let copy = try asset(first, "控え/" + f.original)
        let word = try asset(first, "資料.docx")
        let edit = try asset(first, "原本.songproj")
        let short = try asset(first, "旧版/ソ連国歌-短縮版.pdf")
        let edition = pdf.editionID
        let work = try #require(first.ledger.editions[edition]?.workID)
        _ = try await store.apply(.edit(edition, title: "ソ連国歌", version: "1977年版", aliases: ["ソビエト", "USSR", "СССР"], language: "指定言語"))
        _ = try await store.apply(.moveEdition(short.editionID, toWork: work))
        for file in [copy, word, edit] { _ = try await store.apply(.moveFile(file.id, toEdition: edition)) }
        let related = try await store.apply(.favorite(edition))
        let grouped = try #require(related.ledger.editions[edition])
        #expect(Set(related.ledger.candidates(for: grouped, among: Array(related.ledger.assets.values)).map(\.id)) == [pdf.id, copy.id])
        _ = try await store.apply(.prefer(edition, copy.id))
        for name in ["5年", "6年", "季節行事"] {
            let created = try await store.apply(.createCollection(name))
            let id = try #require(created.ledger.collections.first { $0.value == name }?.key)
            _ = try await store.apply(.membership(edition, id, true))
        }
        _ = try await store.apply(.opened(edition, now))
        let organized = try await refresh(store)
        try FileManager.default.removeItem(at: f.cache.appendingPathComponent("Cache.sqlite"))
        let restarted = f.store
        let restored = try await restarted.load()
        #expect(restored.warning != nil && restored.cache.metadata.isEmpty)
        #expect(restored.ledger.assets.keys == organized.ledger.assets.keys)
        #expect(restored.ledger.works.keys == organized.ledger.works.keys)
        #expect(restored.ledger.editions.keys == organized.ledger.editions.keys)
        #expect(restored.ledger.editions[short.editionID]?.workID == work)
        #expect(restored.ledger.editions[edition]?.recent == now)
        #expect(restored.ledger.editions[edition]?.language == "指定言語")
        #expect(restored.ledger.editions[edition]?.version == "1977年版")
        #expect(restored.ledger.editions[edition]?.collections.count == 3)
        #expect(restored.ledger.editions[edition]?.favorite == true)
        #expect(restored.ledger.editions[edition]?.preferred == copy.id)
        #expect(restored.ledger.assets[edit.id]?.editionID == edition)
        #expect(restored.ledger.assets[word.id]?.manual == true)
        #expect(try restored.index.search("усср").isEmpty)
        for alias in ["ソビエト", "USSR", "СССР"] {
            #expect(try restored.index.search(alias + " 1977", scope: .favorites).map(\.id) == [edition])
        }
        let rebuilt = try await refresh(restarted)
        #expect(rebuilt.warning == nil && rebuilt.cache.metadata.count == 3)
        #expect(try rebuilt.index.search("", scope: .recent).map(\.id) == [edition])
        let split = try await restarted.apply(.moveFile(copy.id, toEdition: nil))
        #expect(split.ledger.assets.count == 9)
        #expect(split.ledger.assets[copy.id]?.editionID != edition)
        let previous = try #require(split.ledger.editions[edition])
        #expect(previous.preferred == nil && previous.needsChoice)
        let classification = try #require(previous.collections.first)
        let removed = try await restarted.apply(.removeCollection(classification))
        #expect(removed.ledger.editions[edition]?.collections.count == 2)
        #expect(removed.ledger.assets.count == 9)
        #expect(try f.fingerprint() == before)
    }

    @Test func overlappingRootsAndPersistentExclusion() async throws {
        let f = Materials()
        defer { f.cleanUp() }
        try f.makeFiles()
        let before = try f.fingerprint()
        let store = f.store
        let child = f.root.appendingPathComponent(f.group, isDirectory: true)
        _ = try await store.apply(.add([f.root, child]))
        let first = try await refresh(store)
        let file = try asset(first, f.group + "/" + f.original)
        #expect(first.ledger.assets.count == 9 && file.locations.count == 2)
        let parent = try #require(first.ledger.sources.values.first { $0.url.lastPathComponent == "教材" })
        _ = try await store.apply(.removeSource(parent.id))
        let next = try await refresh(store)
        #expect(next.ledger.assets.count == 2 && next.ledger.assets[file.id]?.locations.count == 1)
        _ = try await store.apply(.exclude(file.id))
        let restarted = try await refresh(f.store)
        #expect(restarted.ledger.assets.count == 1)
        #expect(restarted.ledger.excluded.contains(file.identity))
        #expect(try restarted.index.search("ソ連").isEmpty)
        #expect(try f.fingerprint() == before)
    }

    @Test func movedPreferredFileRequiresExplicitReconnection() async throws {
        let f = Materials()
        defer { f.cleanUp() }
        let named = try f.write(f.original)
        try f.write("控え/" + f.original)
        let store = f.store
        _ = try await store.apply(.add([f.root]))
        let first = try await refresh(store)
        let file = try asset(first, "教材/" + f.original)
        let copy = try asset(first, "控え/" + f.original)
        _ = try await store.apply(.moveFile(copy.id, toEdition: file.editionID))
        _ = try await store.apply(.prefer(file.editionID, file.id))
        let outside = f.home.appendingPathComponent("別の場所.pdf")
        try FileManager.default.moveItem(at: named, to: outside)
        try f.write(f.original)
        let missing = try await refresh(store)
        #expect(missing.ledger.assets.count == 3)
        #expect(missing.ledger.assets[file.id]?.status == .missing)
        let edition = try #require(missing.ledger.editions[file.editionID])
        #expect(missing.ledger.candidates(for: edition, among: Array(missing.ledger.assets.values)).map(\.id) == [file.id])
        await #expect(throws: (any Error).self) { try await store.apply(.reconnect(file.id, named)) }
        _ = try await store.apply(.reconnect(file.id, outside))
        let recovered = try await refresh(store)
        #expect(recovered.ledger.assets[file.id]?.status == .available)
        #expect(recovered.ledger.assets[file.id]?.url.lastPathComponent == outside.lastPathComponent)
        #expect(recovered.ledger.sources.count == 2)
        #expect(recovered.ledger.editions[file.editionID]?.preferred == file.id)
    }

    @Test func editingDefersSavedChangesAndObservedExportKeepsIdentityOnlyInScope() async throws {
        let f = Materials()
        defer { f.cleanUp() }
        var song = SongDocument()
        song.metadata.title = "保存済み"
        let json = try f.write("資料.songproj/document.json", song.encoded())
        try f.write("資料.pdf")
        let store = f.store
        _ = try await store.apply(.add([f.root]))
        let first = try await refresh(store)
        let doc = try asset(first, "資料.songproj")
        let pdf = try asset(first, "資料.pdf")
        song.metadata.title = "保存後"
        try song.encoded().write(to: json, options: .atomic)
        let editing = try await store.refresh(isOpen: { _ in true })
        #expect(editing.ledger.assets[doc.id]?.status == .pending)
        #expect(editing.cache.metadata[doc.id]?.title == "保存済み")
        let closed = try await refresh(store)
        #expect(closed.cache.metadata[doc.id]?.title == "保存後")
        #expect(closed.ledger.assets[doc.id]?.status == .available)
        try Data("出力後".utf8).write(to: pdf.url, options: .atomic)
        _ = try await store.exported(pdf.url, replacing: pdf.identity)
        let outside = f.home.appendingPathComponent("登録外.docx")
        try Data("登録外".utf8).write(to: outside)
        _ = try await store.exported(outside, replacing: nil)
        try f.write("新しい資料.docx")
        let next = try await refresh(store)
        #expect(next.ledger.assets.count == 3 && next.ledger.sources.count == 1)
        #expect(next.ledger.assets[pdf.id]?.status == .available)
        #expect(next.ledger.assets[pdf.id]?.editionID == pdf.editionID)
        #expect(next.ledger.assets[doc.id]?.editionID != pdf.editionID)
        #expect(try next.index.search("登録外").isEmpty)
        #expect(try next.index.search("新しい資料").count == 1)
        #expect(try next.index.search("", scope: .recent).isEmpty)
    }

    @Test func interruptedOrPartialRefreshKeepsLastKnownAssets() async throws {
        let f = Materials(), fm = FileManager.default
        defer { f.cleanUp() }
        let folder = try f.write("保留/対象.pdf").deletingLastPathComponent()
        try f.write("利用可能.pdf")
        let store = f.store
        _ = try await store.apply(.add([f.root]))
        let first = try await refresh(store)
        let file = try asset(first, "対象.pdf")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await store.refresh(isOpen: { _ in false })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        let cancelled = try await store.load()
        #expect(cancelled.generation == first.generation)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let partial = try await refresh(store)
        #expect(partial.ledger.assets.count == 2)
        #expect(partial.ledger.assets[file.id]?.status == .denied)
        #expect(partial.ledger.assets[file.id]?.modified == file.modified)
        #expect(partial.ledger.assets[file.id]?.url == file.url)
        #expect(try asset(partial, "利用可能.pdf").status == .available)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let recovered = try await refresh(store)
        #expect(recovered.ledger.assets[file.id]?.status == .available)
    }

    @Test func replacingAnExcludedExportDoesNotRestoreIt() async throws {
        let f = Materials()
        defer { f.cleanUp() }
        let url = try f.write(f.original)
        let store = f.store
        _ = try await store.apply(.add([f.root]))
        let first = try await refresh(store)
        let old = try asset(first, f.original)
        _ = try await store.apply(.exclude(old.id))
        try Data("別の内容".utf8).write(to: url, options: .atomic)
        _ = try await store.exported(url, replacing: old.identity)
        let result = try await refresh(f.store)
        #expect(result.ledger.assets.isEmpty)
    }

    @Test func reRegisteringAnUnrelatedReplacementUsesAnIndependentSource() async throws {
        let f = Materials()
        defer { f.cleanUp() }
        let url = try f.write(f.original)
        let store = f.store
        _ = try await store.apply(.add([url]))
        let first = try await refresh(store)
        let old = try asset(first, f.original)
        try Data("別の内容".utf8).write(to: url, options: .atomic)
        _ = try await store.apply(.add([url]))
        let next = try await refresh(store)
        #expect(next.ledger.sources.count == 2)
        #expect(next.ledger.assets.count == 2)
        _ = try await store.apply(.exclude(old.id))
        let result = try await refresh(store)
        #expect(result.ledger.sources.count == 1)
        #expect(result.ledger.assets.count == 1)
        #expect(result.ledger.assets.values.first?.status == .available)
    }

    @Test func safeSaveAllowsDateRoundingOnlyDuringFirstDocumentIDAssignment() {
        let birth = timespec(tv_sec: 100, tv_nsec: 744660854)
        #expect(LibraryScanner.sameCreation(original: "volume:123:100.744660843", volume: "volume", birth: birth))
        #expect(!LibraryScanner.sameCreation(original: "other:123:100.744660854", volume: "volume", birth: birth))
        #expect(!LibraryScanner.sameCreation(original: "volume:doc-123", volume: "volume", birth: birth))
        #expect(!LibraryScanner.sameCreation(original: "volume:123:100.740000000", volume: "volume", birth: birth))
    }

    @Test func doNotCreateASecondEditionDuringOpenPackageReplacement() throws {
        var ledger = LibraryLedger(), cache = LibraryCache()
        let url = URL(fileURLWithPath: "/fixture/教材.songproj")
        let source = LibrarySource(url: url.deletingLastPathComponent(), bookmark: Data(), folder: true)
        ledger.sources[source.id] = source
        let file = FileAsset(editionID: ledger.newEdition(), url: url, identity: "before",
                             locations: [source.id: url.lastPathComponent])
        ledger.assets[file.id] = file
        let pending = ScanEntry(url: url, identity: "after", status: .pending)
        try ledger.merge([ScanResult(source: source, entries: [pending], complete: true)], cache: &cache)
        #expect(ledger.assets.count == 1 && ledger.editions.count == 1)
        #expect(ledger.assets[file.id]?.identity == "before")
        #expect(ledger.assets[file.id]?.status == .pending)
    }
}
