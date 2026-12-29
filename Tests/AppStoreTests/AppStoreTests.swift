import XCTest
import FilmDomain
import FilmLibrary
import FilmSources
@testable import AetherFilm

@MainActor final class AppStoreTests: XCTestCase {
    private var directory: URL!
    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("FilmAppStoreTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func makeStore(smb: (any SMBFileProviding)? = nil,
                           webdav: (any WebDAVFileProviding)? = nil,
                           credentialsReader: (@MainActor (SMBConnection) throws -> SMBCredentials)? = nil) -> AppStore {
        AppStore(
            library: LibraryStore(url: directory.appendingPathComponent("library.json")),
            smb: smb,
            webdav: webdav,
            credentialsReader: credentialsReader
        )
    }

    func testResumeAndWatchedStateSurviveReopening() async throws {
        let item = MediaItem(name: "example.mp4", path: directory.appendingPathComponent("example.mp4").path)
        let store = makeStore(); await store.load()
        store.snapshot.localItems = [item]
        store.recordProgress(item, position: 5, duration: 30)
        await store.flushProgress()
        let reopened = makeStore(); await reopened.load()
        XCTAssertEqual(reopened.progress(for: item)?.resumePosition, 5)
        XCTAssertEqual(reopened.continueItems.map(\.id), [item.id])
        await reopened.markWatched(item)
        XCTAssertTrue(reopened.continueItems.isEmpty)
        await reopened.clearProgress(item)
        XCTAssertNil(reopened.progress(for: item))
    }

    func testNASDirectoriesAndLastOpenedRowRestoreAndStayInsideRoot() async throws {
        let source = SMBConnection(name: "Test NAS", host: "fixture.invalid", share: "Videos", rootPath: "Movies")
        let provider = BrowseStateProvider()
        let credentials: @MainActor (SMBConnection) throws -> SMBCredentials = { _ in
            SMBCredentials(username: "fixture", password: "")
        }
        let store = makeStore(smb: provider, credentialsReader: credentials)
        await store.load(); store.snapshot.connections = [source]
        await store.select(.smb(source.id))
        await store.browse(path: "Movies/中文 剧集")
        await store.toggleFavoriteDirectory()
        let item = try XCTUnwrap(store.displayItems.first)
        await store.play(item)
        await store.select(.local)
        await store.select(.smb(source.id))
        XCTAssertEqual(store.currentPath, "Movies/中文 剧集")
        XCTAssertEqual(store.lastBrowsedItemID, item.id)
        XCTAssertEqual(store.favoriteDirectories, ["Movies/中文 剧集"])

        let reopened = makeStore(smb: provider, credentialsReader: credentials)
        await reopened.load(); await reopened.select(.smb(source.id))
        XCTAssertEqual(reopened.currentPath, "Movies/中文 剧集")
        XCTAssertEqual(reopened.lastBrowsedItemID, item.id)
        await reopened.toggleFavoriteDirectory()
        XCTAssertTrue(reopened.favoriteDirectories.isEmpty)
        reopened.snapshot.nasBrowse[source.id.uuidString] = NASBrowseState(lastPath: "Other", favoritePaths: ["Other"])
        await reopened.select(.smb(source.id))
        XCTAssertEqual(reopened.currentPath, "Movies")
        XCTAssertTrue(reopened.favoriteDirectories.isEmpty)
        await reopened.removeConnection(source)
        XCTAssertNil(reopened.snapshot.nasBrowse[source.id.uuidString])
    }

    func testAutoplayOffPersistsCompletionAndManualNextStillWorks() async throws {
        let store = makeStore(); await store.load()
        let first = MediaItem(name: "episode1.mp4", path: "owned-first")
        let second = MediaItem(name: "episode2.mp4", path: "owned-second")
        store.snapshot.localItems = [second, first]
        await store.setAutomaticallyPlayNext(false)
        await store.play(first)
        let session = store.beginPlaybackSession(for: first)
        await store.completePlayback(after: first, sessionID: session)
        XCTAssertEqual(store.playingItem?.id, first.id)
        XCTAssertEqual(store.progress(for: first)?.isWatched, true)
        let reopened = makeStore(); await reopened.load()
        XCTAssertFalse(reopened.snapshot.automaticallyPlayNext)
        XCTAssertEqual(reopened.progress(for: first)?.isWatched, true)
        await store.playNext(after: first)
        XCTAssertEqual(store.playingItem?.id, second.id)
    }

    func testPausedSeekNearEndPersistsAsResumeUntilPlaybackIsConfirmed() async throws {
        let item = MediaItem(name: "short.mp4", path: directory.appendingPathComponent("short.mp4").path)
        let store = makeStore(); await store.load()
        store.snapshot.localItems = [item]
        store.recordProgress(item, position: 11.5, duration: 12, allowsAutomaticWatched: false)
        await store.flushProgress()

        let reopened = makeStore(); await reopened.load()
        XCTAssertEqual(reopened.progress(for: item)?.resumePosition, 11.5)
        XCTAssertEqual(reopened.progress(for: item)?.isWatched, false)
        XCTAssertEqual(reopened.continueItems.map(\.id), [item.id])

        reopened.recordProgress(item, position: 11.5, duration: 12, allowsAutomaticWatched: true)
        await reopened.flushProgress()
        let completed = makeStore(); await completed.load()
        XCTAssertEqual(completed.progress(for: item)?.isWatched, true)
        XCTAssertTrue(completed.continueItems.isEmpty)
        completed.recordProgress(item, position: 11, duration: 12, allowsAutomaticWatched: false)
        await completed.flushProgress()
        let stillCompleted = makeStore(); await stillCompleted.load()
        XCTAssertEqual(stillCompleted.progress(for: item)?.isWatched, true,
                       "An unconfirmed seek must preserve a previously confirmed watched state.")
    }

    func testHealthyAutomaticWatchedSessionPersistsBeforeCompletion() async throws {
        let item = MediaItem(name: "short.mp4", path: "fixture-only")
        let store = makeStore(); await store.load(); store.playingItem = item
        let session = store.beginPlaybackSession(for: item)
        store.recordProgress(item, position: 11.5, duration: 12, sessionID: session)
        await store.flushProgress()
        let saved = try await LibraryStore(url: directory.appendingPathComponent("library.json")).load()
        XCTAssertTrue(try XCTUnwrap(saved.progress[item.id]).isWatched)
        XCTAssertEqual(saved.progress[item.id]?.position, 11.5)
    }

    func testFailedSessionRetractsAutomaticWatchedButRetainsResume() async throws {
        let item = MediaItem(name: "short.mp4", path: "fixture-only")
        let store = makeStore(); await store.load(); store.playingItem = item
        let session = store.beginPlaybackSession(for: item)
        store.recordProgress(item, position: 11.5, duration: 12, sessionID: session)
        await store.flushProgress()
        let before = try await LibraryStore(url: directory.appendingPathComponent("library.json")).load()
        XCTAssertTrue(try XCTUnwrap(before.progress[item.id]).isWatched)
        let olderSave = Task { await store.flushProgress() }
        store.rejectAutomaticWatched(item, sessionID: session)
        store.recordProgress(item, position: 11.6, duration: 12, sessionID: session)
        await store.flushProgress(); await olderSave.value
        let saved = try await LibraryStore(url: directory.appendingPathComponent("library.json")).load()
        XCTAssertFalse(try XCTUnwrap(saved.progress[item.id]).isWatched)
        XCTAssertEqual(saved.progress[item.id]?.resumePosition, 11.6)
    }

    func testPriorWatchedHistorySurvivesNewSessionFailure() async throws {
        let item = MediaItem(name: "short.mp4", path: "fixture-only")
        let initial = makeStore(); await initial.load(); await initial.markWatched(item)
        let store = makeStore(); await store.load(); store.playingItem = item
        let session = store.beginPlaybackSession(for: item)
        store.recordProgress(item, position: 11.5, duration: 12, sessionID: session)
        store.rejectAutomaticWatched(item, sessionID: session)
        await store.flushProgress()
        let saved = try await LibraryStore(url: directory.appendingPathComponent("library.json")).load()
        XCTAssertTrue(try XCTUnwrap(saved.progress[item.id]).isWatched)
    }

    func testManualMarkAfterAutomaticWatchedSurvivesSessionFailure() async throws {
        let item = MediaItem(name: "short.mp4", path: "fixture-only")
        let store = makeStore(); await store.load(); store.playingItem = item
        let session = store.beginPlaybackSession(for: item)
        store.recordProgress(item, position: 11.5, duration: 12, sessionID: session)
        await store.markWatched(item)
        store.rejectAutomaticWatched(item, sessionID: session)
        store.recordProgress(item, position: 11.6, duration: 12, sessionID: session)
        await store.flushProgress()
        let saved = try await LibraryStore(url: directory.appendingPathComponent("library.json")).load()
        XCTAssertTrue(try XCTUnwrap(saved.progress[item.id]).isWatched)
    }

    func testStoppedSessionFailureCannotRetractNewSessionWatched() async throws {
        let item = MediaItem(name: "short.mp4", path: "fixture-only")
        let store = makeStore(); await store.load(); store.playingItem = item
        let oldSession = store.beginPlaybackSession(for: item)
        store.recordProgress(item, position: 5, duration: 12, sessionID: oldSession)
        await store.stopStreaming(for: item.id, sessionID: oldSession)
        let newSession = store.beginPlaybackSession(for: item)
        store.recordProgress(item, position: 11.5, duration: 12, sessionID: newSession)
        store.rejectAutomaticWatched(item, sessionID: oldSession)
        store.recordProgress(item, position: 1, duration: 12, sessionID: oldSession)
        await store.flushProgress()
        let saved = try await LibraryStore(url: directory.appendingPathComponent("library.json")).load()
        XCTAssertTrue(try XCTUnwrap(saved.progress[item.id]).isWatched)
        XCTAssertEqual(saved.progress[item.id]?.position, 11.5)
        store.rejectAutomaticWatched(item, sessionID: newSession)
        XCTAssertFalse(try XCTUnwrap(store.progress(for: item)).isWatched)
    }

    func testClearedProgressDoesNotRestoreSessionAutomaticWatchedAfterFailure() async throws {
        let item = MediaItem(name: "short.mp4", path: "fixture-only")
        let store = makeStore(); await store.load(); store.playingItem = item
        let session = store.beginPlaybackSession(for: item)
        store.recordProgress(item, position: 11.5, duration: 12, sessionID: session)
        await store.clearProgress(item)
        store.rejectAutomaticWatched(item, sessionID: session)
        store.recordProgress(item, position: 11.6, duration: 12, sessionID: session)
        await store.flushProgress()
        let saved = try await LibraryStore(url: directory.appendingPathComponent("library.json")).load()
        XCTAssertFalse(try XCTUnwrap(saved.progress[item.id]).isWatched)
        XCTAssertEqual(saved.progress[item.id]?.position, 11.6)
    }

    func testRemovingNASRemovesOrphanedResumeEntries() async throws {
        let store = makeStore(); await store.load()
        let source = SMBConnection(name: "Fixture", host: "fixture.invalid", share: "Videos")
        let item = MediaItem(name: "video.mkv", path: "video.mkv", sourceID: source.id)
        let olderItem = MediaItem(name: "older.mkv", path: "older.mkv", sourceID: source.id)
        store.snapshot.connections = [source]
        store.recordProgress(item, position: 5, duration: 30)
        store.snapshot.progress[olderItem.id] = PlaybackProgress(itemID: olderItem.id, position: 5, duration: 30)
        await store.flushProgress()
        await store.removeConnection(source)
        XCTAssertTrue(store.connections.isEmpty)
        XCTAssertTrue(store.continueItems.isEmpty)
        XCTAssertNil(store.progress(for: olderItem), "Source removal also clears progress evicted from recent history.")
        store.recordProgress(item, position: 10, duration: 30)
        XCTAssertNil(store.progress(for: item))
    }

    func testRemovingLocalItemPreservesOriginalFile() async throws {
        let file = directory.appendingPathComponent("mine.mp4")
        let content = Data("owned video fixture".utf8)
        try content.write(to: file)
        let item = MediaItem(name: file.lastPathComponent, path: file.path)
        let store = makeStore(); await store.load(); store.snapshot.localItems = [item]
        await store.removeLocalItem(item)
        XCTAssertTrue(store.localItems.isEmpty)
        XCTAssertEqual(try Data(contentsOf: file), content)
    }

    func testColdLaunchAndOpenFileShareOneLibraryLoad() async throws {
        let file = directory.appendingPathComponent("打开 中文 video.mp4")
        let content = Data("owned cold-open fixture".utf8)
        try content.write(to: file)
        let store = makeStore()
        async let launch: Void = store.load()
        async let incomingFile: Void = store.importFiles([file])
        _ = await (launch, incomingFile)
        XCTAssertEqual(store.localItems.map(\.name), [file.lastPathComponent])
        let reopened = makeStore(); await reopened.load()
        XCTAssertEqual(reopened.localItems.map(\.name), [file.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: file), content)
    }

    #if os(macOS)
    func testReadonlyLocalImportBookmarkSurvivesReopening() async throws {
        let file = directory.appendingPathComponent("只读 中文 video.mp4")
        let content = Data("owned readonly import fixture".utf8)
        try content.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        let store = makeStore()
        await store.importFiles([file])
        XCTAssertNil(store.errorMessage)
        XCTAssertNotNil(try XCTUnwrap(store.localItems.first).bookmark)
        await store.importFiles([file])
        XCTAssertEqual(store.localItems.count, 1)
        let reopened = makeStore()
        await reopened.load()
        let item = try XCTUnwrap(reopened.localItems.first)
        let prepared = try await reopened.preparePlayback(item)
        XCTAssertEqual(try Data(contentsOf: prepared.url), content)
        XCTAssertEqual(prepared.url.standardizedFileURL, file.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: file), content)
    }
    #endif

    func testManualNextDoesNotMarkAnUnfinishedVideoWatched() async throws {
        let store = makeStore(); await store.load()
        let first = MediaItem(name: "episode1.mp4", path: "/fixture/episode1.mp4")
        let second = MediaItem(name: "episode2.mp4", path: "/fixture/episode2.mp4")
        store.snapshot.localItems = [second, first]
        await store.play(first)
        store.recordProgress(first, position: 2, duration: 30)
        await store.playNext(after: first)
        XCTAssertEqual(store.playingItem?.id, second.id)
        XCTAssertEqual(store.progress(for: first)?.isWatched, false)
    }

    func testOldCompletionAfterReopeningSameItemCannotMarkWatchedOrAdvance() async throws {
        let store = makeStore(); await store.load()
        let first = MediaItem(name: "episode1.mp4", path: directory.appendingPathComponent("episode1.mp4").path)
        let second = MediaItem(name: "episode2.mp4", path: directory.appendingPathComponent("episode2.mp4").path)
        try Data("owned session fixture".utf8).write(to: URL(fileURLWithPath: first.path))
        store.snapshot.localItems = [second, first]
        await store.play(first)
        _ = try await store.preparePlayback(first)
        let oldSession = try XCTUnwrap(store.playbackSession(for: first))
        await store.stopStreaming(for: first.id)
        _ = try await store.preparePlayback(first)
        let newSession = try XCTUnwrap(store.playbackSession(for: first))
        XCTAssertNotEqual(oldSession, newSession)
        await store.stopStreaming(for: first.id, sessionID: oldSession)
        XCTAssertEqual(store.playbackSession(for: first), newSession)
        store.recordProgress(first, position: 2, duration: 30)

        await store.completePlayback(after: first, sessionID: oldSession)
        XCTAssertEqual(store.playingItem?.id, first.id)
        XCTAssertEqual(store.progress(for: first)?.isWatched, false)

        await store.completePlayback(after: first, sessionID: newSession)
        XCTAssertEqual(store.playingItem?.id, second.id)
        XCTAssertEqual(store.progress(for: first)?.isWatched, true)
        let reopened = makeStore(); await reopened.load()
        XCTAssertEqual(reopened.progress(for: first)?.isWatched, true)
        await store.stopStreaming()
    }

    func testNASReadFailurePreventsCompletionAndRetryCreatesCleanSession() async throws {
        let source = SMBConnection(name: "Isolated failing source", host: "fixture.invalid", share: "Videos")
        let provider = CompletionFailureProvider()
        let store = makeStore(smb: provider, credentialsReader: { _ in SMBCredentials(username: "fixture", password: "") })
        await store.load()
        let first = MediaItem(name: "episode1.mp4", path: "episode1.mp4", sourceID: source.id)
        let second = MediaItem(name: "episode2.mp4", path: "episode2.mp4", sourceID: source.id)
        store.snapshot.connections = [source]
        store.directoryItems = [first, second]
        store.section = .smb(source.id)
        await store.play(first)
        let prepared = try await store.preparePlayback(first)
        let failedSession = try XCTUnwrap(store.playbackSession(for: first))
        store.recordProgress(first, position: 2, duration: 30)
        do {
            _ = try await URLSession.shared.data(from: prepared.url)
            XCTFail("A source read failure cannot fulfill the advertised HTTP body.")
        } catch { }
        await store.completePlayback(after: first, sessionID: failedSession)
        XCTAssertEqual(store.playingItem?.id, first.id)
        XCTAssertEqual(store.progress(for: first)?.isWatched, false)
        XCTAssertEqual(store.playbackErrorMessage, SMBError.connectionFailed.localizedDescription)

        await provider.allowReads()
        let retry = try await store.preparePlayback(first)
        let retrySession = try XCTUnwrap(store.playbackSession(for: first))
        XCTAssertNotEqual(failedSession, retrySession)
        XCTAssertNil(store.playbackErrorMessage)
        let (data, _) = try await URLSession.shared.data(from: retry.url)
        XCTAssertEqual(data.count, 16)
        await store.completePlayback(after: first, sessionID: failedSession)
        XCTAssertEqual(store.playingItem?.id, first.id)
        await store.completePlayback(after: first, sessionID: retrySession)
        XCTAssertEqual(store.playingItem?.id, second.id)
        XCTAssertEqual(store.progress(for: first)?.isWatched, true)
        await store.stopStreaming()
    }

    func testFavoritesPlaylistsSortingWatchFiltersAndBatchOperations() async throws {
        let store = makeStore()
        await store.load()
        let first = MediaItem(name: "B.mkv", path: "/fixture/B.mkv", size: 200, modifiedAt: Date(timeIntervalSince1970: 100))
        let second = MediaItem(name: "A.mkv", path: "/fixture/A.mkv", size: 500, modifiedAt: Date(timeIntervalSince1970: 300))
        let third = MediaItem(name: "C.mkv", path: "/fixture/C.mkv", size: 100, modifiedAt: Date(timeIntervalSince1970: 200))
        store.snapshot.localItems = [first, second, third]

        XCTAssertEqual(store.displayItems.map(\.name), ["A.mkv", "B.mkv", "C.mkv"])
        await store.setSortOrder(.fileSize, ascending: false)
        XCTAssertEqual(store.displayItems.map(\.name), ["A.mkv", "B.mkv", "C.mkv"])
        await store.setSortOrder(.modifiedDate, ascending: false)
        XCTAssertEqual(store.displayItems.map(\.name), ["A.mkv", "C.mkv", "B.mkv"])

        await store.toggleFavorite(second)
        XCTAssertTrue(store.isFavorite(second))
        XCTAssertEqual(store.favoriteItems.map(\.id), [second.id])

        store.watchFilter = .favorites
        XCTAssertEqual(store.displayItems.map(\.id), [second.id])
        store.watchFilter = .all

        await store.createPlaylist(name: "周末影单")
        let playlist = try XCTUnwrap(store.playlists.first)
        await store.addItem(first, toPlaylist: playlist.id)
        await store.addItem(second, toPlaylist: playlist.id)
        await store.select(.playlist(playlist.id))
        XCTAssertEqual(store.displayItems.map(\.id), [first.id, second.id])

        await store.removeItem(first, fromPlaylist: playlist.id)
        XCTAssertEqual(store.displayItems.map(\.id), [second.id])

        await store.select(.local)
        await store.setSortOrder(.name, ascending: true)
        await store.markAllWatched()
        XCTAssertTrue(store.displayItems.allSatisfy { store.progress(for: $0)?.isWatched == true })
        await store.clearAllProgress()
        XCTAssertTrue(store.displayItems.allSatisfy { store.progress(for: $0) == nil })
    }

    func testDirectStreamAdditionAndPlaybackPreparation() async throws {
        let store = makeStore()
        await store.load()
        try await store.addDirectStream(title: "4K Test Stream", urlString: "https://example.com/streams/demo.m3u8")
        let streamItem = try XCTUnwrap(store.localItems.first)
        XCTAssertTrue(streamItem.isDirectStream)
        let prepared = try await store.preparePlayback(streamItem)
        XCTAssertEqual(prepared.url.absoluteString, "https://example.com/streams/demo.m3u8")
        await store.stopStreaming()
    }

    func testWebDAVSourceBrowseStreamingAndCleanup() async throws {
        let webdavProvider = MockWebDAVProvider()
        let connection = WebDAVConnection(name: "Alist", host: "fixture.invalid", port: 5244, rootPath: "dav/Movies", username: "viewer", useHTTPS: false)
        let store = makeStore(
            webdav: webdavProvider,
            credentialsReader: { _ in SMBCredentials(username: "viewer", password: "secret") }
        )
        await store.load()
        store.snapshot.webdavConnections = [connection]
        await store.select(.webdav(connection.id))
        XCTAssertEqual(store.currentPath, "dav/Movies")
        XCTAssertEqual(store.displayItems.map(\.name), ["Interstellar.2014.2160p.mkv"])

        let video = try XCTUnwrap(store.displayItems.first)
        let prepared = try await store.preparePlayback(video)
        let (data, _) = try await URLSession.shared.data(from: prepared.url)
        XCTAssertEqual(data, Data("webdav-video-stream".utf8))
        store.recordProgress(video, position: 10, duration: 100)
        await store.removeWebDAVConnection(connection)
        XCTAssertTrue(store.webdavConnections.isEmpty)
        XCTAssertNil(store.progress(for: video))
        await store.stopStreaming()
    }

    func testRepeatModesPreviousNextQueueAndSmartSubtitleAutoMatch() async throws {
        let provider = SmartSubtitleProvider()
        let source = SMBConnection(name: "SubNAS", host: "fixture.invalid", share: "Videos")
        let store = makeStore(smb: provider, credentialsReader: { _ in SMBCredentials(username: "fixture", password: "") })
        await store.load()
        store.snapshot.connections = [source]
        await store.select(.smb(source.id))
        let ep1 = try XCTUnwrap(store.displayItems.first { $0.name == "Show.S01E01.mkv" })
        let ep2 = try XCTUnwrap(store.displayItems.first { $0.name == "Show.S01E02.mkv" })

        let matched = await store.autoMatchedSubtitle(for: ep1)
        XCTAssertEqual(matched?.name, "Show.S01E01.zh-Hans.srt")

        await store.play(ep2)
        XCTAssertEqual(store.previousItem(before: ep2)?.id, ep1.id)
        await store.playPrevious(before: ep2)
        XCTAssertEqual(store.playingItem?.id, ep1.id)

        await store.setRepeatMode(.repeatAll)
        XCTAssertEqual(store.previousItem(before: ep1)?.id, ep2.id)
        XCTAssertEqual(store.nextItem(after: ep2)?.id, ep1.id)
    }

    func testFilmPlayerAspectModesAudioDelayMuteAndChapterNavigation() {
        let player = FilmPlayer()
        XCTAssertEqual(player.aspectMode, .fit)
        XCTAssertFalse(player.fillsScreen)
        player.setAspectMode(.fill)
        XCTAssertEqual(player.aspectMode, .fill)
        XCTAssertTrue(player.fillsScreen)
        player.setAspectMode(.ratio21x9)
        XCTAssertEqual(player.aspectMode, .ratio21x9)
        XCTAssertFalse(player.fillsScreen)
        player.setVideoFill(true)
        XCTAssertEqual(player.aspectMode, .fill)
        XCTAssertTrue(player.fillsScreen)

        player.setAudioDelay(0.25)
        XCTAssertEqual(player.audioDelay, 0.25, accuracy: 0.001)
        player.setAudioDelay(-999)
        XCTAssertEqual(player.audioDelay, -60, accuracy: 0.001)

        XCTAssertFalse(player.isMuted)
        player.toggleMute()
        XCTAssertTrue(player.isMuted)
        player.setMuted(false)
        XCTAssertFalse(player.isMuted)

        // Loading a new media URL must reset sync offsets so delays never bleed across episodes.
        player.load(url: URL(string: "https://example.invalid/episode-1.mp4")!)
        player.setSubtitleDelay(1.5)
        player.setAudioDelay(-0.5)
        XCTAssertEqual(player.subtitleDelay, 1.5, accuracy: 0.001)
        XCTAssertEqual(player.audioDelay, -0.5, accuracy: 0.001)
        player.load(url: URL(string: "invalid://not-supported")!)
        XCTAssertEqual(player.subtitleDelay, 0, accuracy: 0.001)
        XCTAssertEqual(player.audioDelay, 0, accuracy: 0.001)
    }

    func testClearingProgressPreservesNASFavoritesAndPlaylistsAndSourceRemovalScrubsOrphans() async throws {
        let source = SMBConnection(name: "NAS", host: "fixture.invalid", share: "Movies")
        let nasMovie = MediaItem(name: "1917.2019.1080p.mkv", path: "Movies/1917.2019.1080p.mkv", sourceID: source.id)
        let store = makeStore()
        await store.load()
        store.snapshot.connections = [source]
        store.recordProgress(nasMovie, position: 120, duration: 7200)
        await store.toggleFavorite(nasMovie)
        await store.createPlaylist(name: "战争片")
        let playlist = try XCTUnwrap(store.playlists.first)
        await store.addItem(nasMovie, toPlaylist: playlist.id)

        // Clearing progress removes recentItems history but MUST keep Favorites & Playlists intact!
        await store.clearProgress(nasMovie)
        XCTAssertNil(store.progress(for: nasMovie))
        XCTAssertEqual(store.favoriteItems.map(\.id), [nasMovie.id])
        XCTAssertEqual(store.items(for: try XCTUnwrap(store.playlists.first)).map(\.id), [nasMovie.id])

        // Reopen from disk to prove persistence independent of directoryItems/recentItems.
        let reopened = makeStore()
        await reopened.load()
        XCTAssertEqual(reopened.favoriteItems.map(\.id), [nasMovie.id])
        XCTAssertEqual(reopened.items(for: try XCTUnwrap(reopened.playlists.first)).map(\.id), [nasMovie.id])

        // Removing the NAS source must scrub orphaned IDs from playlists, favorites, and savedItems.
        await reopened.removeConnection(source)
        XCTAssertTrue(reopened.favoriteItems.isEmpty)
        XCTAssertTrue(reopened.snapshot.savedItems.isEmpty)
        XCTAssertTrue(try XCTUnwrap(reopened.playlists.first).itemIDs.isEmpty)
    }

    func testPlayFromQueueNextUpAndUnifiedPreferredLanguageVLCMapping() async throws {
        let store = makeStore()
        await store.load()
        let ep1 = MediaItem(name: "Show.S01E01.mkv", path: "/fixture/Show.S01E01.mkv")
        let ep2 = MediaItem(name: "Show.S01E02.mkv", path: "/fixture/Show.S01E02.mkv")
        let ep3 = MediaItem(name: "Show.S01E03.mkv", path: "/fixture/Show.S01E03.mkv")
        store.snapshot.localItems = [ep1, ep2, ep3]

        await store.play(ep1)
        XCTAssertEqual(store.playbackQueue.map(\.id), [ep1.id, ep2.id, ep3.id])
        XCTAssertEqual(store.nextUpItem(after: ep1)?.id, ep2.id)

        await store.playFromQueue(ep3)
        XCTAssertEqual(store.playingItem?.id, ep3.id)
        XCTAssertEqual(store.playbackQueue.map(\.id), [ep1.id, ep2.id, ep3.id])
        XCTAssertNil(store.nextUpItem(after: ep3))

        await store.setRepeatMode(.repeatAll)
        XCTAssertEqual(store.nextUpItem(after: ep3)?.id, ep1.id)

        await store.setRepeatMode(.repeatOne)
        XCTAssertNil(store.nextUpItem(after: ep1))

        await store.setRepeatMode(.off)
        XCTAssertNil(store.nextUpItem(after: ep1))

        await store.setPreferredLanguages(audio: "zh-Hans", subtitle: "en")
        XCTAssertEqual(store.vlcPreferredAudioLanguage, "zh,zho,chi")
        XCTAssertEqual(store.vlcPreferredSubtitleLanguage, "en,eng")

        await store.setPreferredLanguages(audio: "ja", subtitle: "ko")
        XCTAssertEqual(store.vlcPreferredAudioLanguage, "ja,jpn")
        XCTAssertEqual(store.vlcPreferredSubtitleLanguage, "ko,kor")

        await store.setPreferredLanguages(audio: "auto", subtitle: "")
        XCTAssertNil(store.vlcPreferredAudioLanguage)
        XCTAssertNil(store.vlcPreferredSubtitleLanguage)
    }

    func testSubtitleCandidatesReuseCachedDirectoryAndCheckSubsSubfolder() async throws {
        let provider = CountingSubtitleProvider()
        let source = SMBConnection(name: "SubNAS", host: "fixture.invalid", share: "Videos")
        let store = makeStore(smb: provider, credentialsReader: { _ in SMBCredentials(username: "fixture", password: "") })
        await store.load()
        store.snapshot.connections = [source]
        await store.select(.smb(source.id))
        let callsAfterSelect = await provider.listCalls(for: "")
        XCTAssertEqual(callsAfterSelect, 1)

        let video = try XCTUnwrap(store.displayItems.first { $0.name == "Show.S01E01.mkv" })
        let candidates = try await store.subtitleCandidates(for: video)
        let rootCallsAfterCandidates = await provider.listCalls(for: "")
        let subsCallsAfterCandidates = await provider.listCalls(for: "Subs")
        XCTAssertEqual(rootCallsAfterCandidates, 1, "Must reuse cached directoryItems instead of re-listing SMB root.")
        XCTAssertEqual(subsCallsAfterCandidates, 1, "Should also inspect Subs child folder.")
        XCTAssertTrue(candidates.contains(where: { $0.name == "Show.S01E01.zh-Hans.srt" }))
    }

    func testLocalSubtitleURLNormalizesGB18030WithoutMutatingOriginalAndCleansUpOnStop() async throws {
        let cfEncoding = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
        let text = "1\n00:00:01,000 --> 00:00:03,000\n本地 GB18030 字幕测试\n"
        let gbBytes = try XCTUnwrap(text.data(using: gb18030))
        let localSubURL = directory.appendingPathComponent("local.chs.srt")
        try gbBytes.write(to: localSubURL)

        let subItem = MediaItem(name: localSubURL.lastPathComponent, path: localSubURL.path)
        let store = makeStore()
        await store.load()
        let normalizedURL = try await store.subtitleURL(subItem)
        XCTAssertNotEqual(normalizedURL.standardizedFileURL, localSubURL.standardizedFileURL)
        XCTAssertEqual(try String(contentsOf: normalizedURL, encoding: .utf8), text)
        XCTAssertEqual(try Data(contentsOf: localSubURL), gbBytes)

        await store.stopStreaming()
        XCTAssertFalse(FileManager.default.fileExists(atPath: normalizedURL.path))
    }

    func testMediaServerBrowseStreamingWatchedSyncAndCleanup() async throws {
        let serverProvider = MockMediaServerProvider()
        let downloadsDir = directory.appendingPathComponent("Downloads")
        let store = AppStore(
            library: LibraryStore(url: directory.appendingPathComponent("library.json")),
            mediaServer: serverProvider,
            downloadsDirectory: downloadsDir,
            mediaServerTokenReader: { _ in "mock-token-123" }
        )
        await store.load()
        let draft = MediaServerDraft(
            kind: .jellyfin,
            name: "Home Jellyfin",
            baseURL: "http://jellyfin.local:8096",
            username: "viewer",
            password: "secret"
        )
        try await store.addMediaServer(draft)
        XCTAssertEqual(store.mediaServerConnections.count, 1)
        let server = try XCTUnwrap(store.mediaServerConnections.first)
        XCTAssertEqual(store.displayItems.map(\.name), ["Movies"])

        let folder = try XCTUnwrap(store.displayItems.first)
        await store.play(folder)
        XCTAssertEqual(store.mediaServerTrail.count, 1)
        XCTAssertEqual(store.displayItems.map(\.name), ["Dune.2021.mkv"])

        let movie = try XCTUnwrap(store.displayItems.first)
        XCTAssertEqual(store.nfoMetadata(for: movie)?.title, "Dune")
        let prepared = try await store.preparePlayback(movie)
        XCTAssertFalse(prepared.url.absoluteString.contains("mock-token-123"))
        let (streamed, _) = try await URLSession.shared.data(from: prepared.url)
        XCTAssertEqual(streamed, Data("jellyfin-direct-stream".utf8))
        await store.stopStreaming()

        await store.syncMediaServerWatched(movie, watched: true)
        let syncedWatched = await serverProvider.lastWatchedReport
        XCTAssertEqual(syncedWatched?.itemID, "movie-1")
        XCTAssertEqual(syncedWatched?.watched, true)

        await store.popMediaServerFolder()
        XCTAssertTrue(store.mediaServerTrail.isEmpty)
        XCTAssertEqual(store.displayItems.map(\.name), ["Movies"])

        await store.removeMediaServer(server)
        XCTAssertTrue(store.mediaServerConnections.isEmpty)
    }

    func testOfflineDownloadPrefersLocalCopyAndDeletePreservesRemote() async throws {
        let webdavProvider = MockWebDAVProvider()
        let downloadsDir = directory.appendingPathComponent("Downloads")
        let connection = WebDAVConnection(name: "Alist", host: "fixture.invalid", port: 5244, rootPath: "dav/Movies", username: "viewer", useHTTPS: false)
        let store = AppStore(
            library: LibraryStore(url: directory.appendingPathComponent("library.json")),
            webdav: webdavProvider,
            downloadsDirectory: downloadsDir,
            credentialsReader: { _ in SMBCredentials(username: "viewer", password: "secret") }
        )
        await store.load()
        store.snapshot.webdavConnections = [connection]
        await store.select(.webdav(connection.id))
        let video = try XCTUnwrap(store.displayItems.first)

        await store.downloadForOffline(video)
        XCTAssertTrue(store.isDownloadedOffline(video))
        XCTAssertEqual(store.downloadedItems.map(\.id), [video.id])

        // Playing should resolve directly to the downloaded local file URL rather than a loopback HTTP stream.
        let prepared = try await store.preparePlayback(video)
        XCTAssertTrue(prepared.url.isFileURL)
        XCTAssertEqual(try Data(contentsOf: prepared.url), Data("webdav-video-stream".utf8))
        await store.stopStreaming()

        await store.deleteOfflineDownload(video)
        XCTAssertFalse(store.isDownloadedOffline(video))
        XCTAssertTrue(store.downloadedItems.isEmpty)
    }

    func testSmartLibraryOrganizationSidecarNFOIntroSkipAndBackupMerge() async throws {
        let videoURL = directory.appendingPathComponent("Arrival.2016.2160p.mkv")
        let nfoURL = directory.appendingPathComponent("Arrival.2016.2160p.nfo")
        try Data("video".utf8).write(to: videoURL)
        try Data("<movie><title>降临</title><year>2016</year><rating>8.0</rating><plot>语言学家与外星生命沟通。</plot></movie>".utf8).write(to: nfoURL)

        let movie = MediaItem(name: videoURL.lastPathComponent, path: videoURL.path)
        let ep1 = MediaItem(name: "Silo.S01E01.mkv", path: directory.appendingPathComponent("Silo.S01E01.mkv").path)
        let ep2 = MediaItem(name: "Silo.S01E02.mkv", path: directory.appendingPathComponent("Silo.S01E02.mkv").path)

        let store = makeStore()
        await store.load()
        store.snapshot.localItems = [movie, ep2, ep1]

        XCTAssertEqual(store.organizedLibrary.movies.map(\.id), [movie.id])
        XCTAssertEqual(store.organizedLibrary.shows.count, 1)
        XCTAssertEqual(store.organizedLibrary.shows[0].seasons[0].episodes.map(\.id), [ep1.id, ep2.id])

        let loadedNFO = await store.loadSidecarNFOIfAvailable(for: movie)
        XCTAssertEqual(loadedNFO?.title, "降临")
        XCTAssertEqual(loadedNFO?.rating, 8.0)

        await store.setIntroSkipDuration(120)
        XCTAssertEqual(store.snapshot.introSkipDuration, 120)

        let backup = try store.exportLibraryBackup()
        let restoredStore = AppStore(library: LibraryStore(url: directory.appendingPathComponent("restored.json")))
        await restoredStore.load()
        try await restoredStore.importLibraryBackup(from: backup)
        XCTAssertEqual(restoredStore.snapshot.introSkipDuration, 120)
        XCTAssertEqual(restoredStore.nfoMetadata(for: movie)?.title, "降临")
    }

    func testFilmPlayerProControlsVolumeBoostAdjustmentsDeinterlaceABLoopAndStats() {
        let player = FilmPlayer()
        XCTAssertEqual(player.volumeBoost, 1.0, accuracy: 0.001)
        player.setVolumeBoost(1.8)
        XCTAssertEqual(player.volumeBoost, 1.8, accuracy: 0.001)
        player.setVolumeBoost(5.0)
        XCTAssertEqual(player.volumeBoost, 2.0, accuracy: 0.001)

        XCTAssertTrue(player.videoAdjustments.isDefault)
        player.setVideoAdjustments(VideoAdjustments(brightness: 1.25, contrast: 1.1, saturation: 1.3, gamma: 0.9, hue: 15))
        XCTAssertFalse(player.videoAdjustments.isDefault)
        XCTAssertEqual(player.videoAdjustments.brightness, 1.25, accuracy: 0.001)
        player.resetVideoAdjustments()
        XCTAssertTrue(player.videoAdjustments.isDefault)

        XCTAssertEqual(player.deinterlaceMode, .auto)
        player.setDeinterlaceMode(.on)
        XCTAssertEqual(player.deinterlaceMode, .on)

        player.setABLoopPointA(10)
        XCTAssertEqual(player.abLoop.pointA, 10)
        XCTAssertFalse(player.abLoop.isActive)
        player.setABLoopPointB(25)
        XCTAssertTrue(player.abLoop.isActive)
        player.clearABLoop()
        XCTAssertFalse(player.abLoop.isActive)

        let stats = player.playbackStatistics
        XCTAssertEqual(stats.volumeBoost, 2.0, accuracy: 0.001)
        XCTAssertEqual(stats.deinterlaceMode, .on)
    }
}

private actor MockMediaServerProvider: MediaServerProviding {
    private let payload = Data("jellyfin-direct-stream".utf8)
    var lastWatchedReport: (itemID: String, watched: Bool)?

    func authenticate(_ connection: MediaServerConnection, password: String) async throws -> MediaServerAuthResult {
        MediaServerAuthResult(userID: "u-1", accessToken: "mock-token-123", serverName: "Home Jellyfin")
    }

    func authenticateWithAPIKey(_ connection: MediaServerConnection, apiKey: String) async throws -> MediaServerAuthResult {
        MediaServerAuthResult(userID: "u-1", accessToken: apiKey, serverName: "Home Jellyfin")
    }

    func listDirectory(_ connection: MediaServerConnection, accessToken: String, parentID: String?) async throws -> MediaServerListing {
        if parentID == nil {
            return MediaServerListing(items: [
                MediaItem(name: "Movies", path: "lib-1", sourceID: connection.id, isDirectory: true)
            ])
        }
        let movie = MediaItem(name: "Dune.2021.mkv", path: "movie-1", sourceID: connection.id, size: Int64(payload.count))
        return MediaServerListing(
            items: [movie],
            metadataByItemID: [movie.id: NFOMetadata(kind: .movie, title: "Dune", year: 2021, rating: 8.2)]
        )
    }

    func fileSize(_ connection: MediaServerConnection, accessToken: String, itemID: String) async throws -> Int64 {
        Int64(payload.count)
    }

    func readStream(_ connection: MediaServerConnection, accessToken: String, itemID: String, range: Range<Int64>) async throws -> Data {
        payload.subdata(in: Int(range.lowerBound)..<min(payload.count, Int(range.upperBound)))
    }

    func reportWatched(_ connection: MediaServerConnection, accessToken: String, itemID: String, watched: Bool) async throws {
        lastWatchedReport = (itemID, watched)
    }

    func reportProgress(_ connection: MediaServerConnection, accessToken: String, itemID: String, positionSeconds: Double, isPaused: Bool) async throws { }
}

private actor CountingSubtitleProvider: SMBFileProviding {
    private var counts: [String: Int] = [:]
    func listCalls(for path: String) -> Int { counts[path, default: 0] }
    func testConnection(_ connection: SMBConnection, credentials: SMBCredentials) async throws { }
    func listDirectory(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> [MediaItem] {
        counts[path, default: 0] += 1
        if path == "Subs" {
            return [
                MediaItem(name: "Show.S01E01.zh-Hans.srt", path: "Subs/Show.S01E01.zh-Hans.srt", sourceID: connection.id)
            ]
        }
        return [
            MediaItem(name: "Show.S01E01.mkv", path: "Show.S01E01.mkv", sourceID: connection.id),
            MediaItem(name: "Subs", path: "Subs", sourceID: connection.id, isDirectory: true)
        ]
    }
    func fileSize(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> Int64 { 16 }
    func readFile(_ connection: SMBConnection, credentials: SMBCredentials, path: String, range: Range<Int64>) async throws -> Data { Data() }
}

private actor MockWebDAVProvider: WebDAVFileProviding {
    private let payload = Data("webdav-video-stream".utf8)
    func testWebDAVConnection(_ connection: WebDAVConnection, password: String) async throws { }
    func listWebDAVDirectory(_ connection: WebDAVConnection, password: String, path: String) async throws -> [MediaItem] {
        [
            MediaItem(
                name: "Interstellar.2014.2160p.mkv",
                path: try SMBPath.joining(path, "Interstellar.2014.2160p.mkv"),
                sourceID: connection.id,
                size: Int64(payload.count)
            )
        ]
    }
    func webdavFileSize(_ connection: WebDAVConnection, password: String, path: String) async throws -> Int64 {
        Int64(payload.count)
    }
    func readWebDAVFile(_ connection: WebDAVConnection, password: String, path: String, range: Range<Int64>) async throws -> Data {
        payload.subdata(in: Int(range.lowerBound)..<min(payload.count, Int(range.upperBound)))
    }
    func testConnection(_ connection: SMBConnection, credentials: SMBCredentials) async throws { }
    func listDirectory(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> [MediaItem] {
        try await listWebDAVDirectory(WebDAVConnection.fromSMBBridge(connection), password: credentials.password, path: path)
    }
    func fileSize(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> Int64 {
        Int64(payload.count)
    }
    func readFile(_ connection: SMBConnection, credentials: SMBCredentials, path: String, range: Range<Int64>) async throws -> Data {
        payload.subdata(in: Int(range.lowerBound)..<min(payload.count, Int(range.upperBound)))
    }
}

private actor SmartSubtitleProvider: SMBFileProviding {
    func testConnection(_ connection: SMBConnection, credentials: SMBCredentials) async throws { }
    func listDirectory(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> [MediaItem] {
        [
            MediaItem(name: "Show.S01E01.mkv", path: "Show.S01E01.mkv", sourceID: connection.id),
            MediaItem(name: "Show.S01E02.mkv", path: "Show.S01E02.mkv", sourceID: connection.id),
            MediaItem(name: "Show.S01E01.en.srt", path: "Show.S01E01.en.srt", sourceID: connection.id),
            MediaItem(name: "Show.S01E01.zh-Hans.srt", path: "Show.S01E01.zh-Hans.srt", sourceID: connection.id),
            MediaItem(name: "Show.S01E02.zh-Hans.srt", path: "Show.S01E02.zh-Hans.srt", sourceID: connection.id)
        ]
    }
    func fileSize(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> Int64 { 32 }
    func readFile(_ connection: SMBConnection, credentials: SMBCredentials, path: String, range: Range<Int64>) async throws -> Data {
        Data("1\n00:00:00,000 --> 00:00:02,000\nSub\n".utf8)
    }
}

private actor CompletionFailureProvider: SMBFileProviding {
    private var fails = true
    func allowReads() { fails = false }
    func testConnection(_ connection: SMBConnection, credentials: SMBCredentials) async throws { }
    func listDirectory(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> [MediaItem] { [] }
    func fileSize(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> Int64 { 16 }
    func readFile(_ connection: SMBConnection, credentials: SMBCredentials, path: String, range: Range<Int64>) async throws -> Data {
        if fails { throw SMBError.connectionFailed }
        return Data(repeating: 0, count: Int(range.count))
    }
}

private actor BrowseStateProvider: SMBFileProviding {
    func testConnection(_ connection: SMBConnection, credentials: SMBCredentials) async throws { }
    func listDirectory(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> [MediaItem] {
        [MediaItem(name: "Episode 02.mp4", path: try SMBPath.joining(path, "Episode 02.mp4"), sourceID: connection.id)]
    }
    func fileSize(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> Int64 { 0 }
    func readFile(_ connection: SMBConnection, credentials: SMBCredentials, path: String, range: Range<Int64>) async throws -> Data { Data() }
}
