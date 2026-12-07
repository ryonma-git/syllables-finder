import Foundation
import SQLite3
import Testing
@testable import MaterialLibrary

struct DatabaseTests {
    private struct Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var support: URL { directory.appendingPathComponent("Support") }
        var caches: URL { directory.appendingPathComponent("Caches") }
        var ledger: URL { support.appendingPathComponent("Library.sqlite") }
        var cache: URL { caches.appendingPathComponent("Cache.sqlite") }
        var database: LibraryDatabase { LibraryDatabase(directory: support, cacheDirectory: caches) }

        func prepare() throws {
            let initial = try database.load(ledger: "", cache: "")
            #expect(initial.generation == 0)
            #expect(initial.warning == nil)
            let result = try database.save(ledger: "手動情報", cache: "抽出情報", expectedGeneration: initial.generation)
            #expect(result.generation == 1)
            #expect(result.warning == nil)
        }

        func change(_ file: URL, sql: String) throws {
            var connection: OpaquePointer?
            defer { sqlite3_close(connection) }
            try #require(sqlite3_open_v2(file.path, &connection, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
            try #require(sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK)
        }
        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    @Test func roundTripAndConflictingWriter() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        try f.prepare()
        let loaded = try f.database.load(ledger: "", cache: "")
        #expect(loaded.ledger == "手動情報")
        #expect(loaded.cache == "抽出情報")
        #expect(loaded.warning == nil)
        let next = try f.database.save(ledger: "新しい台帳", cache: "新しい索引", expectedGeneration: loaded.generation)
        #expect(next.generation == 2)
        #expect(throws: (any Error).self) {
            try f.database.save(ledger: "競合", cache: "無効", expectedGeneration: loaded.generation)
        }
        let current = try f.database.load(ledger: "", cache: "")
        #expect(current.ledger == "新しい台帳" && current.cache == "新しい索引")
    }

    @Test func missingAndDamagedCacheAreRebuildable() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        try f.prepare()
        try FileManager.default.removeItem(at: f.cache)
        let missing = try f.database.load(ledger: "", cache: "")
        #expect(missing.ledger == "手動情報" && missing.cache.isEmpty && missing.warning != nil)
        try Data("破損".utf8).write(to: f.cache)
        let damaged = try f.database.load(ledger: "", cache: "")
        #expect(damaged.ledger == "手動情報" && damaged.cache.isEmpty)
        #expect(damaged.warning?.contains("隔離しました") == true)
        let files = try FileManager.default.contentsOfDirectory(atPath: f.caches.path)
        #expect(files.count == 1 && files[0].hasPrefix("Damaged-"))
        let result = try f.database.save(ledger: damaged.ledger, cache: "再構築", expectedGeneration: damaged.generation)
        #expect(result.warning == nil)
        let loaded = try f.database.load(ledger: "", cache: "")
        #expect(loaded.ledger == "手動情報" && loaded.cache == "再構築")
    }

    @Test func previousOrForeignCacheIsNeverUsed() throws {
        let f = Fixture(), other = Fixture()
        defer { f.cleanUp(); other.cleanUp() }
        try f.prepare()
        try other.prepare()
        let old = try Data(contentsOf: other.cache)
        try old.write(to: f.cache, options: .atomic)
        let foreign = try f.database.load(ledger: "", cache: "")
        #expect(foreign.ledger == "手動情報" && foreign.cache.isEmpty && foreign.warning != nil)
        _ = try f.database.save(ledger: "更新", cache: "新しい索引", expectedGeneration: 1)
        try old.write(to: f.cache, options: .atomic)
        let previous = try f.database.load(ledger: "", cache: "")
        #expect(previous.ledger == "更新" && previous.cache.isEmpty && previous.warning != nil)
    }

    @Test(arguments: ["empty", "broken", "payload", "future", "unknown"])
    func rejectsDamagedOrUnsupportedLedgerWithoutOverwritingIt(_ variant: String) throws {
        let f = Fixture()
        defer { f.cleanUp() }
        try f.prepare()
        switch variant {
        case "empty": try Data().write(to: f.ledger)
        case "broken": try Data("破損".utf8).write(to: f.ledger)
        case "payload": try f.change(f.ledger, sql: "UPDATE snapshot SET payload=x'417374'")
        case "future": try f.change(f.ledger, sql: "PRAGMA user_version=2")
        default: try f.change(f.ledger, sql: "PRAGMA application_id=0")
        }
        let before = try Data(contentsOf: f.ledger)
        #expect(throws: (any Error).self) { try f.database.load(ledger: "", cache: "") }
        #expect(throws: (any Error).self) { try f.database.save(ledger: "", cache: "", expectedGeneration: 1) }
        #expect(try Data(contentsOf: f.ledger) == before)
    }

    @Test func cacheWriteFailureReportsCommittedGeneration() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        try f.prepare()
        try f.change(f.cache, sql: "PRAGMA user_version=50")
        let before = try Data(contentsOf: f.cache)
        let saved = try f.database.save(ledger: "更新", cache: "未反映", expectedGeneration: 1)
        #expect(saved.generation == 2)
        #expect(saved.warning?.contains("台帳は保存済み") == true)
        #expect(try Data(contentsOf: f.cache) == before)
        let current = try f.database.load(ledger: "", cache: "")
        #expect(current.generation == 2 && current.ledger == "更新" && current.cache.isEmpty)
        #expect(current.warning != nil)
    }

    @Test func restoringAnOlderLedgerCanRebuildANewerIndex() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        try f.prepare()
        // The fixture has no active connections and uses SQLite's rollback journal.
        let first = try Data(contentsOf: f.ledger)
        for generation in 1...3 {
            _ = try f.database.save(ledger: "新", cache: "新", expectedGeneration: Int64(generation))
        }
        try first.write(to: f.ledger, options: .atomic)
        let restored = try f.database.load(ledger: "", cache: "")
        #expect(restored.ledger == "手動情報" && restored.cache.isEmpty)
        let rebuilt = try f.database.save(ledger: restored.ledger, cache: "再構築", expectedGeneration: restored.generation)
        #expect(rebuilt.warning == nil)
        #expect(try f.database.load(ledger: "", cache: "").cache == "再構築")
    }

    @Test func failedWriteRollsBackAndDoesNotAdvanceIndex() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        try f.prepare()
        try f.change(f.ledger, sql: """
            CREATE TRIGGER blocked BEFORE INSERT ON snapshot
            BEGIN SELECT RAISE(ABORT, 'synthetic write failure'); END
            """)
        #expect(throws: (any Error).self) {
            try f.database.save(ledger: "未保存", cache: "未保存", expectedGeneration: 1)
        }
        let saved = try f.database.load(ledger: "", cache: "")
        #expect(saved.generation == 1 && saved.ledger == "手動情報")
        #expect(saved.cache == "抽出情報" && saved.warning == nil)
    }
}
