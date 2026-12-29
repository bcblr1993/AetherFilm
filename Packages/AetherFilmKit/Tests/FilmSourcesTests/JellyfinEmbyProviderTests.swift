import Foundation
import Testing
import FilmDomain
@testable import FilmSources

@Suite struct JellyfinEmbyProviderTests {
    @Test func authenticatesListsViewsItemsAndStreamsViaLoopbackWithoutLeakingToken() async throws {
        let payload = Data((0..<8192).map { UInt8($0 & 0xff) })
        let connection = try MediaServerConnection(
            kind: .jellyfin,
            name: "Home Jellyfin",
            baseURL: "http://jellyfin.local:8096",
            username: "viewer"
        ).validated()

        let provider = JellyfinEmbyProvider { request in
            let url = try #require(request.url)
            let path = url.path
            let authHeader = request.value(forHTTPHeaderField: "Authorization") ?? ""
            #expect(authHeader.contains("MediaBrowser"))

            if path == "/Users/AuthenticateByName" {
                #expect(request.httpMethod == "POST")
                let json = """
                {
                  "AccessToken": "secret-access-token-xyz",
                  "User": { "Id": "uid-42", "Name": "viewer" },
                  "ServerId": "srv-1"
                }
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
                return (Data(json.utf8), resp)
            }

            #expect(request.value(forHTTPHeaderField: "X-Emby-Token") == "secret-access-token-xyz")

            if path == "/System/Info" {
                let json = #"{"ServerName":"Aether NAS Jellyfin","Version":"10.9.11"}"#
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(json.utf8), resp)
            }

            if path == "/Users/uid-42/Views" {
                let json = """
                {
                  "Items": [
                    { "Id": "lib-movies", "Name": "Movies", "Type": "CollectionFolder", "IsFolder": true },
                    { "Id": "lib-tv", "Name": "TV Shows", "Type": "CollectionFolder", "IsFolder": true }
                  ]
                }
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(json.utf8), resp)
            }

            if path == "/Users/uid-42/Items" {
                let json = """
                {
                  "Items": [
                    {
                      "Id": "item-99",
                      "Name": "Interstellar",
                      "Type": "Movie",
                      "IsFolder": false,
                      "ProductionYear": 2014,
                      "CommunityRating": 8.7,
                      "Overview": "Deep space voyage.",
                      "Genres": ["Sci-Fi", "Drama"],
                      "RunTimeTicks": 101400000000,
                      "MediaSources": [{ "Container": "mkv", "Size": \(payload.count), "Path": "/media/Interstellar.2014.2160p.mkv" }]
                    }
                  ]
                }
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(json.utf8), resp)
            }

            if path == "/Videos/item-99/stream" {
                if request.httpMethod == "HEAD" {
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": "\(payload.count)"])!
                    return (Data(), resp)
                }
                let rangeHeader = try #require(request.value(forHTTPHeaderField: "Range"))
                let range = try ByteRange(header: rangeHeader, size: Int64(payload.count))
                let slice = payload.subdata(in: Int(range.lowerBound)..<Int(range.upperBound + 1))
                let resp = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: [
                    "Content-Range": "bytes \(range.lowerBound)-\(range.upperBound)/\(payload.count)",
                    "Content-Length": "\(slice.count)"
                ])!
                return (slice, resp)
            }

            if path == "/Users/uid-42/PlayedItems/item-99" {
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data("{}".utf8), resp)
            }

            Issue.record("Unexpected path: \(path)")
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(), resp)
        }

        let auth = try await provider.authenticate(connection, password: "my-password")
        #expect(auth.userID == "uid-42")
        #expect(auth.accessToken == "secret-access-token-xyz")
        #expect(auth.serverName == "Aether NAS Jellyfin")

        var authenticated = connection
        authenticated.userID = auth.userID
        authenticated.serverName = auth.serverName

        let views = try await provider.listDirectory(authenticated, accessToken: auth.accessToken, parentID: nil)
        #expect(views.items.map(\.name) == ["Movies", "TV Shows"])
        #expect(views.items.allSatisfy { $0.isDirectory })

        let listing = try await provider.listDirectory(authenticated, accessToken: auth.accessToken, parentID: "lib-movies")
        #expect(listing.items.count == 1)
        let movie = listing.items[0]
        #expect(movie.path == "item-99")
        #expect(movie.size == Int64(payload.count))
        #expect(listing.metadataByItemID[movie.id]?.title == "Interstellar")
        #expect(listing.metadataByItemID[movie.id]?.rating == 8.7)
        #expect(listing.metadataByItemID[movie.id]?.runtimeMinutes == 169)

        let reader = MediaServerByteRangeReader(
            provider: provider,
            connection: authenticated,
            accessToken: auth.accessToken,
            itemID: "item-99"
        )
        let server = SMBStreamingServer(reader: reader, path: movie.name, size: Int64(payload.count))
        let streamURL = try await server.start()
        defer { Task { await server.stop() } }
        #expect(!streamURL.absoluteString.contains("secret-access-token-xyz"))
        #expect(streamURL.host == "127.0.0.1")

        let (streamedData, _) = try await URLSession.shared.data(from: streamURL)
        #expect(streamedData == payload)

        try await provider.reportWatched(authenticated, accessToken: auth.accessToken, itemID: "item-99", watched: true)
    }

    @Test func maps401ToAuthenticationFailed() async throws {
        let connection = try MediaServerConnection(
            kind: .emby,
            name: "Emby",
            baseURL: "http://emby.local:8096",
            username: "viewer"
        ).validated()
        let provider = JellyfinEmbyProvider { request in
            let resp = HTTPURLResponse(url: try #require(request.url), statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(), resp)
        }
        await #expect(throws: SMBError.authenticationFailed) {
            _ = try await provider.authenticate(connection, password: "wrong")
        }
    }
}
