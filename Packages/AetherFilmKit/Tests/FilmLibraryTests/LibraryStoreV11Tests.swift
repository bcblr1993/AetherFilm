import Foundation
import Testing
import FilmDomain
import FilmLibrary

@Suite struct LibraryStoreV11Tests {
    @Test func decodesLegacySchema1SnapshotWithDefaultV11Fields() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("library.json")

        let legacyJSON = """
        {
          "schema": 1,
          "localItems": [],
          "recentItems": [],
          "connections": [],
          "progress": {}
        }
        """
        try Data(legacyJSON.utf8).write(to: url)

        let store = LibraryStore(url: url)
        let loaded = try await store.load()
        #expect(loaded.schema == 1)
        #expect(loaded.mediaServerConnections.isEmpty)
        #expect(loaded.offlineDownloads.isEmpty)
        #expect(loaded.introSkipDuration == 85)
        #expect(loaded.nfoCache.isEmpty)
    }

    @Test func persistsMediaServersOfflineDownloadsIntroSkipAndBackupMerge() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.json")
        let store = LibraryStore(url: url)

        var snapshot = LibrarySnapshot()
        let server = try MediaServerConnection(
            kind: .jellyfin,
            name: "NAS Jellyfin",
            baseURL: "http://192.168.50.4:8096",
            username: "viewer",
            userID: "user-1"
        ).validated()
        let item = MediaItem(name: "Dune.2021.2160p.mkv", path: "Movies/Dune.2021.2160p.mkv")
        let download = OfflineDownloadRecord(
            itemID: item.id,
            item: item,
            localFileName: "dune.mkv",
            subtitleFileName: "dune.zh.srt",
            totalBytes: 1024,
            downloadedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        snapshot.mediaServerConnections = [server]
        snapshot.offlineDownloads[item.id] = download
        snapshot.introSkipDuration = 90
        snapshot.nfoCache[item.id] = NFOMetadata(kind: .movie, title: "沙丘", year: 2021, rating: 8.1)
        snapshot.favoriteItemIDs = [item.id]
        snapshot.savedItems[item.id] = item
        snapshot.progress[item.id] = PlaybackProgress(itemID: item.id, position: 120, duration: 7200)

        try await store.save(snapshot)

        let reloadedStore = LibraryStore(url: url)
        let reloaded = try await reloadedStore.load()
        #expect(reloaded.mediaServerConnections == [server])
        #expect(reloaded.offlineDownloads[item.id] == download)
        #expect(reloaded.introSkipDuration == 90)
        #expect(reloaded.nfoCache[item.id]?.title == "沙丘")

        let backupData = try LibraryBackup.export(snapshot: reloaded)
        let merged = try LibraryBackup.merge(backupData: backupData, into: LibrarySnapshot())
        #expect(merged.mediaServerConnections == [server])
        #expect(merged.favoriteItemIDs == [item.id])
        #expect(merged.progress[item.id]?.position == 120)
        #expect(merged.introSkipDuration == 90)
        // Offline file records are device-local and should not import dangling file references from another machine.
        #expect(merged.offlineDownloads.isEmpty)
    }
}
