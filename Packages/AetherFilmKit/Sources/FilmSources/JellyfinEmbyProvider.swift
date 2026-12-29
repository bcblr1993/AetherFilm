import Foundation
import FilmDomain

public struct MediaServerByteRangeReader: ByteRangeReadable {
    private let provider: any MediaServerProviding
    private let connection: MediaServerConnection
    private let accessToken: String
    private let itemID: String

    public init(
        provider: any MediaServerProviding,
        connection: MediaServerConnection,
        accessToken: String,
        itemID: String
    ) {
        self.provider = provider
        self.connection = connection
        self.accessToken = accessToken
        self.itemID = itemID
    }

    public func read(range: Range<Int64>) async throws -> Data {
        try await provider.readStream(connection, accessToken: accessToken, itemID: itemID, range: range)
    }
}

public actor JellyfinEmbyProvider: MediaServerProviding {
    public typealias HTTPExecutor = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private static let maxReadSize: Int64 = 4 * 1_024 * 1_024
    private static let deviceID = "AetherFilm-Apple"
    private let executor: HTTPExecutor

    public init(executor: HTTPExecutor? = nil) {
        if let executor {
            self.executor = executor
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 60
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: configuration)
            self.executor = { request in
                try await session.data(for: request)
            }
        }
    }

    public func authenticate(_ connection: MediaServerConnection, password: String) async throws -> MediaServerAuthResult {
        let valid = try connection.validated()
        let url = try buildURL(baseURL: valid.baseURL, path: "/Users/AuthenticateByName")
        var request = makeRequest(url: url, method: "POST", token: nil)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = ["Username": valid.username, "Pw": password]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, http) = try await execute(request)
        try validateStatus(http)
        let decoded = try JSONDecoder().decode(AuthResponse.self, from: data)
        guard !decoded.accessToken.isEmpty, !decoded.user.id.isEmpty else {
            throw SMBError.authenticationFailed
        }
        let serverName = try? await fetchServerName(baseURL: valid.baseURL, token: decoded.accessToken)
        return MediaServerAuthResult(userID: decoded.user.id, accessToken: decoded.accessToken, serverName: serverName)
    }

    public func authenticateWithAPIKey(_ connection: MediaServerConnection, apiKey: String) async throws -> MediaServerAuthResult {
        let valid = try connection.validated()
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { throw SMBError.authenticationFailed }

        let usersURL = try buildURL(baseURL: valid.baseURL, path: "/Users")
        let (usersData, usersHTTP) = try await execute(makeRequest(url: usersURL, method: "GET", token: trimmedKey))
        try validateStatus(usersHTTP)
        let users = try JSONDecoder().decode([ServerUser].self, from: usersData)
        let matchedUser = users.first { !valid.username.isEmpty && $0.name.caseInsensitiveCompare(valid.username) == .orderedSame } ?? users.first
        guard let user = matchedUser, !user.id.isEmpty else {
            throw SMBError.authenticationFailed
        }
        let serverName = try? await fetchServerName(baseURL: valid.baseURL, token: trimmedKey)
        return MediaServerAuthResult(userID: user.id, accessToken: trimmedKey, serverName: serverName)
    }

    public func listDirectory(
        _ connection: MediaServerConnection,
        accessToken: String,
        parentID: String?
    ) async throws -> MediaServerListing {
        let valid = try connection.validated()
        guard let userID = valid.userID, !userID.isEmpty else { throw SMBError.authenticationFailed }

        let url: URL
        if let parentID, !parentID.isEmpty {
            url = try buildURL(
                baseURL: valid.baseURL,
                path: "/Users/\(userID)/Items",
                queryItems: [
                    URLQueryItem(name: "ParentId", value: parentID),
                    URLQueryItem(name: "Fields", value: "Overview,Genres,RunTimeTicks,ProductionYear,CommunityRating,MediaSources,Path,OriginalTitle,Taglines"),
                    URLQueryItem(name: "SortBy", value: "IsFolder,SortName"),
                    URLQueryItem(name: "SortOrder", value: "Ascending")
                ]
            )
        } else {
            url = try buildURL(baseURL: valid.baseURL, path: "/Users/\(userID)/Views")
        }

        let (data, http) = try await execute(makeRequest(url: url, method: "GET", token: accessToken))
        try validateStatus(http)
        let decoded = try JSONDecoder().decode(ItemsResponse.self, from: data)

        var items: [MediaItem] = []
        var metadataMap: [String: NFOMetadata] = [:]

        for dto in decoded.items {
            let isFolder = dto.isFolder == true
                || ["CollectionFolder", "Folder", "Series", "Season", "BoxSet"].contains(dto.type ?? "")
            let source = dto.mediaSources?.first
            let container = source?.container?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let displayName: String
            if isFolder {
                displayName = dto.name
            } else {
                let rawExt = (source?.path.map { ($0 as NSString).pathExtension.lowercased() }) ?? container ?? "mp4"
                let safeExt = MediaFormats.video.contains(rawExt) ? rawExt : "mp4"
                if let season = dto.parentIndexNumber, let ep = dto.indexNumber {
                    let prefix = dto.seriesName.map { "\($0) " } ?? ""
                    displayName = "\(prefix)S\(String(format: "%02d", season))E\(String(format: "%02d", ep)) - \(dto.name).\(safeExt)"
                } else {
                    displayName = dto.name.lowercased().hasSuffix(".\(safeExt)") ? dto.name : "\(dto.name).\(safeExt)"
                }
            }

            let mediaItem = MediaItem(
                name: displayName,
                path: dto.id,
                sourceID: valid.id,
                isDirectory: isFolder,
                size: source?.size
            )
            items.append(mediaItem)

            if !isFolder || dto.overview != nil || dto.communityRating != nil {
                let kind: NFOMetadata.Kind = {
                    switch dto.type {
                    case "Episode": return .episode
                    case "Series": return .tvshow
                    default: return .movie
                    }
                }()
                let runtimeMinutes = dto.runTimeTicks.map { Int($0 / 600_000_000) }
                metadataMap[mediaItem.id] = NFOMetadata(
                    kind: kind,
                    title: dto.name,
                    originalTitle: dto.originalTitle,
                    showTitle: dto.seriesName,
                    tagline: dto.taglines?.first,
                    plot: dto.overview,
                    year: dto.productionYear,
                    runtimeMinutes: runtimeMinutes.flatMap { $0 > 0 ? $0 : nil },
                    rating: dto.communityRating,
                    season: dto.parentIndexNumber,
                    episode: dto.indexNumber,
                    genres: dto.genres ?? []
                )
            }
        }

        return MediaServerListing(items: items, metadataByItemID: metadataMap)
    }

    public func fileSize(_ connection: MediaServerConnection, accessToken: String, itemID: String) async throws -> Int64 {
        let valid = try connection.validated()
        let url = try buildURL(
            baseURL: valid.baseURL,
            path: "/Videos/\(itemID)/stream",
            queryItems: [URLQueryItem(name: "static", value: "true")]
        )
        let (_, http) = try await execute(makeRequest(url: url, method: "HEAD", token: accessToken))
        try validateStatus(http)
        if let contentLength = http.value(forHTTPHeaderField: "Content-Length"), let size = Int64(contentLength), size > 0 {
            return size
        }
        if http.expectedContentLength > 0 {
            return http.expectedContentLength
        }
        throw SMBError.notFound
    }

    public func readStream(
        _ connection: MediaServerConnection,
        accessToken: String,
        itemID: String,
        range: Range<Int64>
    ) async throws -> Data {
        guard range.lowerBound >= 0, range.upperBound > range.lowerBound else {
            throw FilmError.invalidRange
        }
        let requestedCount = min(range.upperBound - range.lowerBound, Self.maxReadSize)
        let end = range.lowerBound + requestedCount - 1
        let valid = try connection.validated()
        let url = try buildURL(
            baseURL: valid.baseURL,
            path: "/Videos/\(itemID)/stream",
            queryItems: [URLQueryItem(name: "static", value: "true")]
        )
        var request = makeRequest(url: url, method: "GET", token: accessToken)
        request.setValue("bytes=\(range.lowerBound)-\(end)", forHTTPHeaderField: "Range")
        let (data, http) = try await execute(request)
        if http.statusCode == 206 {
            return data.count > Int(requestedCount) ? data.prefix(Int(requestedCount)) : data
        }
        if http.statusCode == 200 {
            let start = Int(range.lowerBound)
            guard start < data.count else { return Data() }
            let sliceEnd = min(data.count, start + Int(requestedCount))
            return data.subdata(in: start..<sliceEnd)
        }
        try validateStatus(http)
        return Data()
    }

    public func reportWatched(
        _ connection: MediaServerConnection,
        accessToken: String,
        itemID: String,
        watched: Bool
    ) async throws {
        let valid = try connection.validated()
        guard let userID = valid.userID, !userID.isEmpty else { throw SMBError.authenticationFailed }
        let url = try buildURL(baseURL: valid.baseURL, path: "/Users/\(userID)/PlayedItems/\(itemID)")
        let (_, http) = try await execute(makeRequest(url: url, method: watched ? "POST" : "DELETE", token: accessToken))
        try validateStatus(http)
    }

    public func reportProgress(
        _ connection: MediaServerConnection,
        accessToken: String,
        itemID: String,
        positionSeconds: Double,
        isPaused: Bool
    ) async throws {
        let valid = try connection.validated()
        let url = try buildURL(baseURL: valid.baseURL, path: "/Sessions/Playing/Progress")
        var request = makeRequest(url: url, method: "POST", token: accessToken)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let ticks = Int64(max(0, positionSeconds) * 10_000_000)
        let payload: [String: Any] = [
            "ItemId": itemID,
            "PositionTicks": ticks,
            "IsPaused": isPaused,
            "PlayMethod": "DirectStream"
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (_, http) = try await execute(request)
        try validateStatus(http)
    }

    private func fetchServerName(baseURL: String, token: String) async throws -> String? {
        let url = try buildURL(baseURL: baseURL, path: "/System/Info")
        let (data, http) = try await execute(makeRequest(url: url, method: "GET", token: token))
        guard (200..<300).contains(http.statusCode) else { return nil }
        return try JSONDecoder().decode(SystemInfoResponse.self, from: data).serverName
    }

    private func buildURL(baseURL: String, path: String, queryItems: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(string: baseURL) else {
            throw FilmError.invalidConnection
        }
        let normalizedSuffix = path.hasPrefix("/") ? path : "/" + path
        components.path = components.path + normalizedSuffix
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw FilmError.invalidConnection
        }
        return url
    }

    private func makeRequest(url: URL, method: String, token: String?) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(
            #"MediaBrowser Client="AetherFilm", Device="Apple", DeviceId="\#(Self.deviceID)", Version="1.1.0""#,
            forHTTPHeaderField: "Authorization"
        )
        if let token, !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "X-Emby-Token")
        }
        return request
    }

    private func execute(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await executor(request)
            guard let http = response as? HTTPURLResponse else {
                throw SMBError.connectionFailed
            }
            return (data, http)
        } catch let error as SMBError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError {
            switch urlError.code {
            case .timedOut: throw SMBError.timedOut
            case .cancelled: throw CancellationError()
            default: throw SMBError.connectionFailed
            }
        } catch {
            throw SMBError.connectionFailed
        }
    }

    private func validateStatus(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200..<300: return
        case 401: throw SMBError.authenticationFailed
        case 403: throw SMBError.permissionDenied
        case 404: throw SMBError.notFound
        case 408, 504: throw SMBError.timedOut
        default: throw SMBError.connectionFailed
        }
    }
}

private struct AuthResponse: Decodable {
    let accessToken: String
    let user: ServerUser

    private enum CodingKeys: String, CodingKey {
        case accessToken = "AccessToken"
        case user = "User"
    }
}

private struct ServerUser: Decodable {
    let id: String
    let name: String

    private enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
    }
}

private struct SystemInfoResponse: Decodable {
    let serverName: String?

    private enum CodingKeys: String, CodingKey {
        case serverName = "ServerName"
    }
}

private struct ItemsResponse: Decodable {
    let items: [ItemDTO]

    private enum CodingKeys: String, CodingKey {
        case items = "Items"
    }
}

private struct ItemDTO: Decodable {
    let id: String
    let name: String
    let originalTitle: String?
    let type: String?
    let isFolder: Bool?
    let overview: String?
    let productionYear: Int?
    let communityRating: Double?
    let runTimeTicks: Int64?
    let genres: [String]?
    let taglines: [String]?
    let indexNumber: Int?
    let parentIndexNumber: Int?
    let seriesName: String?
    let mediaSources: [MediaSourceDTO]?

    private enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case originalTitle = "OriginalTitle"
        case type = "Type"
        case isFolder = "IsFolder"
        case overview = "Overview"
        case productionYear = "ProductionYear"
        case communityRating = "CommunityRating"
        case runTimeTicks = "RunTimeTicks"
        case genres = "Genres"
        case taglines = "Taglines"
        case indexNumber = "IndexNumber"
        case parentIndexNumber = "ParentIndexNumber"
        case seriesName = "SeriesName"
        case mediaSources = "MediaSources"
    }
}

private struct MediaSourceDTO: Decodable {
    let container: String?
    let size: Int64?
    let path: String?

    private enum CodingKeys: String, CodingKey {
        case container = "Container"
        case size = "Size"
        case path = "Path"
    }
}
