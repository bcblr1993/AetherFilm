import Foundation
import FilmDomain
import FilmLibrary
import FilmSources

extension AppStore {
    // MARK: - Smart Library Organization (Movies / TV Shows / NFO)

    var allKnownVideos: [MediaItem] {
        var seen = Set<String>()
        var result: [MediaItem] = []
        let candidates = snapshot.localItems
            + downloadedItems
            + Array(snapshot.savedItems.values)
            + snapshot.recentItems
        for item in candidates where item.isVideo && seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }

    var organizedLibrary: OrganizedMediaLibrary {
        MediaLibraryOrganizer.organize(allKnownVideos)
    }

    func nfoMetadata(for item: MediaItem) -> NFOMetadata? {
        snapshot.nfoCache[item.id]
    }

    func loadSidecarNFOIfAvailable(for item: MediaItem) async -> NFOMetadata? {
        if let cached = snapshot.nfoCache[item.id] { return cached }
        guard !item.isDirectory else { return nil }
        do {
            let rawData: Data?
            if let sourceID = item.sourceID {
                let parentPath = (item.path as NSString).deletingLastPathComponent
                let normalizedParent = (try? SMBPath.normalized(parentPath)) ?? parentPath
                let entries: [MediaItem]
                if activeRemoteSource?.id == sourceID, currentPath == normalizedParent, !directoryItems.isEmpty {
                    entries = directoryItems
                } else if let smbConn = connections.first(where: { $0.id == sourceID }) {
                    entries = try await smb.listDirectory(smbConn, credentials: credentials(for: smbConn), path: normalizedParent)
                } else if let davConn = webdavConnections.first(where: { $0.id == sourceID }) {
                    let creds = try credentials(for: davConn.asSMBConnection)
                    entries = try await webdav.listWebDAVDirectory(davConn, password: creds.password, path: normalizedParent)
                } else {
                    entries = []
                }
                guard let nfoItem = MediaFormats.matchingNFO(for: item, in: entries) else { return nil }
                if let smbConn = connections.first(where: { $0.id == sourceID }) {
                    let creds = try credentials(for: smbConn)
                    let size = try await smb.fileSize(smbConn, credentials: creds, path: nfoItem.path)
                    guard size > 0, size <= 2 * 1024 * 1024 else { return nil }
                    rawData = try await smb.readFile(smbConn, credentials: creds, path: nfoItem.path, range: 0..<size)
                } else if let davConn = webdavConnections.first(where: { $0.id == sourceID }) {
                    let creds = try credentials(for: davConn.asSMBConnection)
                    let size = try await webdav.webdavFileSize(davConn, password: creds.password, path: nfoItem.path)
                    guard size > 0, size <= 2 * 1024 * 1024 else { return nil }
                    rawData = try await webdav.readWebDAVFile(davConn, password: creds.password, path: nfoItem.path, range: 0..<size)
                } else {
                    rawData = nil
                }
            } else if let localURL = item.localURL {
                let folder = localURL.deletingLastPathComponent()
                let nfoCandidates = [
                    folder.appendingPathComponent(item.title + ".nfo"),
                    folder.appendingPathComponent("movie.nfo"),
                    folder.appendingPathComponent("tvshow.nfo")
                ]
                if let existing = nfoCandidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                    rawData = try Data(contentsOf: existing)
                } else {
                    rawData = nil
                }
            } else {
                rawData = nil
            }

            guard let data = rawData, let parsed = NFOParser.parse(data) else { return nil }
            snapshot.nfoCache[item.id] = parsed
            try? await persist()
            return parsed
        } catch {
            return nil
        }
    }

    // MARK: - Media Servers (Jellyfin / Emby)

    func mediaServerAccessToken(for connection: MediaServerConnection) throws -> String {
        if let mediaServerTokenReader {
            return try mediaServerTokenReader(connection)
        }
        return try KeychainStore.read(sourceID: connection.id).password
    }

    func addMediaServer(_ draft: MediaServerDraft) async throws {
        let base = try MediaServerConnection(
            kind: draft.kind,
            name: draft.name,
            baseURL: draft.baseURL,
            username: draft.username
        ).validated()
        let auth: MediaServerAuthResult
        if draft.useAPIKey {
            auth = try await mediaServer.authenticateWithAPIKey(base, apiKey: draft.apiKey)
        } else {
            auth = try await mediaServer.authenticate(base, password: draft.password)
        }
        try Task.checkCancellation()
        var saved = base
        saved.userID = auth.userID
        saved.serverName = auth.serverName
        if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let serverName = auth.serverName, !serverName.isEmpty {
            saved.name = serverName
        }
        if mediaServerTokenReader == nil {
            try KeychainStore.save(SMBCredentials(username: saved.username, password: auth.accessToken), sourceID: saved.id)
        }
        let before = snapshot
        snapshot.mediaServerConnections.append(saved)
        do {
            try await persist()
        } catch {
            snapshot = before
            if mediaServerTokenReader == nil {
                try? KeychainStore.remove(sourceID: saved.id)
            }
            throw error
        }
        await select(.mediaServer(saved.id))
    }

    func removeMediaServer(_ connection: MediaServerConnection) async {
        do {
            let before = snapshot
            if playingItem?.sourceID == connection.id {
                playingItem = nil
                await stopStreaming()
            }
            snapshot.mediaServerConnections.removeAll { $0.id == connection.id }
            let sourcePrefix = connection.id.uuidString + ":"
            snapshot.recentItems.removeAll { $0.sourceID == connection.id }
            snapshot.progress = snapshot.progress.filter { !$0.key.hasPrefix(sourcePrefix) }
            snapshot.favoriteItemIDs.removeAll { $0.hasPrefix(sourcePrefix) }
            snapshot.savedItems = snapshot.savedItems.filter { !$0.key.hasPrefix(sourcePrefix) && $0.value.sourceID != connection.id }
            snapshot.nfoCache = snapshot.nfoCache.filter { !$0.key.hasPrefix(sourcePrefix) }
            for idx in snapshot.playlists.indices {
                snapshot.playlists[idx].itemIDs.removeAll { $0.hasPrefix(sourcePrefix) }
            }
            do { try await persist() } catch { snapshot = before; throw error }
            if mediaServerTokenReader == nil {
                try? KeychainStore.remove(sourceID: connection.id)
            }
            if selectedMediaServer?.id == connection.id || selectedMediaServer == nil {
                await select(.local)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func browseMediaServer(parentID: String?, folderTitle: String?) async {
        guard let server = selectedMediaServer else { return }
        let generation = UUID()
        browseGeneration = generation
        isLoading = true
        errorMessage = nil
        defer { if browseGeneration == generation { isLoading = false } }
        do {
            let token = try mediaServerAccessToken(for: server)
            let listing = try await mediaServer.listDirectory(server, accessToken: token, parentID: parentID)
            try Task.checkCancellation()
            guard browseGeneration == generation, selectedMediaServer?.id == server.id else { return }
            directoryItems = listing.items
            if let parentID, !parentID.isEmpty {
                if let existingIdx = mediaServerTrail.firstIndex(where: { $0.id == parentID }) {
                    mediaServerTrail = Array(mediaServerTrail.prefix(existingIdx + 1))
                } else {
                    mediaServerTrail.append((id: parentID, name: folderTitle ?? parentID))
                }
            } else {
                mediaServerTrail = []
            }
            if !listing.metadataByItemID.isEmpty {
                for (id, meta) in listing.metadataByItemID {
                    snapshot.nfoCache[id] = meta
                }
                try? await persist()
            }
        } catch is CancellationError {
        } catch {
            if browseGeneration == generation {
                errorMessage = error.localizedDescription
            }
        }
    }

    func popMediaServerFolder() async {
        guard !mediaServerTrail.isEmpty else { return }
        mediaServerTrail.removeLast()
        if let parent = mediaServerTrail.last {
            await browseMediaServer(parentID: parent.id, folderTitle: parent.name)
        } else {
            await browseMediaServer(parentID: nil, folderTitle: nil)
        }
    }

    func syncMediaServerWatched(_ item: MediaItem, watched: Bool) async {
        guard let sourceID = item.sourceID,
              let server = mediaServerConnections.first(where: { $0.id == sourceID }),
              let token = try? mediaServerAccessToken(for: server) else { return }
        try? await mediaServer.reportWatched(server, accessToken: token, itemID: item.path, watched: watched)
    }

    // MARK: - Offline Downloads Queue

    var downloadedItems: [MediaItem] {
        let records = snapshot.offlineDownloads.values.sorted { $0.downloadedAt > $1.downloadedAt }
        return records.map(\.item)
    }

    func isDownloadedOffline(_ item: MediaItem) -> Bool {
        guard let record = snapshot.offlineDownloads[item.id] else { return false }
        let fileURL = downloadsDirectory.appendingPathComponent(record.localFileName)
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    func offlineURL(for item: MediaItem) -> URL? {
        guard let record = snapshot.offlineDownloads[item.id] else { return nil }
        return downloadsDirectory.appendingPathComponent(record.localFileName)
    }

    func downloadForOffline(_ item: MediaItem) async {
        guard !item.isDirectory, item.sourceID != nil else { return }
        guard activeDownloadTasks[item.id] == nil else { return }
        activeDownloadProgress[item.id] = 0.01

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.activeDownloadTasks.removeValue(forKey: item.id)
                self.activeDownloadProgress.removeValue(forKey: item.id)
            }
            do {
                try FileManager.default.createDirectory(at: self.downloadsDirectory, withIntermediateDirectories: true)
                let ext = item.fileExtension.isEmpty ? "mp4" : item.fileExtension
                let safeName = "\(UUID().uuidString).\(ext)"
                let partURL = self.downloadsDirectory.appendingPathComponent(safeName + ".part")
                let finalURL = self.downloadsDirectory.appendingPathComponent(safeName)
                defer { try? FileManager.default.removeItem(at: partURL) }

                let (reader, totalSize) = try await self.resolveRemoteReader(for: item)
                guard totalSize > 0 else { throw FilmError.invalidRange }
                FileManager.default.createFile(atPath: partURL.path, contents: nil)
                let handle = try FileHandle(forWritingTo: partURL)
                defer { try? handle.close() }

                let chunkSize: Int64 = 1_024 * 1_024
                var offset: Int64 = 0
                while offset < totalSize {
                    try Task.checkCancellation()
                    let upper = min(totalSize, offset + chunkSize)
                    let data = try await reader.read(range: offset..<upper)
                    guard !data.isEmpty else { throw FilmError.invalidRange }
                    try handle.write(contentsOf: data)
                    offset += Int64(data.count)
                    self.activeDownloadProgress[item.id] = min(0.99, Double(offset) / Double(totalSize))
                }
                try handle.close()
                try FileManager.default.moveItem(at: partURL, to: finalURL)

                let record = OfflineDownloadRecord(
                    itemID: item.id,
                    item: item,
                    localFileName: safeName,
                    subtitleFileName: nil,
                    totalBytes: offset
                )
                self.snapshot.offlineDownloads[item.id] = record
                self.snapshot.savedItems[item.id] = item
                try await self.persist()
            } catch is CancellationError {
            } catch {
                self.errorMessage = "离线下载失败：\(error.localizedDescription)"
            }
        }
        activeDownloadTasks[item.id] = task
        await task.value
    }

    func cancelOfflineDownload(_ item: MediaItem) {
        activeDownloadTasks[item.id]?.cancel()
        activeDownloadTasks.removeValue(forKey: item.id)
        activeDownloadProgress.removeValue(forKey: item.id)
    }

    func deleteOfflineDownload(_ item: MediaItem) async {
        cancelOfflineDownload(item)
        guard let record = snapshot.offlineDownloads.removeValue(forKey: item.id) else { return }
        let fileURL = downloadsDirectory.appendingPathComponent(record.localFileName)
        try? FileManager.default.removeItem(at: fileURL)
        if let subName = record.subtitleFileName {
            try? FileManager.default.removeItem(at: downloadsDirectory.appendingPathComponent(subName))
        }
        do { try await persist() } catch { errorMessage = error.localizedDescription }
    }

    private func resolveRemoteReader(for item: MediaItem) async throws -> (any ByteRangeReadable, Int64) {
        guard let sourceID = item.sourceID else { throw FilmError.missingSource }
        if let smbConn = connections.first(where: { $0.id == sourceID }) {
            let creds = try credentials(for: smbConn)
            let size = try await smb.fileSize(smbConn, credentials: creds, path: item.path)
            return (SMBByteRangeReader(provider: smb, connection: smbConn, credentials: creds, path: item.path), size)
        }
        if let davConn = webdavConnections.first(where: { $0.id == sourceID }) {
            let creds = try credentials(for: davConn.asSMBConnection)
            let size = try await webdav.webdavFileSize(davConn, password: creds.password, path: item.path)
            return (WebDAVByteRangeReader(provider: webdav, connection: davConn, password: creds.password, path: item.path), size)
        }
        if let srvConn = mediaServerConnections.first(where: { $0.id == sourceID }) {
            let token = try mediaServerAccessToken(for: srvConn)
            let size = try await mediaServer.fileSize(srvConn, accessToken: token, itemID: item.path)
            return (MediaServerByteRangeReader(provider: mediaServer, connection: srvConn, accessToken: token, itemID: item.path), size)
        }
        throw FilmError.missingSource
    }

    // MARK: - Intro Skip & Library Backup

    func setIntroSkipDuration(_ seconds: Double) async {
        guard seconds.isFinite, seconds >= 10, seconds <= 300 else { return }
        let before = snapshot.introSkipDuration
        snapshot.introSkipDuration = seconds
        do { try await persist() } catch {
            snapshot.introSkipDuration = before
            errorMessage = error.localizedDescription
        }
    }

    func exportLibraryBackup() throws -> Data {
        try LibraryBackup.export(snapshot: snapshot)
    }

    func importLibraryBackup(from data: Data) async throws {
        let merged = try LibraryBackup.merge(backupData: data, into: snapshot)
        let before = snapshot
        snapshot = merged
        do { try await persist() } catch {
            snapshot = before
            throw error
        }
    }
}
