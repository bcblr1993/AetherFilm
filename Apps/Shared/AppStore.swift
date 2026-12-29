import Foundation
import Observation
import FilmDomain
import FilmLibrary
import FilmSources

enum AppSection: Hashable, Identifiable {
    case local, movies, tvShows, continueWatching, favorites, downloads, playlist(UUID), smb(UUID), webdav(UUID), mediaServer(UUID)
    var id: String {
        switch self {
        case .local: "local"
        case .movies: "movies"
        case .tvShows: "tvShows"
        case .continueWatching: "continue"
        case .favorites: "favorites"
        case .downloads: "downloads"
        case .playlist(let id): "playlist:\(id.uuidString)"
        case .smb(let id): id.uuidString
        case .webdav(let id): "webdav:\(id.uuidString)"
        case .mediaServer(let id): "mediaServer:\(id.uuidString)"
        }
    }
}

struct MediaServerDraft: Sendable {
    var kind: MediaServerKind = .jellyfin
    var name = ""
    var baseURL = ""
    var username = ""
    var password = ""
    var apiKey = ""
    var useAPIKey = false

    var isValid: Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else {
            return false
        }
        if useAPIKey {
            return !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct WebDAVConnectionDraft: Sendable {
    var name = ""
    var host = ""
    var port = "443"
    var directory = ""
    var username = ""
    var password = ""
    var useHTTPS = true

    init(name: String = "", host: String = "", port: String = "443", directory: String = "",
         username: String = "", password: String = "", useHTTPS: Bool = true) {
        self.name = name
        self.host = host
        self.port = port
        self.directory = directory
        self.username = username
        self.password = password
        self.useHTTPS = useHTTPS
    }

    init(connection: WebDAVConnection) {
        self.name = connection.name
        self.host = connection.host
        self.port = String(connection.port)
        self.directory = connection.rootPath
        self.username = connection.username
        self.password = ""
        self.useHTTPS = connection.useHTTPS
    }

    var isValid: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && portNumber != nil
    }

    var portNumber: UInt16? {
        guard let value = UInt16(port), value > 0 else { return nil }
        return value
    }
}

@MainActor @Observable final class AppStore {
    struct PreparedPlayback: Sendable {
        let url: URL
        let sessionID: UUID
    }
    var snapshot = LibrarySnapshot()
    var section: AppSection = .local
    var currentPath = ""
    var directoryItems: [MediaItem] = []
    var watchFilter: MediaWatchFilter = .all
    var isLoading = false
    var isImporting = false
    var errorMessage: String?
    var playingItem: MediaItem?
    var replayTrigger = UUID()
    var mediaServerTrail: [(id: String, name: String)] = []
    var activeDownloadProgress: [String: Double] = [:]
    private(set) var playbackErrorMessage: String?

    @ObservationIgnored let library: LibraryStore
    @ObservationIgnored let smb: any SMBFileProviding
    @ObservationIgnored let webdav: any WebDAVFileProviding
    @ObservationIgnored let mediaServer: any MediaServerProviding
    @ObservationIgnored let downloadsDirectory: URL
    @ObservationIgnored let credentialsReader: (@MainActor (SMBConnection) throws -> SMBCredentials)?
    @ObservationIgnored let mediaServerTokenReader: (@MainActor (MediaServerConnection) throws -> String)?
    @ObservationIgnored var activeDownloadTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var browseGeneration = UUID()
    @ObservationIgnored private var stream: SMBStreamingServer?
    @ObservationIgnored private var activeAccess: URL?
    @ObservationIgnored private var queue: [MediaItem] = []
    @ObservationIgnored private var lastSavedAt: Date = .distantPast
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var loadingTask: Task<Void, Never>?
    @ObservationIgnored private var playbackGeneration = UUID()
    @ObservationIgnored private var playbackItemID: String?
    @ObservationIgnored private var automaticWatchedInCurrentPlayback = false
    @ObservationIgnored private var playbackProgressFailed = false
    @ObservationIgnored private var persistenceTask: Task<Void, Error>?
    @ObservationIgnored private var subtitleCacheURLs: [URL] = []
    #if DEBUG
    @ObservationIgnored private var fixtureMarker: URL?
    #endif

    init(library: LibraryStore? = nil, smb: (any SMBFileProviding)? = nil,
         webdav: (any WebDAVFileProviding)? = nil,
         mediaServer: (any MediaServerProviding)? = nil,
         downloadsDirectory: URL? = nil,
         credentialsReader: (@MainActor (SMBConnection) throws -> SMBCredentials)? = nil,
         mediaServerTokenReader: (@MainActor (MediaServerConnection) throws -> String)? = nil) {
        self.credentialsReader = credentialsReader
        self.mediaServerTokenReader = mediaServerTokenReader
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            let session = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--ui-test-session=") }?
                .split(separator: "=", maxSplits: 1).last.map(String.init) ?? UUID().uuidString
            let safeSession = session.filter { $0.isLetter || $0.isNumber || $0 == "-" }
            self.library = library ?? LibraryStore(url: FileManager.default.temporaryDirectory
                .appendingPathComponent("AetherFilmUI-\(safeSession)/library.json"))
            self.downloadsDirectory = downloadsDirectory ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("AetherFilmUI-\(safeSession)/Downloads")
            self.smb = smb ?? UIFixtureSMBProvider()
            self.webdav = webdav ?? WebDAVProvider()
            self.mediaServer = mediaServer ?? JellyfinEmbyProvider()
            self.fixtureMarker = FileManager.default.temporaryDirectory.appendingPathComponent("AetherFilmUI-\(safeSession)/seeded")
        } else {
            self.library = library ?? LibraryStore(url: support.appendingPathComponent("AetherFilm/library.json"))
            self.downloadsDirectory = downloadsDirectory ?? support.appendingPathComponent("AetherFilm/Downloads")
            self.smb = smb ?? SMBProvider()
            self.webdav = webdav ?? WebDAVProvider()
            self.mediaServer = mediaServer ?? JellyfinEmbyProvider()
        }
        #else
        self.library = library ?? LibraryStore(url: support.appendingPathComponent("AetherFilm/library.json"))
        self.downloadsDirectory = downloadsDirectory ?? support.appendingPathComponent("AetherFilm/Downloads")
        self.smb = smb ?? SMBProvider()
        self.webdav = webdav ?? WebDAVProvider()
        self.mediaServer = mediaServer ?? JellyfinEmbyProvider()
        #endif
    }

    var localItems: [MediaItem] {
        MediaFormats.sorted(snapshot.localItems.filter(\.isVideo), by: snapshot.sortOrder, ascending: snapshot.sortAscending)
    }
    var connections: [SMBConnection] { snapshot.connections }
    var webdavConnections: [WebDAVConnection] { snapshot.webdavConnections }
    var mediaServerConnections: [MediaServerConnection] { snapshot.mediaServerConnections }
    var playlists: [MediaPlaylist] { snapshot.playlists }
    var selectedConnection: SMBConnection? {
        guard case .smb(let id) = section else { return nil }
        return connections.first { $0.id == id }
    }
    var selectedWebDAVConnection: WebDAVConnection? {
        guard case .webdav(let id) = section else { return nil }
        return webdavConnections.first { $0.id == id }
    }
    var selectedMediaServer: MediaServerConnection? {
        guard case .mediaServer(let id) = section else { return nil }
        return mediaServerConnections.first { $0.id == id }
    }
    var selectedPlaylist: MediaPlaylist? {
        guard case .playlist(let id) = section else { return nil }
        return playlists.first { $0.id == id }
    }
    var activeRemoteSource: (id: UUID, name: String, rootPath: String)? {
        if let smb = selectedConnection {
            return (smb.id, smb.name, smb.rootPath)
        }
        if let dav = selectedWebDAVConnection {
            return (dav.id, dav.name, dav.rootPath)
        }
        return nil
    }
    var continueItems: [MediaItem] {
        let all = snapshot.localItems + snapshot.recentItems
        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted && progress(for: $0)?.canContinue == true }
            .sorted { (progress(for: $0)?.updatedAt ?? .distantPast) > (progress(for: $1)?.updatedAt ?? .distantPast) }
    }
    var favoriteItems: [MediaItem] {
        let favSet = Set(snapshot.favoriteItemIDs)
        guard !favSet.isEmpty else { return [] }
        let all = snapshot.localItems + Array(snapshot.savedItems.values) + snapshot.recentItems + directoryItems
        var seen = Set<String>()
        let matched = all.filter { $0.isVideo && favSet.contains($0.id) && seen.insert($0.id).inserted }
        return MediaFormats.sorted(matched, by: snapshot.sortOrder, ascending: snapshot.sortAscending)
    }
    func items(for playlist: MediaPlaylist) -> [MediaItem] {
        let all = snapshot.localItems + Array(snapshot.savedItems.values) + snapshot.recentItems + directoryItems
        var lookup: [String: MediaItem] = [:]
        for item in all where item.isVideo && lookup[item.id] == nil {
            lookup[item.id] = item
        }
        return playlist.itemIDs.compactMap { lookup[$0] }
    }
    var displayItems: [MediaItem] {
        let base: [MediaItem]
        switch section {
        case .local:
            base = localItems
        case .movies:
            base = MediaFormats.sorted(organizedLibrary.movies, by: snapshot.sortOrder, ascending: snapshot.sortAscending)
        case .tvShows:
            base = organizedLibrary.shows.flatMap(\.allEpisodes)
        case .continueWatching:
            base = continueItems
        case .favorites:
            base = favoriteItems
        case .downloads:
            base = downloadedItems
        case .playlist(let id):
            if let playlist = playlists.first(where: { $0.id == id }) {
                base = items(for: playlist)
            } else {
                base = []
            }
        case .smb, .webdav:
            base = MediaFormats.sorted(
                directoryItems.filter { $0.isDirectory || $0.isVideo },
                by: snapshot.sortOrder,
                ascending: snapshot.sortAscending
            )
        case .mediaServer:
            base = directoryItems.filter { $0.isDirectory || $0.isVideo }
        }
        return MediaFormats.filtered(
            base,
            filter: watchFilter,
            progress: snapshot.progress,
            favorites: Set(snapshot.favoriteItemIDs),
            includeDirectories: true
        )
    }
    func progress(for item: MediaItem) -> PlaybackProgress? { snapshot.progress[item.id] }
    func isFavorite(_ item: MediaItem) -> Bool { snapshot.favoriteItemIDs.contains(item.id) }

    var favoriteDirectories: [String] {
        guard let source = activeRemoteSource else { return [] }
        return (snapshot.nasBrowse[source.id.uuidString]?.favoritePaths ?? []).filter {
            (try? SMBPath.isWithin($0, root: source.rootPath)) == true
        }
    }
    var currentDirectoryIsFavorite: Bool { favoriteDirectories.contains(currentPath) }
    var lastBrowsedItemID: String? {
        guard let source = activeRemoteSource,
              let state = snapshot.nasBrowse[source.id.uuidString], state.lastPath == currentPath else { return nil }
        return state.lastItemID
    }

    func toggleFavoriteDirectory() async {
        guard let source = activeRemoteSource, !isLoading,
              (try? SMBPath.isWithin(currentPath, root: source.rootPath)) == true else { return }
        let key = source.id.uuidString
        let previous = snapshot.nasBrowse[key]
        var state = snapshot.nasBrowse[key] ?? NASBrowseState(lastPath: currentPath)
        if state.favoritePaths.contains(currentPath) { state.favoritePaths.removeAll { $0 == currentPath } }
        else { state.favoritePaths.append(currentPath) }
        snapshot.nasBrowse[key] = state
        do { try await persist() }
        catch {
            if snapshot.nasBrowse[key] == state { snapshot.nasBrowse[key] = previous }
            errorMessage = error.localizedDescription
        }
    }

    func toggleFavorite(_ item: MediaItem) async {
        let before = snapshot
        if let index = snapshot.favoriteItemIDs.firstIndex(of: item.id) {
            snapshot.favoriteItemIDs.remove(at: index)
            pruneSavedItemIfUnreferenced(item.id)
        } else {
            snapshot.favoriteItemIDs.append(item.id)
            snapshot.savedItems[item.id] = item
        }
        do { try await persist() }
        catch { snapshot = before; errorMessage = error.localizedDescription }
    }

    func createPlaylist(name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let before = snapshot.playlists
        snapshot.playlists.append(MediaPlaylist(name: trimmed))
        do { try await persist() }
        catch { snapshot.playlists = before; errorMessage = error.localizedDescription }
    }

    func renamePlaylist(_ id: UUID, name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = snapshot.playlists.firstIndex(where: { $0.id == id }) else { return }
        let before = snapshot.playlists
        snapshot.playlists[idx].name = trimmed
        do { try await persist() }
        catch { snapshot.playlists = before; errorMessage = error.localizedDescription }
    }

    func deletePlaylist(_ id: UUID) async {
        let before = snapshot
        let removedIDs = snapshot.playlists.first(where: { $0.id == id })?.itemIDs ?? []
        snapshot.playlists.removeAll { $0.id == id }
        for itemID in removedIDs {
            pruneSavedItemIfUnreferenced(itemID)
        }
        do {
            try await persist()
            if case .playlist(id) = section {
                await select(.local)
            }
        } catch {
            snapshot = before
            errorMessage = error.localizedDescription
        }
    }

    func addItem(_ item: MediaItem, toPlaylist playlistID: UUID) async {
        guard let idx = snapshot.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        let before = snapshot
        snapshot.playlists[idx] = snapshot.playlists[idx].adding(item.id)
        snapshot.savedItems[item.id] = item
        do { try await persist() }
        catch { snapshot = before; errorMessage = error.localizedDescription }
    }

    func removeItem(_ item: MediaItem, fromPlaylist playlistID: UUID) async {
        guard let idx = snapshot.playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        let before = snapshot
        snapshot.playlists[idx] = snapshot.playlists[idx].removing(item.id)
        pruneSavedItemIfUnreferenced(item.id)
        do { try await persist() }
        catch { snapshot = before; errorMessage = error.localizedDescription }
    }

    private func pruneSavedItemIfUnreferenced(_ itemID: String) {
        let isFav = snapshot.favoriteItemIDs.contains(itemID)
        let inPlaylist = snapshot.playlists.contains { $0.itemIDs.contains(itemID) }
        if !isFav && !inPlaylist {
            snapshot.savedItems.removeValue(forKey: itemID)
        }
    }

    func setSortOrder(_ order: MediaSortOrder, ascending: Bool? = nil) async {
        let beforeOrder = snapshot.sortOrder
        let beforeAsc = snapshot.sortAscending
        if let ascending {
            snapshot.sortOrder = order
            snapshot.sortAscending = ascending
        } else if snapshot.sortOrder == order {
            snapshot.sortAscending.toggle()
        } else {
            snapshot.sortOrder = order
            snapshot.sortAscending = (order == .name)
        }
        do { try await persist() }
        catch {
            snapshot.sortOrder = beforeOrder
            snapshot.sortAscending = beforeAsc
            errorMessage = error.localizedDescription
        }
    }

    func setAutomaticallyPlayNext(_ enabled: Bool) async {
        let previousAuto = snapshot.automaticallyPlayNext
        let previousRepeat = snapshot.repeatMode
        snapshot.automaticallyPlayNext = enabled
        snapshot.repeatMode = enabled ? (snapshot.repeatMode == .off ? .playNext : snapshot.repeatMode) : .off
        do { try await persist() }
        catch {
            snapshot.automaticallyPlayNext = previousAuto
            snapshot.repeatMode = previousRepeat
            errorMessage = error.localizedDescription
        }
    }

    func setRepeatMode(_ mode: MediaRepeatMode) async {
        let previousAuto = snapshot.automaticallyPlayNext
        let previousRepeat = snapshot.repeatMode
        snapshot.repeatMode = mode
        snapshot.automaticallyPlayNext = (mode != .off)
        do { try await persist() }
        catch {
            snapshot.automaticallyPlayNext = previousAuto
            snapshot.repeatMode = previousRepeat
            errorMessage = error.localizedDescription
        }
    }

    func setSkipInterval(_ seconds: Double) async {
        guard seconds.isFinite, seconds >= 5, seconds <= 120 else { return }
        let previous = snapshot.skipInterval
        snapshot.skipInterval = seconds
        do { try await persist() }
        catch { snapshot.skipInterval = previous; errorMessage = error.localizedDescription }
    }

    var vlcPreferredAudioLanguage: String? {
        Self.vlcLanguageList(for: snapshot.preferredAudioLanguage)
    }

    var vlcPreferredSubtitleLanguage: String? {
        Self.vlcLanguageList(for: snapshot.preferredSubtitleLanguage)
    }

    static func vlcLanguageList(for preference: String) -> String? {
        let trimmed = preference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower == "auto" || lower == "default" || lower == "none" || lower == "off" {
            return nil
        }
        if lower.contains(",") {
            return lower
        }
        switch lower {
        case "zh", "zh-hans", "zh-hant", "zh-cn", "zh-tw", "zh-hk", "chs", "cht", "chi", "zho":
            return "zh,zho,chi"
        case "en", "en-us", "en-gb", "eng":
            return "en,eng"
        case "ja", "ja-jp", "jpn":
            return "ja,jpn"
        case "ko", "ko-kr", "kor":
            return "ko,kor"
        case "fr", "fr-fr", "fra", "fre":
            return "fr,fra,fre"
        case "de", "de-de", "deu", "ger":
            return "de,deu,ger"
        case "es", "es-es", "spa":
            return "es,spa"
        case "ru", "ru-ru", "rus":
            return "ru,rus"
        case "yue", "zh-yue":
            return "yue,zh,zho,chi"
        default:
            return lower
        }
    }

    func setPreferredLanguages(audio: String, subtitle: String) async {
        let prevAudio = snapshot.preferredAudioLanguage
        let prevSub = snapshot.preferredSubtitleLanguage
        snapshot.preferredAudioLanguage = audio
        snapshot.preferredSubtitleLanguage = subtitle
        do { try await persist() }
        catch {
            snapshot.preferredAudioLanguage = prevAudio
            snapshot.preferredSubtitleLanguage = prevSub
            errorMessage = error.localizedDescription
        }
    }

    func load() async {
        guard !loaded else { return }
        if let loadingTask { await loadingTask.value; return }
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                snapshot = try await library.load(); loaded = true
                #if DEBUG
                await loadUIFixturesIfRequested()
                #endif
            }
            catch { errorMessage = error.localizedDescription }
        }
        loadingTask = task
        await task.value
        loadingTask = nil
    }

    func select(_ section: AppSection) async {
        self.section = section
        browseGeneration = UUID()
        errorMessage = nil
        directoryItems = []
        mediaServerTrail = []
        if let source = activeRemoteSource {
            let saved = snapshot.nasBrowse[source.id.uuidString]?.lastPath
            currentPath = saved.flatMap { (try? SMBPath.isWithin($0, root: source.rootPath)) == true ? $0 : nil }
                ?? source.rootPath
        } else { currentPath = "" }
        isLoading = false
        if activeRemoteSource != nil { await browse(path: currentPath) }
        else if selectedMediaServer != nil { await browseMediaServer(parentID: nil, folderTitle: nil) }
    }

    func browse(path: String) async {
        guard let source = activeRemoteSource else { return }
        let generation = UUID()
        browseGeneration = generation; isLoading = true; errorMessage = nil
        defer { if browseGeneration == generation { isLoading = false } }
        do {
            let canonical = try SMBPath.normalized(path)
            guard try SMBPath.isWithin(canonical, root: source.rootPath) else { throw FilmError.invalidPath }
            let entries: [MediaItem]
            if let connection = selectedConnection {
                let creds = try credentials(for: connection)
                entries = try await smb.listDirectory(connection, credentials: creds, path: canonical)
            } else if let dav = selectedWebDAVConnection {
                let creds = try credentials(for: dav.asSMBConnection)
                entries = try await webdav.listWebDAVDirectory(dav, password: creds.password, path: canonical)
            } else {
                return
            }
            try Task.checkCancellation()
            guard browseGeneration == generation, activeRemoteSource?.id == source.id else { return }
            currentPath = canonical; directoryItems = entries
            let key = source.id.uuidString
            var state = snapshot.nasBrowse[key] ?? NASBrowseState(lastPath: canonical)
            if state.lastPath != canonical { state.lastItemID = nil }
            state.lastPath = canonical
            snapshot.nasBrowse[key] = state
            try await persist()
        } catch is CancellationError { }
        catch { if browseGeneration == generation { errorMessage = error.localizedDescription } }
    }

    func discoverSMBShares(_ draft: SMBConnectionDraft) async throws -> [String] {
        guard let port = draft.portNumber else { throw FilmError.invalidConnection }
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw FilmError.invalidConnection }
        let probe = SMBConnection(
            name: host,
            host: host,
            port: Int(port),
            share: draft.share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "IPC$" : draft.share,
            rootPath: "",
            username: draft.username,
            domain: draft.domain,
            requireEncryption: draft.requireEncryption
        )
        let creds = SMBCredentials(username: draft.username, password: draft.password, domain: draft.domain)
        return try await smb.listShares(probe, credentials: creds).map(\.name)
    }

    func addSMB(_ draft: SMBConnectionDraft) async throws {
        guard let port = draft.portNumber else { throw FilmError.invalidConnection }
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let connection = try SMBConnection(name: name.isEmpty ? host : name,
            host: host, port: Int(port), share: draft.share,
            rootPath: try SMBPath.normalized(draft.directory), username: draft.username, domain: draft.domain,
            requireEncryption: draft.requireEncryption).validated()
        let credentials = SMBCredentials(username: draft.username, password: draft.password, domain: draft.domain)
        try await smb.testConnection(connection, credentials: credentials)
        try Task.checkCancellation()
        try KeychainStore.save(credentials, sourceID: connection.id)
        let before = snapshot
        snapshot.connections.append(connection)
        do { try await persist() }
        catch {
            snapshot = before
            try? KeychainStore.remove(sourceID: connection.id)
            throw error
        }
        await select(.smb(connection.id))
    }

    func updateSMB(_ id: UUID, draft: SMBConnectionDraft) async throws {
        guard let idx = snapshot.connections.firstIndex(where: { $0.id == id }),
              let port = draft.portNumber else { throw FilmError.invalidConnection }
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = try SMBConnection(
            id: id,
            name: name.isEmpty ? host : name,
            host: host,
            port: Int(port),
            share: draft.share,
            rootPath: try SMBPath.normalized(draft.directory),
            username: draft.username,
            domain: draft.domain,
            requireEncryption: draft.requireEncryption
        ).validated()
        let existingPassword = (try? credentials(for: snapshot.connections[idx]).password) ?? ""
        let effectivePassword = draft.password.isEmpty ? existingPassword : draft.password
        let creds = SMBCredentials(username: draft.username, password: effectivePassword, domain: draft.domain)
        try await smb.testConnection(updated, credentials: creds)
        try Task.checkCancellation()
        try KeychainStore.save(creds, sourceID: updated.id)
        let before = snapshot
        snapshot.connections[idx] = updated
        do { try await persist() }
        catch {
            snapshot = before
            throw error
        }
        if let provider = smb as? SMBProvider { await provider.forgetConnection(id) }
        if selectedConnection?.id == id {
            await select(.smb(id))
        }
    }

    func addWebDAV(_ draft: WebDAVConnectionDraft) async throws {
        guard let port = draft.portNumber else { throw FilmError.invalidConnection }
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let connection = try WebDAVConnection(
            name: name.isEmpty ? host : name,
            host: host,
            port: Int(port),
            rootPath: try SMBPath.normalized(draft.directory),
            username: draft.username,
            useHTTPS: draft.useHTTPS
        ).validated()
        try await webdav.testWebDAVConnection(connection, password: draft.password)
        try Task.checkCancellation()
        let credentials = SMBCredentials(username: draft.username, password: draft.password)
        try KeychainStore.save(credentials, sourceID: connection.id)
        let before = snapshot
        snapshot.webdavConnections.append(connection)
        do { try await persist() }
        catch {
            snapshot = before
            try? KeychainStore.remove(sourceID: connection.id)
            throw error
        }
        await select(.webdav(connection.id))
    }

    func updateWebDAV(_ id: UUID, draft: WebDAVConnectionDraft) async throws {
        guard let idx = snapshot.webdavConnections.firstIndex(where: { $0.id == id }),
              let port = draft.portNumber else { throw FilmError.invalidConnection }
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = try WebDAVConnection(
            id: id,
            name: name.isEmpty ? host : name,
            host: host,
            port: Int(port),
            rootPath: try SMBPath.normalized(draft.directory),
            username: draft.username,
            useHTTPS: draft.useHTTPS
        ).validated()
        let existingPassword = (try? credentials(for: snapshot.webdavConnections[idx].asSMBConnection).password) ?? ""
        let effectivePassword = draft.password.isEmpty ? existingPassword : draft.password
        try await webdav.testWebDAVConnection(updated, password: effectivePassword)
        try Task.checkCancellation()
        try KeychainStore.save(SMBCredentials(username: draft.username, password: effectivePassword), sourceID: updated.id)
        let before = snapshot
        snapshot.webdavConnections[idx] = updated
        do { try await persist() }
        catch {
            snapshot = before
            throw error
        }
        if selectedWebDAVConnection?.id == id {
            await select(.webdav(id))
        }
    }

    func addDirectStream(title: String, urlString: String) async throws {
        await load()
        let item = try MediaItem.directStream(title: title, urlString: urlString)
        let before = snapshot
        if let idx = snapshot.localItems.firstIndex(where: { $0.id == item.id || $0.path == item.path }) {
            snapshot.localItems[idx] = item
        } else {
            snapshot.localItems.append(item)
        }
        do { try await persist() }
        catch {
            snapshot = before
            throw error
        }
        await select(.local)
    }

    func importFiles(_ urls: [URL]) async {
        guard !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        errorMessage = nil
        await load()
        guard loaded else { return }
        for url in urls {
            do {
                let hasAccess = url.startAccessingSecurityScopedResource()
                defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
                let suffix = url.pathExtension.lowercased()
                guard MediaFormats.video.contains(suffix) || MediaFormats.subtitle.contains(suffix) else { continue }
                let originalID = "import:\(url.standardizedFileURL.absoluteString)"
                guard !snapshot.localItems.contains(where: { $0.id == originalID || $0.path == url.path }) else { continue }
                var item: MediaItem
                #if os(macOS)
                let bookmark = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
                item = MediaItem(name: url.lastPathComponent, path: url.path, bookmark: bookmark)
                #else
                let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!.appendingPathComponent("Imports")
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let destination = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(suffix)
                try await Task.detached(priority: .userInitiated) { try FileManager.default.copyItem(at: url, to: destination) }.value
                item = MediaItem(name: url.lastPathComponent, path: destination.path)
                #endif
                item.id = originalID
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                item.size = values?.fileSize.map(Int64.init); item.modifiedAt = values?.contentModificationDate
                snapshot.localItems.append(item)
            } catch { errorMessage = "无法导入「\(url.lastPathComponent)」，请检查文件权限和可用空间。" }
        }
        do { try await persist() } catch { errorMessage = error.localizedDescription }
        let importError = errorMessage
        await select(.local)
        errorMessage = importError
    }

    func play(_ item: MediaItem) async {
        if item.isDirectory {
            if selectedMediaServer != nil {
                await browseMediaServer(parentID: item.path, folderTitle: item.name)
            } else {
                await browse(path: item.path)
            }
            return
        }
        queue = displayItems.filter(\.isVideo)
        if !queue.contains(where: { $0.id == item.id }) {
            queue = [item]
        }
        playingItem = item
        if let source = activeRemoteSource, item.sourceID == source.id {
            let key = source.id.uuidString
            var state = snapshot.nasBrowse[key] ?? NASBrowseState(lastPath: currentPath)
            state.lastItemID = item.id
            snapshot.nasBrowse[key] = state
            do { try await persist() } catch { errorMessage = error.localizedDescription }
        }
    }

    func preparePlayback(_ item: MediaItem) async throws -> PreparedPlayback {
        let generation = beginPlaybackSession(for: item)
        await releasePlaybackResources()
        try Task.checkCancellation()
        guard playbackGeneration == generation else { throw CancellationError() }
        // Prefer verified local offline copy when available so playback works without NAS/network.
        if let offline = offlineURL(for: item), FileManager.default.fileExists(atPath: offline.path) {
            return PreparedPlayback(url: offline, sessionID: generation)
        }
        if let sourceID = item.sourceID {
            let next: SMBStreamingServer
            if let serverConn = mediaServerConnections.first(where: { $0.id == sourceID }) {
                let token = try mediaServerAccessToken(for: serverConn)
                let size: Int64
                if let knownSize = item.size, knownSize > 0 {
                    size = knownSize
                } else {
                    size = try await mediaServer.fileSize(serverConn, accessToken: token, itemID: item.path)
                }
                try Task.checkCancellation()
                guard playbackGeneration == generation else { throw CancellationError() }
                let reader = MediaServerByteRangeReader(
                    provider: mediaServer,
                    connection: serverConn,
                    accessToken: token,
                    itemID: item.path
                )
                next = SMBStreamingServer(
                    reader: reader,
                    path: item.name,
                    size: size,
                    onReadFailure: { [weak self] failure in
                        Task { @MainActor [weak self] in
                            guard let self, self.isCurrentPlayback(item, sessionID: generation) else { return }
                            self.rejectAutomaticWatched(item, sessionID: generation)
                            self.playbackErrorMessage = failure.localizedDescription
                            await self.flushProgress()
                            guard self.isCurrentPlayback(item, sessionID: generation) else { return }
                            await self.stream?.stop()
                        }
                    }
                )
            } else {
                let resolvedConnection: SMBConnection
                let activeProvider: any SMBFileProviding
                if let smbConn = connections.first(where: { $0.id == sourceID }) {
                    resolvedConnection = smbConn
                    activeProvider = smb
                } else if let davConn = webdavConnections.first(where: { $0.id == sourceID }) {
                    resolvedConnection = davConn.asSMBConnection
                    activeProvider = webdav
                } else {
                    throw FilmError.missingSource
                }
                let credentials = try credentials(for: resolvedConnection)
                let size = try await activeProvider.fileSize(resolvedConnection, credentials: credentials, path: item.path)
                try Task.checkCancellation()
                guard playbackGeneration == generation else { throw CancellationError() }
                next = SMBStreamingServer(provider: activeProvider, connection: resolvedConnection, credentials: credentials, path: item.path, size: size,
                    onReadFailure: { [weak self] failure in
                        Task { @MainActor [weak self] in
                            guard let self, self.isCurrentPlayback(item, sessionID: generation) else { return }
                            self.rejectAutomaticWatched(item, sessionID: generation)
                            self.playbackErrorMessage = failure.localizedDescription
                            await self.flushProgress()
                            guard self.isCurrentPlayback(item, sessionID: generation) else { return }
                            await self.stream?.stop()
                        }
                    })
            }
            do {
                let url = try await next.start()
                try Task.checkCancellation()
                guard playbackGeneration == generation else { throw CancellationError() }
                stream = next
                return PreparedPlayback(url: url, sessionID: generation)
            } catch { await next.stop(); throw error }
        }
        if let streamURL = item.streamURL {
            return PreparedPlayback(url: streamURL, sessionID: generation)
        }
        var url = URL(fileURLWithPath: item.path)
        #if os(macOS)
        if let bookmark = item.bookmark {
            var stale = false
            url = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
            if url.startAccessingSecurityScopedResource() { activeAccess = url }
        }
        #endif
        guard FileManager.default.fileExists(atPath: url.path) else { throw FilmError.missingFile }
        return PreparedPlayback(url: url, sessionID: generation)
    }

    func subtitleCandidates(for item: MediaItem) async throws -> [MediaItem] {
        let allSubtitles: [MediaItem]
        if let sourceID = item.sourceID {
            let parentPath = (item.path as NSString).deletingLastPathComponent
            let normalizedParent = (try? SMBPath.normalized(parentPath)) ?? parentPath
            let baseEntries: [MediaItem]
            if activeRemoteSource?.id == sourceID, currentPath == normalizedParent, !directoryItems.isEmpty {
                baseEntries = directoryItems
            } else if let connection = connections.first(where: { $0.id == sourceID }) {
                baseEntries = try await smb.listDirectory(connection, credentials: credentials(for: connection), path: normalizedParent)
            } else if let dav = webdavConnections.first(where: { $0.id == sourceID }) {
                let creds = try credentials(for: dav.asSMBConnection)
                baseEntries = try await webdav.listWebDAVDirectory(dav, password: creds.password, path: normalizedParent)
            } else {
                throw FilmError.missingSource
            }

            var collected = baseEntries.filter(\.isSubtitle)
            let subtitleFolderNames: Set<String> = ["subs", "subtitles", "字幕"]
            let childFolders = baseEntries.filter { $0.isDirectory && subtitleFolderNames.contains($0.name.lowercased()) }
            for folder in childFolders {
                if let connection = connections.first(where: { $0.id == sourceID }),
                   let creds = try? credentials(for: connection),
                   let childEntries = try? await smb.listDirectory(connection, credentials: creds, path: folder.path) {
                    collected.append(contentsOf: childEntries.filter(\.isSubtitle))
                } else if let dav = webdavConnections.first(where: { $0.id == sourceID }),
                          let creds = try? credentials(for: dav.asSMBConnection),
                          let childEntries = try? await webdav.listWebDAVDirectory(dav, password: creds.password, path: folder.path) {
                    collected.append(contentsOf: childEntries.filter(\.isSubtitle))
                }
            }
            allSubtitles = collected
        } else {
            allSubtitles = snapshot.localItems.filter(\.isSubtitle)
        }
        let matched = MediaFormats.matchingSubtitles(for: item, in: allSubtitles, preferredLanguage: snapshot.preferredSubtitleLanguage)
        let matchedIDs = Set(matched.map(\.id))
        let remaining = allSubtitles.filter { !matchedIDs.contains($0.id) }
        return matched + remaining
    }

    func autoMatchedSubtitle(for item: MediaItem) async -> MediaItem? {
        guard let candidates = try? await subtitleCandidates(for: item) else { return nil }
        return MediaFormats.matchingSubtitles(
            for: item,
            in: candidates,
            preferredLanguage: snapshot.preferredSubtitleLanguage
        ).first
    }

    private var subtitleCacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("AetherFilm/Subtitles")
    }

    func normalizedLocalSubtitleURL(for sourceURL: URL) throws -> URL {
        let hasAccess = sourceURL.startAccessingSecurityScopedResource()
        defer { if hasAccess { sourceURL.stopAccessingSecurityScopedResource() } }
        let normalizedURL = try SubtitleNormalizer.writeUTF8Copy(fromFile: sourceURL, in: subtitleCacheDirectory)
        subtitleCacheURLs.append(normalizedURL)
        return normalizedURL
    }

    func subtitleURL(_ subtitle: MediaItem) async throws -> URL {
        let generation = playbackGeneration
        if let sourceID = subtitle.sourceID {
            let resolvedConnection: SMBConnection
            let activeProvider: any SMBFileProviding
            if let connection = connections.first(where: { $0.id == sourceID }) {
                resolvedConnection = connection
                activeProvider = smb
            } else if let dav = webdavConnections.first(where: { $0.id == sourceID }) {
                resolvedConnection = dav.asSMBConnection
                activeProvider = webdav
            } else {
                throw FilmError.missingSource
            }
            let credentials = try credentials(for: resolvedConnection)
            let size = try await activeProvider.fileSize(resolvedConnection, credentials: credentials, path: subtitle.path)
            guard size > 0, size <= 8 * 1024 * 1024 else { throw FilmError.invalidRange }
            let data = try await activeProvider.readFile(resolvedConnection, credentials: credentials, path: subtitle.path, range: 0..<size)
            try Task.checkCancellation()
            guard playbackGeneration == generation else { throw CancellationError() }
            guard data.count == size else { throw FilmError.invalidRange }
            let url = try SubtitleNormalizer.writeUTF8Copy(
                from: data,
                pathExtension: subtitle.fileExtension,
                in: subtitleCacheDirectory
            )
            subtitleCacheURLs.append(url)
            return url
        }
        var localURL = URL(fileURLWithPath: subtitle.path)
        #if os(macOS)
        if let bookmark = subtitle.bookmark {
            var stale = false
            localURL = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        #endif
        return try normalizedLocalSubtitleURL(for: localURL)
    }

    func beginPlaybackSession(for item: MediaItem) -> UUID {
        playbackGeneration = UUID()
        playbackItemID = item.id
        playbackErrorMessage = nil
        automaticWatchedInCurrentPlayback = false
        playbackProgressFailed = false
        return playbackGeneration
    }

    func beginPlaybackProgress(_ item: MediaItem, sessionID: UUID) {
        guard isCurrentPlayback(item, sessionID: sessionID) else { return }
        // A replay is a new native input. Existing watched state is its history.
        automaticWatchedInCurrentPlayback = false
        playbackProgressFailed = playbackErrorMessage != nil
    }

    func recordProgress(_ item: MediaItem, position: Double, duration: Double,
                        allowsAutomaticWatched: Bool = true, sessionID: UUID? = nil) {
        if let sessionID, !isCurrentPlayback(item, sessionID: sessionID) { return }
        guard position.isFinite, duration.isFinite, duration > 0 else { return }
        if let sourceID = item.sourceID,
           !connections.contains(where: { $0.id == sourceID }),
           !webdavConnections.contains(where: { $0.id == sourceID }),
           !mediaServerConnections.contains(where: { $0.id == sourceID }) { return }
        let wasWatched = snapshot.progress[item.id]?.isWatched ?? false
        let next = PlaybackProgress(itemID: item.id, position: position, duration: duration,
            isWatched: wasWatched,
            allowsAutomaticWatched: allowsAutomaticWatched && (sessionID == nil || !playbackProgressFailed))
        if sessionID != nil, !wasWatched, next.isWatched {
            automaticWatchedInCurrentPlayback = true
        }
        snapshot.progress[item.id] = next
        snapshot.recentItems.removeAll { $0.id == item.id }
        snapshot.recentItems.insert(item, at: 0)
        if snapshot.recentItems.count > 500 { snapshot.recentItems.removeLast(snapshot.recentItems.count - 500) }
        if Date().timeIntervalSince(lastSavedAt) >= 5 {
            lastSavedAt = Date()
            persistProgressInBackground()
        }
    }

    func rejectAutomaticWatched(_ item: MediaItem, sessionID: UUID) {
        guard isCurrentPlayback(item, sessionID: sessionID) else { return }
        playbackProgressFailed = true
        guard automaticWatchedInCurrentPlayback else { return }
        automaticWatchedInCurrentPlayback = false
        guard var progress = snapshot.progress[item.id] else { return }
        // Keep the real resume point. Do not rerun the automatic 95% initializer.
        progress.isWatched = false
        snapshot.progress[item.id] = progress
        persistProgressInBackground()
    }

    func flushProgress() async {
        do { try await persist() } catch { errorMessage = error.localizedDescription }
    }

    var playbackQueue: [MediaItem] { queue }

    func playFromQueue(_ item: MediaItem) async {
        guard !item.isDirectory else { return }
        if !queue.contains(where: { $0.id == item.id }) {
            queue.append(item)
        }
        if playingItem?.id == item.id { return }
        if playingItem != nil {
            let sessionID = playbackGeneration
            await flushProgress()
            guard playbackGeneration == sessionID else { return }
        }
        playingItem = item
        if let source = activeRemoteSource, item.sourceID == source.id {
            let key = source.id.uuidString
            var state = snapshot.nasBrowse[key] ?? NASBrowseState(lastPath: currentPath)
            state.lastItemID = item.id
            snapshot.nasBrowse[key] = state
            do { try await persist() } catch { errorMessage = error.localizedDescription }
        }
    }

    func nextUpItem(after item: MediaItem) -> MediaItem? {
        guard snapshot.automaticallyPlayNext, snapshot.repeatMode != .repeatOne else { return nil }
        return nextItem(after: item)
    }

    func previousItem(before item: MediaItem) -> MediaItem? {
        guard let index = queue.firstIndex(where: { $0.id == item.id }) else { return nil }
        if index > 0 { return queue[index - 1] }
        if snapshot.repeatMode == .repeatAll, queue.count > 1 { return queue.last }
        return nil
    }

    func nextItem(after item: MediaItem) -> MediaItem? {
        guard let index = queue.firstIndex(where: { $0.id == item.id }) else { return nil }
        if index + 1 < queue.count { return queue[index + 1] }
        if snapshot.repeatMode == .repeatAll, queue.count > 1 { return queue.first }
        return nil
    }

    func playbackSession(for item: MediaItem) -> UUID? {
        playbackItemID == item.id ? playbackGeneration : nil
    }

    func canCompletePlayback(after item: MediaItem, sessionID: UUID) async -> Bool {
        guard isCurrentPlayback(item, sessionID: sessionID) else { return false }
        let currentStream = stream
        let failure = await currentStream?.readFailure()
        guard isCurrentPlayback(item, sessionID: sessionID) else { return false }
        if let failure {
            rejectAutomaticWatched(item, sessionID: sessionID)
            playbackErrorMessage = failure.localizedDescription
            await flushProgress()
            return false
        }
        return playbackErrorMessage == nil
    }

    func completePlayback(after item: MediaItem, sessionID: UUID) async {
        guard await canCompletePlayback(after: item, sessionID: sessionID),
              isCurrentPlayback(item, sessionID: sessionID) else { return }
        let old = progress(for: item)
        snapshot.progress[item.id] = PlaybackProgress(itemID: item.id, position: old?.position ?? 0,
            duration: old?.duration ?? 0, isWatched: true)
        if old?.isWatched != true { automaticWatchedInCurrentPlayback = true }
        if !snapshot.recentItems.contains(where: { $0.id == item.id }) { snapshot.recentItems.append(item) }
        // Backend completion remains automatic, not an explicit user override.
        await flushProgress()
        guard await canCompletePlayback(after: item, sessionID: sessionID),
              isCurrentPlayback(item, sessionID: sessionID) else { return }
        if snapshot.repeatMode == .repeatOne {
            replayTrigger = UUID()
        } else if snapshot.automaticallyPlayNext, let next = nextItem(after: item) {
            playingItem = next
        }
    }

    private func isCurrentPlayback(_ item: MediaItem, sessionID: UUID) -> Bool {
        playbackGeneration == sessionID && playbackItemID == item.id && playingItem?.id == item.id
    }

    func playPrevious(before item: MediaItem) async {
        let sessionID = playbackGeneration
        guard playingItem?.id == item.id else { return }
        await flushProgress()
        guard playbackGeneration == sessionID, playingItem?.id == item.id else { return }
        if let prev = previousItem(before: item) { playingItem = prev }
    }

    func playNext(after item: MediaItem) async {
        let sessionID = playbackGeneration
        guard playingItem?.id == item.id else { return }
        await flushProgress()
        guard playbackGeneration == sessionID, playingItem?.id == item.id else { return }
        if let next = nextItem(after: item) { playingItem = next }
    }

    func markWatched(_ item: MediaItem) async {
        if playbackItemID == item.id { automaticWatchedInCurrentPlayback = false }
        let old = progress(for: item)
        snapshot.progress[item.id] = PlaybackProgress(itemID: item.id, position: old?.position ?? 0,
            duration: old?.duration ?? 0, isWatched: true)
        if !snapshot.recentItems.contains(where: { $0.id == item.id }) { snapshot.recentItems.append(item) }
        await flushProgress()
    }

    func clearProgress(_ item: MediaItem) async {
        if playbackItemID == item.id { automaticWatchedInCurrentPlayback = false }
        snapshot.progress.removeValue(forKey: item.id)
        snapshot.recentItems.removeAll { $0.id == item.id }
        await flushProgress()
    }

    func markAllWatched(_ items: [MediaItem]? = nil) async {
        let targets = (items ?? displayItems).filter(\.isVideo)
        guard !targets.isEmpty else { return }
        for item in targets {
            if playbackItemID == item.id { automaticWatchedInCurrentPlayback = false }
            let old = progress(for: item)
            snapshot.progress[item.id] = PlaybackProgress(
                itemID: item.id,
                position: old?.position ?? 0,
                duration: old?.duration ?? 0,
                isWatched: true
            )
            if !snapshot.recentItems.contains(where: { $0.id == item.id }) {
                snapshot.recentItems.append(item)
            }
        }
        await flushProgress()
    }

    func clearAllProgress(_ items: [MediaItem]? = nil) async {
        let targets = (items ?? displayItems).filter(\.isVideo)
        guard !targets.isEmpty else { return }
        for item in targets {
            if playbackItemID == item.id { automaticWatchedInCurrentPlayback = false }
            snapshot.progress.removeValue(forKey: item.id)
            snapshot.recentItems.removeAll { $0.id == item.id }
        }
        await flushProgress()
    }

    func removeLocalItem(_ item: MediaItem) async {
        snapshot.localItems.removeAll { $0.id == item.id }
        snapshot.favoriteItemIDs.removeAll { $0 == item.id }
        snapshot.savedItems.removeValue(forKey: item.id)
        for idx in snapshot.playlists.indices {
            snapshot.playlists[idx] = snapshot.playlists[idx].removing(item.id)
        }
        await clearProgress(item)
    }

    func removeConnection(_ connection: SMBConnection) async {
        do {
            let before = snapshot
            if playingItem?.sourceID == connection.id { playingItem = nil; await stopStreaming() }
            snapshot.connections.removeAll { $0.id == connection.id }
            snapshot.nasBrowse.removeValue(forKey: connection.id.uuidString)
            let sourceItemIDs = Set(
                snapshot.recentItems.filter { $0.sourceID == connection.id }.map(\.id)
                    + snapshot.savedItems.values.filter { $0.sourceID == connection.id }.map(\.id)
            )
            snapshot.recentItems.removeAll { $0.sourceID == connection.id }
            let sourcePrefix = connection.id.uuidString + ":"
            snapshot.progress = snapshot.progress.filter { !sourceItemIDs.contains($0.key) && !$0.key.hasPrefix(sourcePrefix) }
            snapshot.favoriteItemIDs.removeAll { sourceItemIDs.contains($0) || $0.hasPrefix(sourcePrefix) }
            snapshot.savedItems = snapshot.savedItems.filter { key, value in
                value.sourceID != connection.id && !sourceItemIDs.contains(key) && !key.hasPrefix(sourcePrefix)
            }
            for idx in snapshot.playlists.indices {
                snapshot.playlists[idx].itemIDs.removeAll { sourceItemIDs.contains($0) || $0.hasPrefix(sourcePrefix) }
            }
            do { try await persist() } catch { snapshot = before; throw error }
            try KeychainStore.remove(sourceID: connection.id)
            if let provider = smb as? SMBProvider { await provider.forgetConnection(connection.id) }
            if selectedConnection == nil && selectedWebDAVConnection == nil { await select(.local) }
        } catch { errorMessage = error.localizedDescription }
    }

    func removeWebDAVConnection(_ connection: WebDAVConnection) async {
        do {
            let before = snapshot
            if playingItem?.sourceID == connection.id { playingItem = nil; await stopStreaming() }
            snapshot.webdavConnections.removeAll { $0.id == connection.id }
            snapshot.nasBrowse.removeValue(forKey: connection.id.uuidString)
            let sourceItemIDs = Set(
                snapshot.recentItems.filter { $0.sourceID == connection.id }.map(\.id)
                    + snapshot.savedItems.values.filter { $0.sourceID == connection.id }.map(\.id)
            )
            snapshot.recentItems.removeAll { $0.sourceID == connection.id }
            let sourcePrefix = connection.id.uuidString + ":"
            snapshot.progress = snapshot.progress.filter { !sourceItemIDs.contains($0.key) && !$0.key.hasPrefix(sourcePrefix) }
            snapshot.favoriteItemIDs.removeAll { sourceItemIDs.contains($0) || $0.hasPrefix(sourcePrefix) }
            snapshot.savedItems = snapshot.savedItems.filter { key, value in
                value.sourceID != connection.id && !sourceItemIDs.contains(key) && !key.hasPrefix(sourcePrefix)
            }
            for idx in snapshot.playlists.indices {
                snapshot.playlists[idx].itemIDs.removeAll { sourceItemIDs.contains($0) || $0.hasPrefix(sourcePrefix) }
            }
            do { try await persist() } catch { snapshot = before; throw error }
            try KeychainStore.remove(sourceID: connection.id)
            if selectedConnection == nil && selectedWebDAVConnection == nil { await select(.local) }
        } catch { errorMessage = error.localizedDescription }
    }

    func stopStreaming(for itemID: String? = nil, sessionID: UUID? = nil) async {
        guard itemID == nil || playbackItemID == itemID else { return }
        guard sessionID == nil || playbackGeneration == sessionID else { return }
        playbackGeneration = UUID()
        playbackItemID = nil
        playbackErrorMessage = nil
        automaticWatchedInCurrentPlayback = false
        playbackProgressFailed = false
        await releasePlaybackResources()
    }

    private func releasePlaybackResources() async {
        let oldStream = stream
        let oldAccess = activeAccess
        let oldSubtitles = subtitleCacheURLs
        stream = nil; activeAccess = nil
        subtitleCacheURLs = []
        oldAccess?.stopAccessingSecurityScopedResource()
        for url in oldSubtitles { try? FileManager.default.removeItem(at: url) }
        await oldStream?.stop()
    }

    private func persistProgressInBackground() {
        // Submit the real snapshot now. A later explicit flush must join this
        // write even if its background completion observer has not run yet.
        let save = enqueuePersistence()
        Task { [weak self] in
            do { try await save.value }
            catch { self?.errorMessage = error.localizedDescription }
        }
    }

    func persist() async throws {
        try await enqueuePersistence().value
    }

    private func enqueuePersistence() -> Task<Void, Error> {
        let previous = persistenceTask
        let value = snapshot
        let next = Task { [library] in
            if let previous { _ = await previous.result }
            try await library.save(value)
        }
        persistenceTask = next
        // Preserve MainActor submission order across the library actor hop.
        // A periodic older save cannot overwrite a subsequently queued rollback.
        return next
    }

    func credentials(for connection: SMBConnection) throws -> SMBCredentials {
        if let credentialsReader { return try credentialsReader(connection) }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing"), connection.host == "fixture.invalid" {
            return SMBCredentials(username: "fixture", password: "")
        }
        #endif
        return try KeychainStore.read(sourceID: connection.id)
    }

    #if DEBUG
    private func loadUIFixturesIfRequested() async {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--ui-testing") else { return }
        if args.contains("--ui-fixtures"), let marker = fixtureMarker,
           !FileManager.default.fileExists(atPath: marker.path),
           let folder = Bundle.main.url(forResource: "UIFixtures", withExtension: nil),
           let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            snapshot.localItems = MediaFormats.sorted(urls.filter { MediaFormats.video.contains($0.pathExtension) }.map {
                MediaItem(name: $0.lastPathComponent, path: $0.path)
            })
            try? await persist()
            try? Data().write(to: marker, options: .atomic)
        }
        if args.contains("--ui-source-error") || args.contains("--ui-source-fixtures") {
            let source = SMBConnection(id: UUID(uuidString: "33CCCCCC-4444-5555-8888-AAAABBBBCCCC")!,
                name: "测试 NAS", host: "fixture.invalid", share: "Videos")
            if !snapshot.connections.contains(where: { $0.id == source.id }) { snapshot.connections.append(source) }
            // Fixture credentials contain no user secret; Keychain is bypassed by browse below.
            await select(.smb(source.id))
        }
    }
    #endif
}
