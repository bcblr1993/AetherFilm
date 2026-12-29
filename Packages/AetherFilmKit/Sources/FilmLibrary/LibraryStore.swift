import Foundation
import FilmDomain

public struct NASBrowseState: Codable, Equatable, Sendable {
    public var lastPath: String
    public var lastItemID: String?
    public var favoritePaths: [String]

    public init(lastPath: String = "", lastItemID: String? = nil, favoritePaths: [String] = []) {
        self.lastPath = lastPath
        self.lastItemID = lastItemID
        self.favoritePaths = favoritePaths
    }
}

public struct LibrarySnapshot: Codable, Sendable {
    public var schema: Int = 1
    public var localItems: [MediaItem] = []
    public var recentItems: [MediaItem] = []
    public var connections: [SMBConnection] = []
    public var webdavConnections: [WebDAVConnection] = []
    public var mediaServerConnections: [MediaServerConnection] = []
    public var progress: [String: PlaybackProgress] = [:]
    public var nasBrowse: [String: NASBrowseState] = [:]
    public var favoriteItemIDs: [String] = []
    public var playlists: [MediaPlaylist] = []
    public var savedItems: [String: MediaItem] = [:]
    public var offlineDownloads: [String: OfflineDownloadRecord] = [:]
    public var nfoCache: [String: NFOMetadata] = [:]
    public var sortOrder: MediaSortOrder = .name
    public var sortAscending: Bool = true
    public var automaticallyPlayNext = true
    public var repeatMode: MediaRepeatMode = .playNext
    public var skipInterval: Double = 10
    public var introSkipDuration: Double = 85
    public var preferredSubtitleLanguage: String = "zh-Hans"
    public var preferredAudioLanguage: String = "zh-Hans"
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case schema, localItems, recentItems, connections, webdavConnections, mediaServerConnections
        case progress, nasBrowse, favoriteItemIDs, playlists, savedItems, offlineDownloads, nfoCache
        case sortOrder, sortAscending, automaticallyPlayNext, repeatMode, skipInterval, introSkipDuration
        case preferredSubtitleLanguage, preferredAudioLanguage
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schema = try values.decode(Int.self, forKey: .schema)
        localItems = try values.decode([MediaItem].self, forKey: .localItems)
        recentItems = try values.decode([MediaItem].self, forKey: .recentItems)
        connections = try values.decode([SMBConnection].self, forKey: .connections)
        webdavConnections = try values.decodeIfPresent([WebDAVConnection].self, forKey: .webdavConnections) ?? []
        mediaServerConnections = try values.decodeIfPresent([MediaServerConnection].self, forKey: .mediaServerConnections) ?? []
        progress = try values.decode([String: PlaybackProgress].self, forKey: .progress)
        nasBrowse = try values.decodeIfPresent([String: NASBrowseState].self, forKey: .nasBrowse) ?? [:]
        favoriteItemIDs = try values.decodeIfPresent([String].self, forKey: .favoriteItemIDs) ?? []
        playlists = try values.decodeIfPresent([MediaPlaylist].self, forKey: .playlists) ?? []
        savedItems = try values.decodeIfPresent([String: MediaItem].self, forKey: .savedItems) ?? [:]
        offlineDownloads = try values.decodeIfPresent([String: OfflineDownloadRecord].self, forKey: .offlineDownloads) ?? [:]
        nfoCache = try values.decodeIfPresent([String: NFOMetadata].self, forKey: .nfoCache) ?? [:]
        sortOrder = try values.decodeIfPresent(MediaSortOrder.self, forKey: .sortOrder) ?? .name
        sortAscending = try values.decodeIfPresent(Bool.self, forKey: .sortAscending) ?? true
        let autoPlay = try values.decodeIfPresent(Bool.self, forKey: .automaticallyPlayNext) ?? true
        automaticallyPlayNext = autoPlay
        repeatMode = try values.decodeIfPresent(MediaRepeatMode.self, forKey: .repeatMode) ?? (autoPlay ? .playNext : .off)
        skipInterval = try values.decodeIfPresent(Double.self, forKey: .skipInterval) ?? 10
        introSkipDuration = try values.decodeIfPresent(Double.self, forKey: .introSkipDuration) ?? 85
        preferredSubtitleLanguage = try values.decodeIfPresent(String.self, forKey: .preferredSubtitleLanguage) ?? "zh-Hans"
        preferredAudioLanguage = try values.decodeIfPresent(String.self, forKey: .preferredAudioLanguage) ?? "zh-Hans"
    }
}

public enum LibraryBackup {
    public static func export(snapshot: LibrarySnapshot) throws -> Data {
        guard snapshot.schema == 1 else { throw FilmError.unsupportedSchema }
        var portable = snapshot
        // Offline downloads point to device-local files and security-scoped bookmarks are machine-local.
        portable.offlineDownloads = [:]
        portable.localItems = snapshot.localItems.map { item in
            var copy = item
            copy.bookmark = nil
            return copy
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(portable)
    }

    public static func merge(backupData: Data, into existing: LibrarySnapshot) throws -> LibrarySnapshot {
        let imported: LibrarySnapshot
        do {
            imported = try JSONDecoder().decode(LibrarySnapshot.self, from: backupData)
        } catch {
            throw FilmError.corruptLibrary
        }
        guard imported.schema == 1 else { throw FilmError.unsupportedSchema }
        var merged = existing

        for conn in imported.connections where !merged.connections.contains(where: { $0.id == conn.id }) {
            merged.connections.append(conn)
        }
        for dav in imported.webdavConnections where !merged.webdavConnections.contains(where: { $0.id == dav.id }) {
            merged.webdavConnections.append(dav)
        }
        for srv in imported.mediaServerConnections where !merged.mediaServerConnections.contains(where: { $0.id == srv.id }) {
            merged.mediaServerConnections.append(srv)
        }
        for favID in imported.favoriteItemIDs where !merged.favoriteItemIDs.contains(favID) {
            merged.favoriteItemIDs.append(favID)
        }
        for playlist in imported.playlists where !merged.playlists.contains(where: { $0.id == playlist.id }) {
            merged.playlists.append(playlist)
        }
        for (id, item) in imported.savedItems where merged.savedItems[id] == nil {
            merged.savedItems[id] = item
        }
        for (id, nfo) in imported.nfoCache where merged.nfoCache[id] == nil {
            merged.nfoCache[id] = nfo
        }
        for (id, record) in imported.progress {
            if let current = merged.progress[id] {
                if record.updatedAt > current.updatedAt {
                    merged.progress[id] = record
                }
            } else {
                merged.progress[id] = record
            }
        }
        merged.sortOrder = imported.sortOrder
        merged.sortAscending = imported.sortAscending
        merged.automaticallyPlayNext = imported.automaticallyPlayNext
        merged.repeatMode = imported.repeatMode
        merged.skipInterval = imported.skipInterval
        merged.introSkipDuration = imported.introSkipDuration
        merged.preferredSubtitleLanguage = imported.preferredSubtitleLanguage
        merged.preferredAudioLanguage = imported.preferredAudioLanguage
        return merged
    }
}

public actor LibraryStore {
    private let url: URL
    private var state = LibrarySnapshot()
    private var isLoaded = false

    public init(url: URL) { self.url = url }

    public func load() throws -> LibrarySnapshot {
        guard !isLoaded else { return state }
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                let data = try Data(contentsOf: url)
                let decoded = try JSONDecoder().decode(LibrarySnapshot.self, from: data)
                guard decoded.schema == 1 else { throw FilmError.unsupportedSchema }
                state = decoded
            } catch let error as FilmError { throw error }
            catch { throw FilmError.corruptLibrary }
        }
        isLoaded = true
        return state
    }

    public func save(_ snapshot: LibrarySnapshot) throws {
        if !isLoaded { _ = try load() }
        guard snapshot.schema == 1 else { throw FilmError.unsupportedSchema }
        let data = try JSONEncoder().encode(snapshot)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        state = snapshot
    }
}
