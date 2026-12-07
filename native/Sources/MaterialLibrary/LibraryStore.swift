import Foundation

package struct LibrarySnapshot: Sendable {
    package let ledger: LibraryLedger
    package let cache: LibraryCache
    package let index: LibraryIndex
    package let generation: Int64
    package let warning: String?
}

/// Only the repository writes the ledger. Independent searches use immutable snapshots.
/// A scan suspends this actor while traversing folders, so opening a PDF never waits for a disk scan.
package actor LibraryStore {
    private let database: LibraryDatabase
    private var current: LibrarySnapshot?

    package init(directory: URL, cacheDirectory: URL) {
        database = LibraryDatabase(directory: directory, cacheDirectory: cacheDirectory)
    }

    package func load() throws -> LibrarySnapshot {
        if let current { return current }
        let saved = try database.load(ledger: LibraryLedger(), cache: LibraryCache())
        let index = LibraryIndex(ledger: saved.ledger, cache: saved.cache)
        let result = LibrarySnapshot(ledger: saved.ledger, cache: saved.cache, index: index,
                                     generation: saved.generation, warning: saved.warning)
        current = result
        return result
    }

    private func persist(_ ledger: LibraryLedger, _ cache: LibraryCache) throws -> LibrarySnapshot {
        guard let current else { throw LibraryProblem("教材の台帳を開けません。") }
        var cache = cache
        cache.metadata = cache.metadata.filter { ledger.assets[$0.key] != nil }
        let index = LibraryIndex(ledger: ledger, cache: cache)
        cache.keys = index.keys
        try Task.checkCancellation()
        let saved = try database.save(ledger: ledger, cache: cache, expectedGeneration: current.generation)
        let result = LibrarySnapshot(ledger: ledger, cache: cache, index: index,
                                     generation: saved.generation, warning: saved.warning)
        self.current = result
        return result
    }

    package func apply(_ change: LibraryChange) throws -> LibrarySnapshot {
        let old = try load()
        var ledger = old.ledger, cache = old.cache
        try ledger.change(change)
        if case .rebuild = change { cache = LibraryCache() }
        if case .reconnect(let id, _) = change { cache.metadata[id] = nil }
        return try persist(ledger, cache)
    }

    package func refresh(isOpen: @escaping @Sendable (URL) -> Bool) async throws -> LibrarySnapshot {
        let start = try load()
        guard !start.ledger.sources.isEmpty else { return start }
        let worker = Task.detached(priority: .utility) {
            var previous: [String: LibraryMetadata] = [:]
            for (id, data) in start.cache.metadata {
                if let asset = start.ledger.assets[id] { previous[asset.identity] = data }
            }
            return try start.ledger.sources.values.map { source in
                try LibraryScanner.scan(source, previous: previous, isOpen: isOpen)
            }
        }
        let reports = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        let latest = try load()
        // Registrations may have changed while the scan was in flight.
        guard start.ledger.sources.mapValues(\.bookmark) == latest.ledger.sources.mapValues(\.bookmark) else {
            throw CancellationError()
        }
        var ledger = latest.ledger, cache = latest.cache
        try ledger.merge(reports, cache: &cache)
        try Task.checkCancellation()
        return try persist(ledger, cache)
    }

    /// A window observed this exact physical project before the editor's first
    /// safe save. Only refresh its locator here. Never read unsaved content.
    package func reconcileEditor(_ url: URL, original: String) throws -> LibrarySnapshot? {
        let old = try load()
        var ledger = old.ledger
        guard let file = ledger.assets.values.first(where: {
            $0.kind == .project && $0.identity == original && $0.url.standardizedFileURL.path == url.standardizedFileURL.path
        }), let identity = try? LibraryScanner.savedProjectIdentity(url, original: original),
              !ledger.assets.values.contains(where: { $0.identity == identity }) else { return nil }
        for id in file.locations.keys where ledger.sources[id]?.folder == false {
            var source = try LibraryScanner.register(url)
            source.id = id
            ledger.sources[id] = source
        }
        ledger.assets[file.id]?.identity = identity
        return try persist(ledger, old.cache)
    }

    /// Only called after the editor's atomic write has returned successfully. A known
    /// replacement retains its library ID, but never implies a link to a saved project.
    package func exported(_ url: URL, replacing previous: String?) throws -> LibrarySnapshot {
        let old = try load()
        var ledger = old.ledger
        guard ledger.contains(url), let previous else { return old }
        let newIdentity = try LibraryScanner.identity(url)
        if ledger.excluded.contains(previous) {
            ledger.excluded.insert(newIdentity)
            return try persist(ledger, old.cache)
        }
        guard let file = ledger.assets.values.first(where: { $0.identity == previous && $0.url.path == url.path })
        else { return old }
        guard !ledger.assets.values.contains(where: { $0.id != file.id && $0.identity == newIdentity }) else { return old }
        for id in file.locations.keys where ledger.sources[id]?.folder == false {
            var updated = try LibraryScanner.register(url)
            updated.id = id
            ledger.sources[id] = updated
        }
        ledger.assets[file.id]?.identity = newIdentity
        return try persist(ledger, old.cache)
    }
}
