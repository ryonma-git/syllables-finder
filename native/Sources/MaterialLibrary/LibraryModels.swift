import Foundation

package enum LibraryStatus: String, Codable, Sendable {
    case available = "利用可能"
    case missing = "見つかりません"
    case offline = "外付けドライブが接続されていません"
    case denied = "この場所へのアクセスを再許可してください"
    case damaged = "文書が破損しています"
    case unsupported = "未対応の文書形式です"
    case pending = "編集中・閉じた後に再確認"
    case cloud = "クラウド未取得"
    case failed = "読み取りに失敗しました"
}

package enum LibraryKind: String, Codable, Sendable {
    case pdf = "PDF", word = "Word", project = "編集用文書"

    package init?(_ url: URL) {
        switch url.pathExtension.lowercased() {
        case "pdf": self = .pdf
        case "docx", "doc": self = .word
        case "songproj": self = .project
        default: return nil
        }
    }
}

package struct LibrarySource: Codable, Sendable, Identifiable {
    package var id = UUID()
    package var url: URL
    package var bookmark: Data
    package var folder: Bool
    package var status: LibraryStatus = .available
}

package struct LibraryMetadata: Codable, Sendable {
    package var title = ""
    package var language = ""
    package var documentID: UUID?
    package var revision: UInt64?
    package var stamp = ""
}

package struct Work: Codable, Sendable, Identifiable {
    package var id = UUID()
    package var title = ""
    package var aliases: [String] = []
}

package struct Edition: Codable, Sendable, Identifiable {
    package var id = UUID()
    package var workID: UUID
    package var version = ""
    package var language = ""
    package var favorite = false
    package var recent: Date?
    package var collections: Set<UUID> = []
    package var preferred: UUID?
    // If a preferred file is detached, require an explicit choice even with one candidate.
    package var needsChoice = false
}

package struct FileAsset: Codable, Sendable, Identifiable {
    package var id = UUID()
    package var editionID: UUID
    package var url: URL
    package var identity: String
    package var locations: [UUID: String]
    package var modified: Date?
    package var status: LibraryStatus = .available
    package var manual = false
    package var kind: LibraryKind { LibraryKind(url) ?? .project }
    package var name: String { url.lastPathComponent }
}

package struct LibraryLedger: Codable, Sendable {
    package var sources: [UUID: LibrarySource] = [:]
    package var works: [UUID: Work] = [:]
    package var editions: [UUID: Edition] = [:]
    package var assets: [UUID: FileAsset] = [:]
    package var collections: [UUID: String] = [:]
    package var excluded: Set<String> = []
    package init() {}
}

package struct LibraryCache: Codable, Sendable {
    package var metadata: [UUID: LibraryMetadata] = [:]
    package var keys: [UUID: LibraryKeys] = [:]
    package init() {}
}
