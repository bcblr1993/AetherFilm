import Foundation

public enum MediaServerKind: String, Codable, CaseIterable, Hashable, Sendable {
    case jellyfin
    case emby

    public var label: String {
        switch self {
        case .jellyfin: "Jellyfin"
        case .emby: "Emby"
        }
    }

    public var defaultPort: Int { 8096 }
}

public struct MediaServerConnection: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var kind: MediaServerKind
    public var name: String
    public var baseURL: String
    public var username: String
    public var userID: String?
    public var serverName: String?

    public init(
        id: UUID = UUID(),
        kind: MediaServerKind,
        name: String,
        baseURL: String,
        username: String = "",
        userID: String? = nil,
        serverName: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.baseURL = baseURL
        self.username = username
        self.userID = userID
        self.serverName = serverName
    }

    public var endpoint: String { baseURL }

    public func validated() throws -> MediaServerConnection {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmedURL),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw FilmError.invalidConnection
        }
        components.scheme = scheme
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        guard let normalized = components.url?.absoluteString else {
            throw FilmError.invalidConnection
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        return MediaServerConnection(
            id: id,
            kind: kind,
            name: cleanName.isEmpty ? "\(kind.label) (\(host))" : cleanName,
            baseURL: normalized,
            username: cleanUser,
            userID: userID?.trimmingCharacters(in: .whitespacesAndNewlines),
            serverName: serverName?.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

public struct MediaServerAuthResult: Equatable, Sendable {
    public let userID: String
    public let accessToken: String
    public let serverName: String?

    public init(userID: String, accessToken: String, serverName: String? = nil) {
        self.userID = userID
        self.accessToken = accessToken
        self.serverName = serverName
    }
}

public struct MediaServerListing: Equatable, Sendable {
    public let items: [MediaItem]
    public let metadataByItemID: [String: NFOMetadata]

    public init(items: [MediaItem], metadataByItemID: [String: NFOMetadata] = [:]) {
        self.items = items
        self.metadataByItemID = metadataByItemID
    }
}

public protocol MediaServerProviding: Sendable {
    func authenticate(_ connection: MediaServerConnection, password: String) async throws -> MediaServerAuthResult
    func authenticateWithAPIKey(_ connection: MediaServerConnection, apiKey: String) async throws -> MediaServerAuthResult
    func listDirectory(_ connection: MediaServerConnection, accessToken: String, parentID: String?) async throws -> MediaServerListing
    func fileSize(_ connection: MediaServerConnection, accessToken: String, itemID: String) async throws -> Int64
    func readStream(_ connection: MediaServerConnection, accessToken: String, itemID: String, range: Range<Int64>) async throws -> Data
    func reportWatched(_ connection: MediaServerConnection, accessToken: String, itemID: String, watched: Bool) async throws
    func reportProgress(_ connection: MediaServerConnection, accessToken: String, itemID: String, positionSeconds: Double, isPaused: Bool) async throws
}

public struct OfflineDownloadRecord: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { itemID }
    public var itemID: String
    public var item: MediaItem
    public var localFileName: String
    public var subtitleFileName: String?
    public var totalBytes: Int64
    public var downloadedAt: Date

    public init(
        itemID: String,
        item: MediaItem,
        localFileName: String,
        subtitleFileName: String? = nil,
        totalBytes: Int64,
        downloadedAt: Date = Date()
    ) {
        self.itemID = itemID
        self.item = item
        self.localFileName = localFileName
        self.subtitleFileName = subtitleFileName
        self.totalBytes = totalBytes
        self.downloadedAt = downloadedAt
    }
}
