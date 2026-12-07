import Foundation
import SongCore

package enum LibraryScope: Codable, Hashable, Sendable {
    case all, favorites, recent, collection(UUID), source(UUID)
}

package enum LibrarySort: String, CaseIterable, Codable, Sendable {
    case relevance = "一致度順", title = "名前順", recent = "最近開いた順"
}

package struct LibraryRow: Identifiable, Sendable {
    package let id: UUID
    package let title, version, language, formats, status: String
    package let assetIDs: [UUID]
    fileprivate let unorganizedKind: LibraryKind?
    package fileprivate(set) var match = ""
}

/// Presentation only. Every member keeps its own edition, files and actions.
package struct LibraryDisplayGroup: Identifiable, Sendable {
    package let title: String
    package let rows: [LibraryRow]
    package var id: UUID { rows[0].id }

    fileprivate init(_ row: LibraryRow) {
        title = row.title
        rows = [row]
    }

    fileprivate init(title: String, rows: [LibraryRow]) {
        self.title = title
        self.rows = rows
    }
}

private enum Field: String, Sendable {
    case title = "曲名", version = "版名", file = "ファイル名", alias = "別名"
    case language = "言語", collection = "コレクション"

    var isClassification: Bool { self == .language || self == .collection }
}

/// The original inputs verify that cached columns still apply after edits, moves or regrouping.
/// Never use folded values for display, file identity or alias expansion.
package struct LibraryKeys: Codable, Sendable {
    fileprivate let inputs: [String]
    fileprivate let folded: [String]

    fileprivate static func normalize(_ value: String) -> String {
        value.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

private struct SearchRecord: Sendable {
    let row: LibraryRow
    let edition: Edition
    let sources: Set<UUID>
    let fields: [Field]
    let keys: LibraryKeys

    init(edition: Edition, assets: [FileAsset], ledger: LibraryLedger, cache: LibraryCache) {
        self.edition = edition
        sources = Set(assets.flatMap { $0.locations.keys })
        let work = ledger.works[edition.workID]
        let metadata = assets.compactMap { cache.metadata[$0.id] }
        let name = work?.title ?? ""
        let languages = edition.language.isEmpty ? metadata.map(\.language) : [edition.language]
        let displayLanguages = languages.map { Syllabifier.displayName(for: $0) }
        var fields: [Field] = []
        var inputs: [String] = []
        func add(_ field: Field, _ value: String) {
            guard !value.isEmpty else { return }
            fields.append(field)
            inputs.append(value)
        }

        add(.title, name)
        add(.version, edition.version)
        for asset in assets { add(.file, asset.name) }
        for observed in metadata { add(.title, observed.title) }
        for alias in work?.aliases ?? [] { add(.alias, alias) }
        for (language, display) in zip(languages, displayLanguages) {
            add(.language, language)
            if display != language { add(.language, display) }
        }
        for label in edition.collections.compactMap({ ledger.collections[$0] }).sorted() {
            add(.collection, label)
        }
        self.fields = fields
        if let cached = cache.keys[edition.id], cached.inputs == inputs, cached.folded.count == inputs.count {
            keys = cached
        } else {
            keys = LibraryKeys(inputs: inputs, folded: inputs.map(LibraryKeys.normalize))
        }

        func labels(_ strings: [String]) -> String {
            var seen = Set<String>()
            return strings.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: "・")
        }
        let language = labels(displayLanguages)
        let canGroup = assets.count == 1 && name.isEmpty && edition.version.isEmpty
            && !assets[0].manual && !edition.needsChoice && edition.preferred == nil
        row = LibraryRow(
            id: edition.id, title: name.isEmpty ? (assets.first?.name ?? "") : name,
            version: edition.version, language: language.isEmpty ? "不明" : language,
            formats: labels(assets.map { $0.kind.rawValue }), status: labels(assets.map { $0.status.rawValue }),
            assetIDs: assets.map(\.id), unorganizedKind: canGroup ? assets[0].kind : nil
        )
    }

    func belongs(to scope: LibraryScope) -> Bool {
        switch scope {
        case .all: true
        case .favorites: edition.favorite
        case .recent: edition.recent != nil
        case .collection(let id): edition.collections.contains(id)
        case .source(let id): sources.contains(id)
        }
    }

    /// One literal match per token, across any fields. No expression syntax or locale transliteration.
    func match(_ tokens: [String], query: String) -> (rank: Int, row: LibraryRow)? {
        guard !tokens.isEmpty else { return (0, row) }
        var rank = 0
        var labels: [String] = []
        for token in tokens {
            var best = Int.max
            var matched: Int?
            for index in fields.indices {
                let value = keys.folded[index]
                guard let range = value.range(of: token, options: .literal) else { continue }
                let score = fields[index].isClassification ? 3 :
                    (value == token ? 0 : (range.lowerBound == value.startIndex ? 1 : 2))
                if score < best {
                    matched = index
                    best = score
                    if score == 0 { break }
                }
            }
            guard let index = matched else { return nil }
            rank += best
            let label = "\(fields[index].rawValue)「\(keys.inputs[index])」"
            if !labels.contains(label) { labels.append(label) }
        }
        if tokens.count > 1, fields.indices.contains(where: {
            !fields[$0].isClassification && keys.folded[$0] == query
        }) { rank = -1 }
        var result = row
        result.match = labels.joined(separator: "、")
        return (rank, result)
    }
}

/// Immutable, so a search on a background task can finish independently of the next scan.
package struct LibraryIndex: Sendable {
    private let records: [SearchRecord]
    package let keys: [UUID: LibraryKeys]

    package init(ledger: LibraryLedger, cache: LibraryCache) {
        let grouped = Dictionary(grouping: ledger.assets.values, by: \.editionID)
        var rows: [SearchRecord] = []
        var keys: [UUID: LibraryKeys] = [:]
        rows.reserveCapacity(grouped.count)
        keys.reserveCapacity(grouped.count)
        for (id, files) in grouped {
            guard let edition = ledger.editions[id] else { continue }
            let assets = files.sorted { a, b in
                if a.kind != b.kind {
                    func priority(_ kind: LibraryKind) -> Int {
                        switch kind { case .pdf: 0; case .word: 1; case .project: 2 }
                    }
                    return priority(a.kind) < priority(b.kind)
                }
                return a.url.path < b.url.path
            }
            let record = SearchRecord(edition: edition, assets: assets, ledger: ledger, cache: cache)
            rows.append(record)
            keys[id] = record.keys
        }
        self.keys = keys
        records = rows.sorted {
            if $0.row.title != $1.row.title { return $0.row.title < $1.row.title }
            if $0.row.version != $1.row.version { return $0.row.version < $1.row.version }
            return $0.row.id < $1.row.id
        }
    }

    package func search(_ query: String, scope: LibraryScope = .all, sort: LibrarySort = .relevance) throws -> [LibraryRow] {
        let normalized = LibraryKeys.normalize(query)
        let tokens = normalized.split(separator: " ").map(String.init)
        let byRecent = sort == .recent || (sort == .relevance && scope == .recent)
        var results: [(rank: Int, date: Date, row: LibraryRow)] = []
        results.reserveCapacity(records.count)
        for (offset, record) in records.enumerated() {
            if offset.isMultiple(of: 64) { try Task.checkCancellation() }
            guard record.belongs(to: scope), let match = record.match(tokens, query: normalized) else { continue }
            results.append((match.rank, record.edition.recent ?? .distantPast, match.row))
        }
        try Task.checkCancellation()
        if byRecent || (sort == .relevance && !tokens.isEmpty) {
            // Swift's stable sort preserves title/version/ID order for ties.
            results.sort {
                if sort == .relevance && $0.rank != $1.rank { return $0.rank < $1.rank }
                return byRecent && $0.date > $1.date
            }
        }
        try Task.checkCancellation()
        return results.map(\.row)
    }

    /// Filter first so a format switch never exposes a result outside the active scope.
    package func displayGroups(_ query: String, scope: LibraryScope = .all, sort: LibrarySort = .relevance,
                               grouped: Bool = true) throws -> [LibraryDisplayGroup] {
        let matches = try search(query, scope: scope, sort: sort)
        guard grouped else { return matches.map(LibraryDisplayGroup.init) }

        var names: [UUID: String] = [:]
        var projects: Set<String> = []
        for row in matches where row.unorganizedKind != nil {
            try Task.checkCancellation()
            let stem = (row.title as NSString).deletingPathExtension
            names[row.id] = stem
            if row.unorganizedKind == .project { projects.insert(stem) }
        }

        var byName: [String: [LibraryRow]] = [:]
        for row in matches {
            guard var name = names[row.id] else { continue }
            // Existing exports sometimes add a worksheet label. Keep every version
            // qualifier, and give an exact project filename precedence.
            if !projects.contains(name), let base = Self.projectName(forExport: name), projects.contains(base) {
                name = base
                names[row.id] = base
            }
            byName[name, default: []].append(row)
        }

        var results: [LibraryDisplayGroup] = []
        var emitted: Set<String> = []
        for row in matches {
            try Task.checkCancellation()
            guard let name = names[row.id], let siblings = byName[name],
                  (2...3).contains(siblings.count),
                  Set(siblings.compactMap(\.unorganizedKind)).count == siblings.count else {
                results.append(LibraryDisplayGroup(row))
                continue
            }
            guard emitted.insert(name).inserted else { continue }
            let ordered = [LibraryKind.pdf, .word, .project].compactMap { kind in
                siblings.first { $0.unorganizedKind == kind }
            }
            results.append(LibraryDisplayGroup(title: name, rows: ordered))
        }
        return results
    }

    private static func projectName(forExport stem: String) -> String? {
        var parts = stem.split(separator: "_", omittingEmptySubsequences: false)
        guard let index = parts.lastIndex(where: { $0 == "原文併記" || $0 == "歌唱練習" }), index > 0 else {
            return nil
        }
        parts.remove(at: index)
        return parts.joined(separator: "_")
    }
}
