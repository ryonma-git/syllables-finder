import CryptoKit
import Darwin
import Foundation
import SQLite3

/// Synchronous storage for the library's background worker. No connection is shared
/// between operations. The cache can disappear between any two calls.
package struct LibraryDatabase: Sendable {
    private let ledgerURL: URL
    private let cacheURL: URL

    package init(directory: URL, cacheDirectory: URL) {
        ledgerURL = directory.appendingPathComponent("Library.sqlite")
        cacheURL = cacheDirectory.appendingPathComponent("Cache.sqlite")
    }

    package func load<Ledger: Codable, Index: Codable>(ledger: Ledger, cache: Index) throws
        -> (ledger: Ledger, cache: Index, generation: Int64, warning: String?) {
        let saved: Snapshot
        let value: Ledger
        do {
            if !FileManager.default.fileExists(atPath: ledgerURL.path) {
                try Database.create(ledgerURL, initial: Snapshot(generation: 0, payload: JSONEncoder().encode(ledger)))
            }
            saved = try Database(ledgerURL).read()
            value = try JSONDecoder().decode(Ledger.self, from: saved.payload)
        } catch {
            throw ledgerError(error)
        }
        guard FileManager.default.fileExists(atPath: cacheURL.path) else {
            return (value, cache, saved.generation, saved.generation == 0 ? nil : "索引がありません。更新して再構築してください。")
        }
        do {
            let index = try Database(cacheURL).read()
            // The token also detects a restored or replaced ledger with the same counter.
            guard index.generation == saved.generation, index.token == saved.token else {
                return (value, cache, saved.generation, "台帳と索引の更新時点が異なります。更新して再構築してください。")
            }
            return (value, try JSONDecoder().decode(Index.self, from: index.payload), saved.generation, nil)
        } catch {
            return (value, cache, saved.generation, cacheFailure(error))
        }
    }

    package func save<Ledger: Codable, Index: Codable>(ledger: Ledger, cache: Index, expectedGeneration: Int64) throws
        -> (generation: Int64, warning: String?) {
        guard (0..<Int64.max).contains(expectedGeneration) else { throw StorageError.conflict }
        let saved = Snapshot(generation: expectedGeneration + 1, payload: try JSONEncoder().encode(ledger))
        do {
            try Database(ledgerURL).replace(saved, expectedGeneration: expectedGeneration)
        } catch {
            throw ledgerError(error)
        }

        // An index error after COMMIT must not roll the caller back to a stale ledger.
        do {
            let index = Snapshot(generation: saved.generation, token: saved.token, payload: try JSONEncoder().encode(cache))
            if FileManager.default.fileExists(atPath: cacheURL.path) {
                try Database(cacheURL).replace(index, expectedGeneration: nil, authority: ledgerURL)
            } else {
                try Database.create(cacheURL, initial: index)
            }
            return (saved.generation, nil)
        } catch {
            return (saved.generation, "台帳は保存済みです。" + cacheFailure(error))
        }
    }

    private func ledgerError(_ error: Error) -> StorageError {
        if let error = error as? StorageError, error == .conflict || error == .future { return error }
        return .message("教材の台帳を読み書きできません。空き容量とアクセス権を確認してください。破損時はアプリを終了し、台帳フォルダを保全してバックアップから復元してください。\n" + ledgerURL.deletingLastPathComponent().path)
    }

    private func cacheFailure(_ error: Error) -> String {
        if error as? StorageError == .future { return "新しい形式の索引を保護するため更新を中止しました。新しいアプリをご利用ください。" }
        if error as? StorageError == .corrupt || error is DecodingError {
            let fm = FileManager.default
            let quarantine = cacheURL.deletingLastPathComponent().appendingPathComponent("Damaged-\(UUID())")
            do {
                try fm.createDirectory(at: quarantine, withIntermediateDirectories: false)
                for suffix in ["", "-journal", "-wal", "-shm"] {
                    let file = URL(fileURLWithPath: cacheURL.path + suffix)
                    if fm.fileExists(atPath: file.path) {
                        try fm.moveItem(at: file, to: quarantine.appendingPathComponent(file.lastPathComponent))
                    }
                }
                return "破損した索引を隔離しました。更新して再構築してください。"
            } catch {
                return "破損した索引を隔離できません。アプリを終了し、索引フォルダのアクセス権を確認してください。"
            }
        }
        return "索引を読み書きできません。空き容量とアクセス権を確認してから更新してください。"
    }
}

private enum StorageError: LocalizedError, Equatable {
    case corrupt, future, conflict, sqlite(Int32), message(String)

    var errorDescription: String? {
        switch self {
        case .future: "新しい形式の台帳を保護するため読み書きを中止しました。新しいアプリをご利用ください。"
        case .conflict: "教材の台帳が別の操作で更新されました。ライブラリを開き直してください。"
        case .message(let text): text
        case .corrupt, .sqlite: "データベースを読み書きできません。"
        }
    }
}

private struct Snapshot {
    let generation: Int64
    var token = Data(UUID().uuidString.utf8)
    let payload: Data

    // quick_check alone cannot detect a changed byte in an otherwise valid BLOB.
    var checksum: Data {
        var hash = SHA256()
        hash.update(data: Data(String(generation).utf8))
        hash.update(data: token)
        hash.update(data: payload)
        return Data(hash.finalize())
    }
}

private final class Database {
    private let handle: OpaquePointer

    init(_ url: URL, create: Bool = false) throws {
        // Foundation can shorten /private/var to /var. SQLite's NOFOLLOW rejects
        // that system symlink, so resolve the parent using Darwin, never the file.
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { throw StorageError.sqlite(SQLITE_CANTOPEN) }
        defer { free(parent) }
        let file = String(cString: parent) + "/" + url.lastPathComponent
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW | (create ? SQLITE_OPEN_CREATE : 0)
        var db: OpaquePointer?
        let result = sqlite3_open_v2(file, &db, flags, nil)
        guard result == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw StorageError.sqlite(result)
        }
        handle = db
        sqlite3_busy_timeout(db, 1500)
        try execute("PRAGMA trusted_schema=OFF")
        try execute("PRAGMA synchronous=FULL")
        if !create {
            // v1 has no predecessor. Never run schema creation on an existing file,
            // even a zero-byte one. A future migration must take a SQLite backup first.
            let version = try integer("PRAGMA user_version")
            guard version <= 1 else { throw StorageError.future }
            guard version == 1, try integer("PRAGMA application_id") == 0x53574D4C else { throw StorageError.corrupt }
        }
    }

    deinit { sqlite3_close(handle) }

    static func create(_ url: URL, initial: Snapshot) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Publish only a complete database, without replacing an existing file.
        for suffix in ["-journal", "-wal", "-shm"] where fm.fileExists(atPath: url.path + suffix) {
            throw StorageError.corrupt
        }
        let temporary = folder.appendingPathComponent(".initial-\(UUID()).sqlite")
        do {
            let db = try Database(temporary, create: true)
            try db.transaction {
                try db.execute("PRAGMA application_id=0x53574D4C")
                try db.execute("PRAGMA user_version=1")
                try db.execute("""
                    CREATE TABLE snapshot(id INTEGER PRIMARY KEY CHECK(id=1), generation INTEGER NOT NULL,
                        token BLOB NOT NULL, payload BLOB NOT NULL, checksum BLOB NOT NULL) STRICT
                    """)
                try db.write(initial)
            }
        }
        try fm.moveItem(at: temporary, to: url)
    }

    func read() throws -> Snapshot {
        try statement("PRAGMA quick_check(1)") { stmt in
            try check(sqlite3_step(stmt), expecting: SQLITE_ROW)
            guard let result = sqlite3_column_text(stmt, 0), String(cString: result) == "ok" else { throw StorageError.corrupt }
        }
        return try current()
    }

    private func current() throws -> Snapshot {
        try statement("SELECT generation,token,payload,checksum FROM snapshot WHERE id=1") { stmt in
            try check(sqlite3_step(stmt), expecting: SQLITE_ROW)
            func data(_ n: Int32) throws -> Data {
                guard let bytes = sqlite3_column_blob(stmt, n) else { throw StorageError.corrupt }
                return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, n)))
            }
            let result = try Snapshot(generation: sqlite3_column_int64(stmt, 0), token: data(1), payload: data(2))
            guard result.generation >= 0, result.token.count == 36, try result.checksum == data(3) else { throw StorageError.corrupt }
            return result
        }
    }

    func replace(_ next: Snapshot, expectedGeneration: Int64?, authority: URL? = nil) throws {
        try transaction {
            let old = try current()
            if let expectedGeneration {
                guard expectedGeneration == old.generation else { throw StorageError.conflict }
            } else if old.generation > next.generation {
                // A restored backup can be older than the cache. Distinguish that
                // from a delayed writer overtaken by another app instance.
                guard let authority, try Database(authority).read().token == next.token else {
                    throw StorageError.conflict
                }
            }
            try write(next)
        }
    }

    private func write(_ value: Snapshot) throws {
        try statement("INSERT OR REPLACE INTO snapshot(id,generation,token,payload,checksum) VALUES(1,?,?,?,?)") { stmt in
            try check(sqlite3_bind_int64(stmt, 1, value.generation))
            for (offset, data) in [value.token, value.payload, value.checksum].enumerated() {
                try data.withUnsafeBytes { bytes in
                    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                    try check(sqlite3_bind_blob64(stmt, Int32(offset + 2), bytes.baseAddress, UInt64(bytes.count), transient))
                }
            }
            try check(sqlite3_step(stmt), expecting: SQLITE_DONE)
            guard sqlite3_changes(handle) == 1 else { throw StorageError.corrupt }
        }
    }

    private func transaction(_ operation: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try operation()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func integer(_ sql: String) throws -> Int32 {
        try statement(sql) { stmt in
            try check(sqlite3_step(stmt), expecting: SQLITE_ROW)
            return sqlite3_column_int(stmt, 0)
        }
    }

    private func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    private func statement<T>(_ sql: String, _ operation: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &stmt, nil))
        guard let stmt else { throw StorageError.corrupt }
        defer { sqlite3_finalize(stmt) }
        return try operation(stmt)
    }

    private func check(_ code: Int32, expecting: Int32 = SQLITE_OK) throws {
        guard code != expecting else { return }
        switch code {
        case SQLITE_CORRUPT, SQLITE_NOTADB, SQLITE_DONE, SQLITE_ERROR: throw StorageError.corrupt
        default: throw StorageError.sqlite(code)
        }
    }
}
