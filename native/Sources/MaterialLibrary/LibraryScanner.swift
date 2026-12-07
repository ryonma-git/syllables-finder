import Darwin
import Foundation
import SongCore

package struct ScanEntry: Sendable {
    package var url: URL
    package var identity: String
    package var modified: Date?
    package var status: LibraryStatus
    package var metadata: LibraryMetadata?
}

package struct ScanResult: Sendable {
    package var source: LibrarySource
    package var entries: [ScanEntry]
    package var complete: Bool
}

/// Synchronous by design. Call from a cancellable background task, never on MainActor.
package enum LibraryScanner {
    // The current app has neither App Sandbox nor bookmark entitlements. Store an
    // ordinary, non-authorizing bookmark and a guard against path fallback.
    private struct Anchor: Codable {
        var bookmark: Data
        var identity: String
    }

    private struct Problem: LocalizedError {
        let status: LibraryStatus
        var errorDescription: String? {
            switch status {
            case .denied: "この場所へのアクセスを再許可してください。"
            case .offline: "外付けドライブが接続されていません。"
            case .missing: "元のファイルが見つかりません。「場所を指定」で再接続してください。"
            case .unsupported: "ローカルのフォルダ、PDF、Word、編集用文書を指定してください。リンクは登録できません。"
            case .cloud: "未取得の項目です。Finderでダウンロードしてから再確認してください。"
            case .damaged: "編集用文書の内容を読み取れません。"
            default: "読み取りに失敗しました。場所とアクセス権を確認してください。"
            }
        }
    }

    // Disable materialization only on this thread, including between a stat and an
    // open. The body is synchronous so the original policy is restored on that thread.
    private static func localOnly<T>(_ body: () throws -> T) rethrows -> T {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, scope = IOPOL_SCOPE_THREAD
        let original = getiopolicy_np(type, scope)
        let changed = original >= 0 && setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0
        defer { if changed { setiopolicy_np(type, scope, original) } }
        return try body()
    }

    package static func register(_ url: URL) throws -> LibrarySource {
        try localOnly {
            let item = try Item(url)
            let folder = item.directory && !item.project
            guard (folder || item.supported), !item.skip else { throw Problem(status: .unsupported) }
            try item.requireLocalCopy()
            let data = try makeBookmark(item)
            return LibrarySource(url: url, bookmark: data, folder: folder)
        }
    }

    static func anchorIdentity(_ source: LibrarySource) -> String? {
        try? PropertyListDecoder().decode(Anchor.self, from: source.bookmark).identity
    }

    private static func makeBookmark(_ item: Item) throws -> Data {
        let data = try item.url.bookmarkData(options: .withoutImplicitSecurityScope,
                                             includingResourceValuesForKeys: nil, relativeTo: nil)
        return try PropertyListEncoder().encode(Anchor(bookmark: data, identity: item.identity))
    }

    // AppKit can allocate the kernel document ID on the very first safe save.
    // Accept the transition only for that editor session, at the original URL,
    // with the same volume and creation date (AppKit rounds through Date). Copies cannot match
    // an already assigned kernel document ID.
    static func savedProjectIdentity(_ url: URL, original: String) throws -> String? {
        try localOnly {
            let item = try Item(URL(fileURLWithPath: url.path, isDirectory: true))
            guard item.project, !item.skip, !item.cloud, item.documentID != nil,
                  sameCreation(original: original, volume: item.volume, birth: item.info.st_birthtimespec)
            else { return nil }
            return item.identity
        }
    }

    static func sameCreation(original: String, volume: String, birth: timespec) -> Bool {
        guard original.hasPrefix(volume + ":"), !original.contains(":doc-"),
              let date = original.split(separator: ":").last else { return false }
        let parts = date.split(separator: ".")
        guard parts.count == 2, let seconds = Int64(parts[0]), let nanos = Int64(parts[1]) else { return false }
        let difference = Double(seconds) - Double(birth.tv_sec) + (Double(nanos) - Double(birth.tv_nsec)) * 1e-9
        return abs(difference) < 0.000001
    }

    package static func identity(_ url: URL) throws -> String {
        try localOnly { try Item(url).identity }
    }

    package static func verify(_ url: URL, identity: String) throws {
        do {
            try localOnly {
                let item = try Item(url)
                guard !item.skip, item.supported, item.identity == identity else { throw Problem(status: .missing) }
                try item.requireLocalCopy()
                if item.project { try item.document().requireLocalCopy() }
            }
        } catch { throw Problem(status: status(error, at: url)) }
    }

    package static func scan(_ source: LibrarySource, previous: [String: LibraryMetadata],
                             isOpen: @Sendable (URL) -> Bool) throws -> ScanResult {
        try localOnly {
            try Task.checkCancellation()
            var result = ScanResult(source: source, entries: [], complete: true)
            do {
                let anchor = try PropertyListDecoder().decode(Anchor.self, from: source.bookmark)
                var stale = false
                let resolved = try URL(resolvingBookmarkData: anchor.bookmark,
                                       options: [.withoutUI, .withoutMounting, .withoutImplicitStartAccessing],
                                       relativeTo: nil, bookmarkDataIsStale: &stale)
                let root = try Item(resolved)
                guard root.identity == anchor.identity, !root.skip,
                      source.folder ? (root.directory && !root.project) : root.supported
                else { throw Problem(status: .missing) }
                if stale || resolved.path != source.url.path { result.source.bookmark = try makeBookmark(root) }
                result.source.url = resolved
                result.source.status = .available
                if source.folder {
                    try root.requireLocalCopy()
                    var directories = [root]
                    while let directory = directories.popLast() {
                        try Task.checkCancellation()
                        do {
                            for child in try directory.children() {
                                try Task.checkCancellation()
                                do {
                                    let item = try Item(child, within: root)
                                    guard !item.skip else { continue }
                                    if item.supported {
                                        result.entries.append(entry(item, previous: previous, isOpen: isOpen))
                                    } else if item.directory {
                                        try item.requireLocalCopy()
                                        directories.append(item)
                                    }
                                } catch let problem as Problem where problem.status == .unsupported {
                                    // A symlink, special file, other mount or excluded package.
                                    continue
                                } catch {
                                    partial(&result, error, at: child)
                                }
                            }
                        } catch is CancellationError { throw CancellationError() }
                        catch {
                            partial(&result, error, at: directory.url)
                        }
                    }
                    // A disconnected or replaced root does not prove that its children disappeared.
                    guard try identity(resolved) == root.identity else { throw Problem(status: .missing) }
                } else {
                    result.entries.append(entry(root, previous: previous, isOpen: isOpen))
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                result.source.status = status(error, at: source.url)
                result.complete = false
            }
            try Task.checkCancellation()
            return result
        }
    }

    // Losing a directory mid-enumeration says nothing about other unvisited files.
    private static func partial(_ result: inout ScanResult, _ error: Error, at url: URL) {
        result.complete = false
        let failure = status(error, at: url)
        result.source.status = failure == .missing ? .failed : failure
    }

    private static func status(_ error: Error, at url: URL) -> LibraryStatus {
        let code: LibraryStatus
        switch error {
        case let problem as Problem: code = problem.status
        case CocoaError.fileReadNoPermission: code = .denied
        case CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile: code = .missing
        case is DecodingError: code = .damaged
        case SongError.unsupportedVersion: code = .unsupported
        case is SongError: code = .damaged
        default: code = .failed
        }
        if code != .denied, url.pathComponents.count > 2, url.pathComponents[1] == "Volumes",
           !FileManager.default.fileExists(atPath: "/Volumes/" + url.pathComponents[2]) { return .offline }
        return code
    }

    private static func entry(_ item: Item, previous: [String: LibraryMetadata],
                              isOpen: @Sendable (URL) -> Bool) -> ScanEntry {
        var result = ScanEntry(url: item.url, identity: item.identity, modified: item.modified,
                               status: .available, metadata: previous[item.identity])
        do {
            try item.requireLocalCopy()
            guard item.project else { return result }
            guard !isOpen(item.url) else { result.status = .pending; return result }
            let json = try item.document()
            try json.requireLocalCopy()
            result.modified = json.modified
            if result.metadata?.stamp == json.stamp { return result }
            guard !isOpen(item.url) else { result.status = .pending; return result }
            let document = try SongDocument.decode(json.read())
            guard !isOpen(item.url) else { result.status = .pending; return result }
            result.metadata = LibraryMetadata(title: document.metadata.title,
                                              language: Syllabifier.displayName(for: document.metadata.sourceLanguage),
                                              documentID: document.id, revision: document.revision, stamp: json.stamp)
        } catch {
            let failure = status(error, at: item.url)
            result.status = failure == .missing ? .damaged : failure
        }
        return result
    }

    private static func fileError() -> Problem {
        switch errno {
        case EACCES, EPERM: Problem(status: .denied)
        case ENOENT, ENOTDIR: Problem(status: .missing)
        case ENXIO, ENODEV, ESTALE: Problem(status: .offline)
        case ELOOP: Problem(status: .unsupported)
        default: Problem(status: .failed)
        }
    }

    private struct Item {
        let url: URL
        let info: stat
        let volume: String
        let skip: Bool
        let cloud: Bool
        let documentID: Int?

        var directory: Bool { info.st_mode & S_IFMT == S_IFDIR }
        var project: Bool { directory && url.pathExtension.lowercased() == "songproj" }
        var supported: Bool {
            project || (!directory && ["pdf", "doc", "docx"].contains(url.pathExtension.lowercased()))
        }
        var birth: String { "\(info.st_birthtimespec.tv_sec).\(info.st_birthtimespec.tv_nsec)" }
        var identity: String {
            if let documentID { return "\(volume):doc-\(documentID)" }
            return "\(volume):\(info.st_ino):\(birth)"
        }
        var modified: Date {
            Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        }
        var stamp: String {
            "\(identity):\(info.st_size):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
        }

        // Darwin's public temporary paths begin with these fixed system aliases.
        // Expand only these prefixes, never a link encountered inside the chosen tree.
        private static func path(_ url: URL) -> String {
            let path = url.path
            if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { return "/private" + path }
            return path
        }

        init(_ url: URL, within root: Item? = nil) throws {
            guard url.isFileURL, !url.pathComponents.contains("..") else { throw Problem(status: .unsupported) }
            var attributes = stat()
            guard fstatat(AT_FDCWD, Self.path(url), &attributes, AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
                throw fileError()
            }
            let type = attributes.st_mode & S_IFMT
            guard type == S_IFREG || type == S_IFDIR,
                  root == nil || root?.info.st_dev == attributes.st_dev else { throw Problem(status: .unsupported) }
            self.url = url
            info = attributes
            let name = url.lastPathComponent
            let dataless = attributes.st_flags & UInt32(SF_DATALESS) != 0
            var keys: Set<URLResourceKey> = [.isHiddenKey, .isPackageKey, .isAliasFileKey, .ubiquitousItemDownloadingStatusKey]
            if root == nil { keys.formUnion([.volumeUUIDStringKey, .volumeIsLocalKey]) }
            let project = type == S_IFDIR && url.pathExtension.lowercased() == "songproj"
            if project && !dataless { keys.insert(.documentIdentifierKey) }
            let values = try url.resourceValues(forKeys: keys)
            documentID = project ? values.documentIdentifier.flatMap { $0 > 0 ? $0 : nil } : nil
            guard values.volumeIsLocal != false else { throw Problem(status: .unsupported) }
            volume = root?.volume ?? values.volumeUUIDString ?? "device-\(attributes.st_dev)"
            cloud = dataless || values.ubiquitousItemDownloadingStatus == .notDownloaded
            skip = name.hasPrefix(".") || name.hasPrefix("~$") || name.hasSuffix("~")
                || name == "Backups.backupdb" || values.isHidden == true || values.isAliasFile == true
                || (type == S_IFDIR && values.isPackage == true && url.pathExtension.lowercased() != "songproj")
        }

        func requireLocalCopy() throws {
            if cloud { throw Problem(status: .cloud) }
            if access(Self.path(url), R_OK) != 0 { throw fileError() }
        }

        func document() throws -> Item {
            do {
                let json = try Item(url.appendingPathComponent("document.json", isDirectory: false), within: self)
                guard !json.directory, !json.skip else { throw Problem(status: .damaged) }
                return json
            } catch let issue as Problem where issue.status == .unsupported || issue.status == .missing {
                throw Problem(status: .damaged)
            }
        }

        // No file presenter, editor model or FileWrapper is involved. The only
        // document read is the fixed, regular JSON file through a no-follow FD.
        func read() throws -> Data {
            guard (0...20_000_000).contains(info.st_size) else { throw Problem(status: .damaged) }
            let fd = open(Self.path(url), O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw fileError() }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            try check(fd)
            let bytes = try handle.read(upToCount: Int(info.st_size)) ?? Data()
            try check(fd)
            guard bytes.count == info.st_size, try Item(url, within: self).stamp == stamp else {
                throw Problem(status: .failed)
            }
            return bytes
        }

        private func check(_ fd: Int32) throws {
            var current = stat()
            guard fstat(fd, &current) == 0 else { throw fileError() }
            guard current.st_dev == info.st_dev, current.st_ino == info.st_ino,
                  current.st_size == info.st_size, current.st_flags & UInt32(SF_DATALESS) == 0,
                  current.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                  current.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec
            else { throw Problem(status: .failed) }
        }

        func children() throws -> [URL] {
            let fd = open(Self.path(url), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard fd >= 0 else { throw fileError() }
            do { try check(fd) } catch { close(fd); throw error }
            guard let stream = fdopendir(fd) else { let error = fileError(); close(fd); throw error }
            defer { closedir(stream) }
            var children = [URL]()
            while true {
                try Task.checkCancellation()
                errno = 0
                guard let dirent = readdir(stream) else {
                    if errno != 0 { throw fileError() }
                    break
                }
                let name = withUnsafePointer(to: &dirent.pointee.d_name) {
                    FileManager.default.string(withFileSystemRepresentation: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self),
                                               length: Int(dirent.pointee.d_namlen))
                }
                guard !name.hasPrefix("."), !name.hasPrefix("~$"), name != "Backups.backupdb" else { continue }
                children.append(url.appendingPathComponent(name, isDirectory: dirent.pointee.d_type == DT_DIR))
            }
            try check(fd)
            return children
        }
    }
}
