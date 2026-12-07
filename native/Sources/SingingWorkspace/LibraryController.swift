import SwiftUI
import AppKit
import MaterialLibrary
import UniformTypeIdentifiers

/// No reference to a SongFile or a binding crosses the scanner boundary.
final class OpenProjects: @unchecked Sendable {
    static let shared = OpenProjects()
    private let lock = NSLock()
    private var paths: [ObjectIdentifier: String] = [:]

    private func key(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        return path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
    }

    func update(_ owner: AnyObject, _ url: URL?) {
        lock.withLock { paths[ObjectIdentifier(owner)] = url.map(key) }
    }

    func contains(_ url: URL) -> Bool {
        let path = key(url)
        return lock.withLock { paths.values.contains { $0.caseInsensitiveCompare(path) == .orderedSame } }
    }
}

struct LibraryPreferences: Codable {
    var query = ""
    var scope = LibraryScope.all
    var sort = LibrarySort.relevance
    var selection: UUID?
    var sidebar = 205.0
    var list = 382.0
    var later = false
    // Missing in preferences saved before title grouping was added.
    var groupByTitle: Bool?
}

@MainActor
final class LibraryController: ObservableObject {
    static let shared = LibraryController()
    private let store: LibraryStore
    private let defaults: UserDefaults
    private let key = "materialLibrary.presentation.v1"
    private var scan: Task<Void, Never>?
    private var pendingRefresh = false
    private var lastScan = Date.distantPast
    private var searchTask: Task<[LibraryDisplayGroup], Error>?
    private var searchNumber = 0
    private var loading = false
    @Published private(set) var snapshot: LibrarySnapshot?
    @Published private(set) var groups: [LibraryDisplayGroup] = []
    @Published private(set) var scanning = false
    @Published var error: String?
    @Published var preferences: LibraryPreferences {
        didSet {
            defaults.set(try? JSONEncoder().encode(preferences), forKey: key)
            if oldValue.query != preferences.query || oldValue.scope != preferences.scope ||
                oldValue.sort != preferences.sort || oldValue.groupByTitle != preferences.groupByTitle {
                search()
            }
        }
    }

    private init() {
        let fm = FileManager.default
        var support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        var domain = UserDefaults.standard
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["SW_LIBRARY_TEST_ROOT"] {
            let root = URL(fileURLWithPath: path, isDirectory: true)
            support = root.appendingPathComponent("Support")
            caches = root.appendingPathComponent("Caches")
            domain = UserDefaults(suiteName: "org.syllablesfinder.library-test-" + root.lastPathComponent)!
        }
        #endif
        defaults = domain
        preferences = domain.data(forKey: key).flatMap { try? JSONDecoder().decode(LibraryPreferences.self, from: $0) } ?? .init()
        store = LibraryStore(directory: support.appendingPathComponent("SingingWorkspace/MaterialLibrary"),
                             cacheDirectory: caches.appendingPathComponent("SingingWorkspace/MaterialLibrary"))
    }

    var ledger: LibraryLedger { snapshot?.ledger ?? .init() }
    var selectedGroup: LibraryDisplayGroup? {
        guard let id = preferences.selection else { return nil }
        return groups.first { group in group.rows.contains { $0.id == id } }
    }
    var selected: LibraryRow? { selectedGroup?.rows.first { $0.id == preferences.selection } }

    // The list selects a title. The detail pane and all edits select a real edition.
    var listSelection: UUID? {
        get { selectedGroup?.id }
        set {
            guard let newValue, newValue != selectedGroup?.id else { return }
            preferences.selection = newValue
        }
    }
    var scopeName: String {
        switch preferences.scope {
        case .all: "すべての教材"
        case .favorites: "お気に入り"
        case .recent: "最近開いた教材"
        case .collection(let id): ledger.collections[id] ?? "コレクション"
        case .source(let id): ledger.sources[id]?.url.lastPathComponent ?? "登録した場所"
        }
    }

    private func accept(_ result: LibrarySnapshot) {
        guard result.generation >= (snapshot?.generation ?? 0) else { return }
        snapshot = result
        switch preferences.scope {
        case .collection(let id) where ledger.collections[id] == nil: preferences.scope = .all
        case .source(let id) where ledger.sources[id] == nil: preferences.scope = .all
        default: search()
        }
    }

    func appear() {
        guard !loading else { return }
        if snapshot != nil { refresh(automatic: true); return }
        loading = true
        Task {
            defer { loading = false }
            do {
                accept(try await store.load())
                refresh()
            } catch { self.error = error.localizedDescription }
        }
    }

    func search() {
        guard let index = snapshot?.index else { return }
        searchTask?.cancel()
        searchNumber += 1
        let number = searchNumber, p = preferences
        let task = Task.detached(priority: .userInitiated) {
            try index.displayGroups(p.query, scope: p.scope, sort: p.sort, grouped: p.groupByTitle ?? true)
        }
        searchTask = task
        Task {
            guard let matches = try? await task.value, number == self.searchNumber else { return }
            groups = matches
            if selectedGroup == nil { preferences.selection = groups.first?.id }
        }
    }

    func cancel() { pendingRefresh = false; scan?.cancel() }

    func refresh(automatic: Bool = false) {
        guard snapshot != nil, !ledger.sources.isEmpty else { return }
        if automatic && Date().timeIntervalSince(lastScan) < 25 { return }
        if scanning { if !automatic { pendingRefresh = true }; return }
        scanning = true
        lastScan = Date()
        scan = Task {
            defer {
                scanning = false
                scan = nil
                if pendingRefresh { pendingRefresh = false; refresh() }
            }
            do {
                let result = try await store.refresh { OpenProjects.shared.contains($0) }
                accept(result)
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }

    func change(_ action: LibraryChange) {
        Task {
            do {
                accept(try await store.apply(action))
                switch action {
                case .add, .reconnect, .reauthorize, .removeSource, .rebuild:
                    if scanning { scan?.cancel() }
                    refresh()
                default: break
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    func editorClosed(_ url: URL, original: Task<String?, Never>?) {
        guard snapshot != nil || loading else { return }
        scan?.cancel()
        Task {
            do {
                if let identity = await original?.value,
                   let updated = try await store.reconcileEditor(url, original: identity) { accept(updated) }
                refresh()
            } catch { self.error = error.localizedDescription }
        }
    }

    func didExport(_ url: URL, previous: String?) async throws -> Bool {
        let result = try await store.exported(url, replacing: previous)
        accept(result)
        guard result.ledger.contains(url) else { return false }
        scan?.cancel()
        refresh()
        return true
    }

    func choose(folder: Bool, reconnect: FileAsset? = nil, source: LibrarySource? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = reconnect == nil && source == nil
        panel.treatsFilePackagesAsDirectories = false
        panel.message = "取得済みのローカル教材を選択してください。ファイルの移動やコピーは行いません。"
        if !folder {
            panel.allowedContentTypes = [.pdf, .songProject] + ["docx", "doc"].compactMap { UTType(filenameExtension: $0) }
        }
        panel.begin { [weak self] response in
            guard let self, response == .OK, let first = panel.urls.first else { return }
            if let reconnect { self.change(.reconnect(reconnect.id, first)) }
            else if let source { self.change(.reauthorize(source.id, first)) }
            else { self.change(.add(panel.urls)) }
        }
    }

    func checked(_ file: FileAsset, then action: @escaping @MainActor (URL) async throws -> Void) {
        Task {
            do {
                try await Task.detached {
                    try LibraryScanner.verify(file.url, identity: file.identity)
                }.value
                try await action(file.url)
            } catch {
                self.error = "\(error.localizedDescription)\n最終確認場所：\(file.url.path)\n「再確認」または「場所を指定」をお試しください。"
            }
        }
    }

    func open(_ file: FileAsset, using openDocument: OpenDocumentAction) {
        checked(file) { [weak self] url in
            if file.kind == .project {
                if let document = NSDocumentController.shared.document(for: url) {
                    document.showWindows()
                } else {
                    // This build is not sandboxed. Ordinary bookmarks grant no write permission.
                    // If access is missing, ask for this document only and honor cancellation.
                    let writable = await Task.detached { FileManager.default.isWritableFile(atPath: url.path) }.value
                    if !writable {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.songProject]
                        panel.directoryURL = url.deletingLastPathComponent()
                        panel.message = "編集する文書を選び直して、書き込みを許可してください。"
                        guard await panel.begin() == .OK, let chosen = panel.url else { return }
                        try await Task.detached {
                            try LibraryScanner.verify(chosen, identity: file.identity)
                            guard FileManager.default.isWritableFile(atPath: chosen.path) else {
                                throw LibraryProblem("この文書に書き込めません。アクセス権を確認してください。")
                            }
                        }.value
                        try await openDocument(at: chosen)
                    } else { try await openDocument(at: url) }
                }
            } else {
                guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else {
                    throw LibraryProblem("\(file.kind.rawValue)を開けるアプリがありません。")
                }
                _ = try await NSWorkspace.shared.open(url, configuration: .init())
            }
            self?.change(.opened(file.editionID, Date()))
        }
    }
}
