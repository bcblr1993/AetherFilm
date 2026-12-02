import Foundation
import Testing
import FilmDomain
@testable import FilmLibrary

@Suite struct FilmLibraryTests {
    private func location() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("AetherFilmTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("library.json")
    }

    @Test func roundTripRetainsSourcesBookmarksAndProgressWithoutSecrets() async throws {
        let url = try location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = LibraryStore(url: url)
        var state = try await store.load()
        let local = MediaItem(name: "电影.mkv", path: "/a/电影.mkv", bookmark: Data([1, 2, 3]))
        let source = SMBConnection(name: "NAS", host: "nas.local", share: "Movies", username: "viewer")
        state.localItems = [local]; state.connections = [source]
        state.progress[local.id] = PlaybackProgress(itemID: local.id, position: 42, duration: 100)
        try await store.save(state)
        let restored = try await LibraryStore(url: url).load()
        #expect(restored.localItems == [local])
        #expect(restored.connections == [source])
        #expect(restored.progress[local.id]?.resumePosition == 42)
        #expect(!String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("password"))
    }

    @Test func corruptedLibraryIsPreservedAndRefusesAnOverwrite() async throws {
        let url = try location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let bytes = Data("{ corrupt user library".utf8)
        try bytes.write(to: url)
        let store = LibraryStore(url: url)
        await #expect(throws: FilmError.self) { try await store.load() }
        await #expect(throws: FilmError.self) { try await store.save(LibrarySnapshot()) }
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func originalSchemaLoadsWithSafeBrowsingAndPlaybackDefaults() async throws {
        let url = try location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try Data(#"{"schema":1,"localItems":[],"recentItems":[],"connections":[],"progress":{}}"#.utf8).write(to: url)
        let restored = try await LibraryStore(url: url).load()
        #expect(restored.nasBrowse.isEmpty)
        #expect(restored.savedItems.isEmpty)
        #expect(restored.automaticallyPlayNext)
    }

    @Test func savedItemsRoundTripPreservesRemoteMetadataIndependently() async throws {
        let url = try location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = LibraryStore(url: url)
        var state = try await store.load()
        let nasID = UUID()
        let nasMovie = MediaItem(name: "1917.2019.1080p.mkv", path: "Movies/1917.2019.1080p.mkv", sourceID: nasID, size: 4_000_000_000)
        state.favoriteItemIDs = [nasMovie.id]
        state.savedItems[nasMovie.id] = nasMovie
        try await store.save(state)

        let restored = try await LibraryStore(url: url).load()
        #expect(restored.schema == 1)
        #expect(restored.savedItems[nasMovie.id] == nasMovie)
        #expect(restored.recentItems.isEmpty)
    }

    @Test func browsingAndAutoplayPreferencesSurviveReopening() async throws {
        let url = try location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = LibraryStore(url: url)
        var state = try await store.load()
        state.nasBrowse["source"] = NASBrowseState(lastPath: "中文/Season 2", lastItemID: "source:episode2",
                                                  favoritePaths: ["", "中文/Season 2"])
        state.automaticallyPlayNext = false
        try await store.save(state)
        let restored = try await LibraryStore(url: url).load()
        #expect(restored.nasBrowse == state.nasBrowse)
        #expect(!restored.automaticallyPlayNext)
    }

    @Test func futureSchemaIsPreserved() async throws {
        let url = try location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var future = LibrarySnapshot(); future.schema = 99
        let bytes = try JSONEncoder().encode(future)
        try bytes.write(to: url)
        let store = LibraryStore(url: url)
        await #expect(throws: FilmError.self) { try await store.load() }
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func removingLibraryEntryDoesNotDeleteTheVideo() async throws {
        let url = try location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let video = url.deletingLastPathComponent().appendingPathComponent("my-video.mp4")
        try Data("user video".utf8).write(to: video)
        let store = LibraryStore(url: url)
        var state = try await store.load()
        state.localItems = [MediaItem(name: video.lastPathComponent, path: video.path)]
        try await store.save(state)
        state.localItems.removeAll()
        try await store.save(state)
        #expect(try Data(contentsOf: video) == Data("user video".utf8))
    }

    @Test func webdavFavoritesPlaylistsAndPlaybackPreferencesRoundTripAndDecodeLegacyDefaults() async throws {
        let url = try location()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = LibraryStore(url: url)
        var state = try await store.load()
        #expect(state.webdavConnections.isEmpty)
        #expect(state.favoriteItemIDs.isEmpty)
        #expect(state.playlists.isEmpty)
        #expect(state.sortOrder == .name && state.sortAscending)
        #expect(state.repeatMode == .playNext)
        #expect(state.skipInterval == 10)
        #expect(state.preferredSubtitleLanguage == "zh-Hans")

        let webdav = WebDAVConnection(name: "Alist", host: "nas.local", port: 5244, rootPath: "dav", username: "viewer", useHTTPS: false)
        let playlist = MediaPlaylist(name: "周末片单", itemIDs: ["local:/a.mkv"])
        state.webdavConnections = [webdav]
        state.favoriteItemIDs = ["local:/a.mkv"]
        state.playlists = [playlist]
        state.sortOrder = .modifiedDate
        state.sortAscending = false
        state.repeatMode = .repeatAll
        state.skipInterval = 15
        state.preferredSubtitleLanguage = "en"
        state.preferredAudioLanguage = "ja"
        try await store.save(state)

        let restored = try await LibraryStore(url: url).load()
        #expect(restored.webdavConnections == [webdav])
        #expect(restored.favoriteItemIDs == ["local:/a.mkv"])
        #expect(restored.playlists == [playlist])
        #expect(restored.sortOrder == .modifiedDate && !restored.sortAscending)
        #expect(restored.repeatMode == .repeatAll)
        #expect(restored.skipInterval == 15)
        #expect(restored.preferredSubtitleLanguage == "en")
        #expect(restored.preferredAudioLanguage == "ja")
    }
}
