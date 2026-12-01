import Foundation
import Testing
import FilmDomain
@testable import FilmSources

@Suite struct WebDAVProviderTests {
    @Test func propfindDirectoryListingParsesCollectionsVideosSubtitlesAndChineseNames() async throws {
        let connection = WebDAVConnection(
            id: UUID(),
            name: "Alist",
            host: "nas.local",
            port: 5244,
            rootPath: "dav/Movies",
            username: "viewer",
            useHTTPS: false
        )
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>/dav/Movies/</D:href>
            <D:propstat>
              <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Movies/%E7%A7%91%E5%B9%BB%E5%89%A7%E9%9B%86/</D:href>
            <D:propstat>
              <D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Movies/%E6%B5%81%E6%B5%AA%E5%9C%B0%E7%90%832.2023.2160p.DV.HEVC.mkv</D:href>
            <D:propstat>
              <D:prop>
                <D:resourcetype/>
                <D:getcontentlength>1048576</D:getcontentlength>
                <D:getlastmodified>Sun, 08 Nov 2026 10:00:00 GMT</D:getlastmodified>
              </D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Movies/%E6%B5%81%E6%B5%AA%E5%9C%B0%E7%90%832.2023.2160p.DV.HEVC.zh-Hans.srt</D:href>
            <D:propstat>
              <D:prop>
                <D:resourcetype/>
                <D:getcontentlength>4096</D:getcontentlength>
              </D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Movies/.DS_Store</D:href>
            <D:propstat>
              <D:prop><D:resourcetype/><D:getcontentlength>128</D:getcontentlength></D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Movies/notes.txt</D:href>
            <D:propstat>
              <D:prop><D:resourcetype/><D:getcontentlength>64</D:getcontentlength></D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
        </D:multistatus>
        """

        let provider = WebDAVProvider { request in
            #expect(request.httpMethod == "PROPFIND")
            #expect(request.value(forHTTPHeaderField: "Depth") == "1")
            #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
            let response = HTTPURLResponse(
                url: try #require(request.url),
                statusCode: 207,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/xml"]
            )!
            return (Data(xml.utf8), response)
        }

        let items = try await provider.listWebDAVDirectory(connection, password: "secret-password", path: "")
        #expect(items.map(\.name) == [
            "科幻剧集",
            "流浪地球2.2023.2160p.DV.HEVC.mkv",
            "流浪地球2.2023.2160p.DV.HEVC.zh-Hans.srt"
        ])
        #expect(items[0].isDirectory && items[0].path == "dav/Movies/科幻剧集")
        #expect(items[1].isVideo && items[1].size == 1_048_576)
        #expect(items[2].isSubtitle && items[2].size == 4_096)
    }

    @Test func rangeReadsRootBoundaryAndStreamingServerBridge() async throws {
        let payload = Data((0..<4096).map { UInt8($0 & 0xff) })
        let connection = WebDAVConnection(
            name: "WebDAV NAS",
            host: "nas.local",
            port: 5005,
            rootPath: "dav/Movies",
            username: "viewer",
            useHTTPS: false
        )

        let provider = WebDAVProvider { request in
            let url = try #require(request.url)
            if request.httpMethod == "HEAD" {
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "\(payload.count)"]
                )!
                return (Data(), response)
            }
            if request.httpMethod == "GET" {
                let rangeHeader = try #require(request.value(forHTTPHeaderField: "Range"))
                let range = try ByteRange(header: rangeHeader, size: Int64(payload.count))
                let slice = payload.subdata(in: Int(range.lowerBound)..<(Int(range.upperBound) + 1))
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 206,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "\(slice.count)"]
                )!
                return (slice, response)
            }
            throw SMBError.invalidResponse
        }

        await #expect(throws: FilmError.self) {
            _ = try await provider.webdavFileSize(connection, password: "pw", path: "dav/Other/movie.mkv")
        }

        let bridged = connection.asSMBConnection
        let credentials = SMBCredentials(username: connection.username, password: "pw")
        let size = try await provider.fileSize(bridged, credentials: credentials, path: "dav/Movies/demo.mp4")
        #expect(size == 4096)

        let server = SMBStreamingServer(
            provider: provider,
            connection: bridged,
            credentials: credentials,
            path: "dav/Movies/demo.mp4",
            size: size
        )
        let streamURL = try await server.start()
        defer { Task { await server.stop() } }

        var request = URLRequest(url: streamURL)
        request.setValue("bytes=100-299", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 206)
        #expect(data == payload.subdata(in: 100..<300))
    }

    @Test func authenticationAndNotFoundErrorsAreSanitized() async throws {
        let connection = WebDAVConnection(name: "NAS", host: "nas.local", port: 5005, rootPath: "dav", username: "viewer", useHTTPS: false)
        let authProvider = WebDAVProvider { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data("secret internal token 12345".utf8), response)
        }
        do {
            try await authProvider.testWebDAVConnection(connection, password: "wrong")
            Issue.record("Expected authenticationFailed")
        } catch let error as SMBError {
            #expect(error == .authenticationFailed)
            #expect(!error.localizedDescription.contains("12345"))
        }
    }

    @Test func propfindPreservesHashAndQuestionMarkFilenamesWithoutTruncation() async throws {
        let connection = WebDAVConnection(name: "NAS", host: "nas.local", port: 5244, rootPath: "dav/Movies", username: "viewer", useHTTPS: false)
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response>
            <D:href>/dav/Movies/Episode #1.mkv</D:href>
            <D:propstat>
              <D:prop><D:resourcetype/><D:getcontentlength>2048</D:getcontentlength></D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>http://nas.local:5244/dav/Movies/What? #2.mkv</D:href>
            <D:propstat>
              <D:prop><D:resourcetype/><D:getcontentlength>4096</D:getcontentlength></D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Movies/Percent%233%3F.srt</D:href>
            <D:propstat>
              <D:prop><D:resourcetype/><D:getcontentlength>128</D:getcontentlength></D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
        </D:multistatus>
        """
        let provider = WebDAVProvider { request in
            let response = HTTPURLResponse(url: try #require(request.url), statusCode: 207, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (Data(xml.utf8), response)
        }
        let items = try await provider.listWebDAVDirectory(connection, password: "pw", path: "")
        #expect(items.map(\.name) == ["Episode #1.mkv", "Percent#3?.srt", "What? #2.mkv"])
    }

    @Test func boundedStreamingPrevents200OKOOMAndSupportsDirectWebDAVStreamingServer() async throws {
        let connection = WebDAVConnection(name: "NAS", host: "nas.local", port: 5244, rootPath: "dav", username: "viewer", useHTTPS: false)
        let chunksYielded = LockedCounter()
        let provider = WebDAVProvider(
            transport: { request in
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return (Data(), response)
            },
            byteStreamTransport: { request in
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                let stream = AsyncThrowingStream<Data, any Error> { continuation in
                    let task = Task {
                        // Simulate a huge 200 OK response yielding 1024-byte chunks forever unless stopped.
                        for index in 0..<100_000 {
                            if Task.isCancelled { break }
                            chunksYielded.increment()
                            continuation.yield(Data(repeating: UInt8(index & 0xFF), count: 1024))
                            await Task.yield()
                        }
                        continuation.finish()
                    }
                    continuation.onTermination = { _ in task.cancel() }
                }
                return (stream, response)
            }
        )

        // Reading 1000..2500 stops immediately after 3 chunks (3072 bytes) instead of buffering 100MB.
        let slice = try await provider.readWebDAVFile(connection, password: "pw", path: "dav/huge.mkv", range: 1000..<2500)
        #expect(slice.count == 1500)
        #expect(chunksYielded.value < 50)

        // Seeking past maximumReadSize on a 200 OK server fails fast without buffering.
        await #expect(throws: SMBError.invalidResponse) {
            _ = try await provider.readWebDAVFile(
                connection,
                password: "pw",
                path: "dav/huge.mkv",
                range: (WebDAVProvider.maximumReadSize)..<(WebDAVProvider.maximumReadSize + 1024)
            )
        }

        // Direct WebDAV initializer on SMBStreamingServer (no asSMBConnection bridge).
        let server = SMBStreamingServer(
            provider: provider,
            connection: connection,
            password: "pw",
            path: "dav/huge.mkv",
            size: 4096
        )
        let streamURL = try await server.start()
        defer { Task { await server.stop() } }
        var req = URLRequest(url: streamURL)
        req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        let (data, resp) = try await URLSession.shared.data(for: req)
        #expect((resp as? HTTPURLResponse)?.statusCode == 206)
        #expect(data == Data(repeating: 0, count: 1024))
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
