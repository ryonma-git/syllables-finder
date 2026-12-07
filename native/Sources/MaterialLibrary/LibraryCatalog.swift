import Foundation

package enum LibraryChange: Sendable {
    case add([URL]), removeSource(UUID), exclude(UUID), reconnect(UUID, URL), reauthorize(UUID, URL)
    case edit(UUID, title: String, version: String, aliases: [String], language: String)
    case moveEdition(UUID, toWork: UUID?), moveFile(UUID, toEdition: UUID?)
    case favorite(UUID), opened(UUID, Date), prefer(UUID, UUID?)
    case createCollection(String), removeCollection(UUID), membership(UUID, UUID, Bool)
    case rebuild
}

package struct LibraryProblem: LocalizedError, Sendable {
    package var errorDescription: String?
    package init(_ text: String) { errorDescription = text }
}

extension LibraryLedger {
    package func candidates(for edition: Edition, among files: [FileAsset]) -> [FileAsset] {
        let own = files.filter { $0.editionID == edition.id }
        if edition.needsChoice { return own }
        if let preferred = edition.preferred { return own.filter { $0.id == preferred } }
        for kind in [LibraryKind.pdf, .word, .project] {
            let ofKind = own.filter { $0.kind == kind }
            if !ofKind.isEmpty { return ofKind }
        }
        return []
    }

    package func contains(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return sources.values.contains { source in
            let root = source.url.standardizedFileURL.path
            return path == root || (source.folder && path.hasPrefix(root + "/"))
        }
    }

    mutating func newEdition() -> UUID {
        let work = Work()
        let edition = Edition(workID: work.id)
        works[work.id] = work
        editions[edition.id] = edition
        return edition.id
    }

    private mutating func detach(_ file: FileAsset) {
        if editions[file.editionID]?.preferred == file.id {
            editions[file.editionID]?.preferred = nil
            editions[file.editionID]?.needsChoice = true
        }
        assets[file.id] = nil
        if !assets.values.contains(where: { $0.editionID == file.editionID }) {
            editions[file.editionID] = nil
        }
    }

    private mutating func addSource(_ url: URL) throws -> LibrarySource {
        var source = try LibraryScanner.register(url)
        if let identity = LibraryScanner.anchorIdentity(source),
           let existing = sources.values.first(where: { LibraryScanner.anchorIdentity($0) == identity }) {
            source.id = existing.id
        }
        sources[source.id] = source
        if !source.folder { excluded.remove(try LibraryScanner.identity(source.url)) }
        return source
    }

    mutating func change(_ change: LibraryChange) throws {
        let invalid = LibraryProblem("対象が変わりました。一覧で選び直してください。")
        switch change {
        case .add(let urls):
            for url in urls { _ = try addSource(url) }
        case .removeSource(let id):
            sources[id] = nil
            for (key, var file) in assets where file.locations.removeValue(forKey: id) != nil {
                if file.locations.isEmpty { assets[key] = nil }
                else {
                    if let (root, path) = file.locations.first, let source = sources[root] {
                        file.url = source.folder ? source.url.appendingPathComponent(path) : source.url
                        if source.status != .available { file.status = source.status }
                    }
                    assets[key] = file
                }
            }
            let remaining = Set(assets.values.map(\.editionID))
            editions = editions.filter { remaining.contains($0.key) }
            for (key, edition) in editions {
                if let id = edition.preferred, assets[id] == nil {
                    editions[key]?.preferred = nil
                    editions[key]?.needsChoice = true
                }
            }
        case .exclude(let id):
            guard let file = assets[id] else { throw invalid }
            excluded.insert(file.identity)
            for root in file.locations.keys where sources[root]?.folder == false { sources[root] = nil }
            detach(file)
        case .reauthorize(let id, let url):
            guard let old = sources[id] else { throw invalid }
            var fresh = try LibraryScanner.register(url)
            guard old.folder == fresh.folder else { throw invalid }
            if !old.folder, let asset = assets.values.first(where: { $0.locations[id] != nil }) {
                try self.change(.reconnect(asset.id, url))
                return
            }
            fresh.id = id
            sources[id] = fresh
        case .reconnect(let id, let url):
            guard let old = assets[id], LibraryKind(url) == old.kind else {
                throw LibraryProblem("同じ形式のファイルを選択してください。")
            }
            let identity = try LibraryScanner.identity(url)
            guard !assets.values.contains(where: { $0.id != id && $0.identity == identity }) else {
                throw LibraryProblem("このファイルは別の教材に登録済みです。関連付けを使ってください。")
            }
            for root in old.locations.keys where sources[root]?.folder == false { sources[root] = nil }
            let source = try addSource(url)
            guard !source.folder else { throw invalid }
            assets[id]?.locations = [source.id: source.url.lastPathComponent]
            assets[id]?.identity = identity
            assets[id]?.url = source.url
            assets[id]?.status = .pending
        case let .edit(id, title, version, aliases, language):
            guard let work = editions[id]?.workID else { throw invalid }
            works[work]?.title = title
            works[work]?.aliases = aliases
            editions[id]?.version = version
            editions[id]?.language = language
        case let .moveEdition(id, target):
            guard editions[id] != nil else { throw invalid }
            if let target {
                guard works[target] != nil else { throw invalid }
                editions[id]?.workID = target
            } else {
                let work = Work()
                works[work.id] = work
                editions[id]?.workID = work.id
            }
        case let .moveFile(id, target):
            guard var file = assets[id], target != file.editionID else { throw invalid }
            if let target, editions[target] == nil { throw invalid }
            detach(file)
            file.editionID = target ?? newEdition()
            file.manual = target != nil
            assets[id] = file
        case .favorite(let id): editions[id]?.favorite.toggle()
        case .opened(let id, let date): editions[id]?.recent = date
        case let .prefer(id, preferred):
            if let preferred, assets[preferred]?.editionID != id { throw invalid }
            editions[id]?.preferred = preferred
            editions[id]?.needsChoice = false
        case .createCollection(let name):
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !collections.values.contains(name) else {
                throw LibraryProblem("空欄や同じ名前のコレクションは登録できません。")
            }
            collections[UUID()] = name
        case .removeCollection(let id):
            collections[id] = nil
            for key in editions.keys { editions[key]?.collections.remove(id) }
        case let .membership(id, collection, included):
            guard collections[collection] != nil else { throw invalid }
            if included { editions[id]?.collections.insert(collection) }
            else { editions[id]?.collections.remove(collection) }
        case .rebuild: break
        }
        switch change {
        case .moveEdition, .moveFile, .exclude, .removeSource:
            let remaining = Set(editions.values.map(\.workID))
            works = works.filter { remaining.contains($0.key) }
        default: break
        }
    }

    // A failed source is never evidence of absence. Merge the complete union before
    // marking any previous location missing, including when roots have moved.
    mutating func merge(_ reports: [ScanResult], cache: inout LibraryCache) throws {
        var lookup: [String: UUID] = [:]
        for file in assets.values { lookup[file.identity] = file.id }
        let projects = Dictionary(grouping: assets.values.filter { $0.kind == .project }, by: { $0.url.path })
        var seen: [UUID: Set<UUID>] = [:]
        var complete: Set<UUID> = []
        var found: Set<UUID> = []
        for report in reports {
            let root = report.source
            guard sources[root.id] != nil else { continue }
            sources[root.id] = root
            if report.complete { complete.insert(root.id) }
            for item in report.entries {
                try Task.checkCancellation()
                guard !excluded.contains(item.identity) else { continue }
                let relative = root.folder
                    ? item.url.pathComponents.dropFirst(root.url.pathComponents.count).joined(separator: "/")
                    : item.url.lastPathComponent
                var file: FileAsset
                if item.status == .pending, lookup[item.identity] == nil,
                   let previous = projects[item.url.path], previous.count == 1, let original = previous.first {
                    // The open package may already have been replaced. Defer identity
                    // decisions until the editor closes, without claiming the new file.
                    assets[original.id]?.status = .pending
                    found.insert(original.id)
                    seen[root.id, default: []].insert(original.id)
                    continue
                }
                if let id = lookup[item.identity], let existing = assets[id] {
                    file = existing
                } else {
                    file = FileAsset(editionID: newEdition(), url: item.url, identity: item.identity, locations: [:])
                    lookup[item.identity] = file.id
                }
                file.locations[root.id] = relative
                file.url = item.url
                file.status = item.status
                if let date = item.modified { file.modified = date }
                if let metadata = item.metadata { cache.metadata[file.id] = metadata }
                assets[file.id] = file
                found.insert(file.id)
                seen[root.id, default: []].insert(file.id)
            }
        }
        let visited = Set(reports.map { $0.source.id })
        for (id, var file) in assets {
            if found.contains(id) {
                for root in file.locations.keys where complete.contains(root) && seen[root]?.contains(id) != true {
                    file.locations[root] = nil
                }
            } else if Set(file.locations.keys).isSubset(of: visited) {
                let uncertain = file.locations.keys.filter { !complete.contains($0) }
                if let key = uncertain.first {
                    let status = sources[key]?.status ?? .failed
                    file.status = status == .available ? .failed : status
                } else { file.status = .missing }
            }
            assets[id] = file
        }
    }
}
