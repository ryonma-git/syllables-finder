import Foundation
import Testing
@testable import MaterialLibrary

/// Run this suite alone for timing. The OS page cache is not flushed. No UI or file scan is timed.
struct LibraryBenchmarkTests {
    @Test func tenThousandStoredEditions() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let database = LibraryDatabase(directory: directory.appending(path: "Ledger"),
                                       cacheDirectory: directory.appending(path: "Cache"))
        let empty = try database.load(ledger: LibraryLedger(), cache: LibraryCache())
        var ledger = empty.ledger
        var cache = empty.cache
        let source = LibrarySource(url: directory, bookmark: Data(), folder: true)
        ledger.sources[source.id] = source
        let grade = UUID()
        ledger.collections[grade] = "5年"
        let count = 10_000
        for number in 0..<count {
            let target = number.isMultiple(of: 100)
            let work = Work(title: target ? "ソ連国歌" : "世界の国歌 \(number)", aliases: target ? ["ソビエト", "USSR", "СССР"] : [])
            let edition = Edition(workID: work.id, version: target ? "1977年版" : "教材版 \(number)", collections: [grade])
            let name = "\(work.title)-\(number).pdf"
            let file = FileAsset(editionID: edition.id, url: directory.appending(path: name), identity: "test-\(number)",
                                 locations: [source.id: name], modified: .now)
            ledger.works[work.id] = work
            ledger.editions[edition.id] = edition
            ledger.assets[file.id] = file
        }
        cache.keys = LibraryIndex(ledger: ledger, cache: cache).keys
        let saved = try database.save(ledger: ledger, cache: cache, expectedGeneration: empty.generation)
        try #require(saved.warning == nil)

        let clock = ContinuousClock()
        let start = clock.now
        let stored = try database.load(ledger: LibraryLedger(), cache: LibraryCache())
        let loaded = clock.now
        let index = LibraryIndex(ledger: stored.ledger, cache: stored.cache)
        let indexed = clock.now
        let rows = try index.search("")
        let listed = clock.now
        try #require(stored.warning == nil && stored.cache.keys.count == count && rows.count == count)
        print("Library 10000 SQLite/decode \(loaded - start), index \(indexed - loaded), list \(listed - indexed), total \(listed - start)")
        for (query, expected) in [("ソ連 1977", 100), ("国", count), ("未登録", 0)] {
            var times = [Duration]()
            for _ in 0..<5 {
                let begin = clock.now
                let matches = try index.search(query)
                times.append(clock.now - begin)
                #expect(matches.count == expected)
            }
            print("Library 10000 \(query) hits=\(expected) first=\(times[0]) median=\(times.sorted()[2]) max=\(times.sorted()[4])")
        }
    }
}
