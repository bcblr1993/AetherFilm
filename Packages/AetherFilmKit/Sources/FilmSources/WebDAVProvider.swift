import Foundation
import FilmDomain

public actor WebDAVProvider: WebDAVFileProviding {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    public typealias ByteStreamTransport = @Sendable (URLRequest) async throws -> (AsyncThrowingStream<Data, any Error>, HTTPURLResponse)
    public static let maximumReadSize: Int64 = 16 * 1_048_576

    private let transport: Transport
    private let byteStreamTransport: ByteStreamTransport?

    public init(transport: Transport? = nil, byteStreamTransport: ByteStreamTransport? = nil) {
        if let transport {
            self.transport = transport
            self.byteStreamTransport = byteStreamTransport
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 15
            configuration.timeoutIntervalForResource = 30
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            let session = URLSession(configuration: configuration)
            self.transport = { request in
                do {
                    let (data, response) = try await session.data(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw SMBError.invalidResponse
                    }
                    return (data, http)
                } catch {
                    throw Self.mapURLSessionError(error)
                }
            }
            self.byteStreamTransport = byteStreamTransport ?? { request in
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw SMBError.invalidResponse
                    }
                    let stream = AsyncThrowingStream<Data, any Error> { continuation in
                        let task = Task {
                            do {
                                var chunk = Data()
                                chunk.reserveCapacity(64 * 1_024)
                                for try await byte in bytes {
                                    try Task.checkCancellation()
                                    chunk.append(byte)
                                    if chunk.count >= 64 * 1_024 {
                                        continuation.yield(chunk)
                                        chunk.removeAll(keepingCapacity: true)
                                    }
                                }
                                if !chunk.isEmpty {
                                    continuation.yield(chunk)
                                }
                                continuation.finish()
                            } catch {
                                continuation.finish(throwing: Self.mapURLSessionError(error))
                            }
                        }
                        continuation.onTermination = { _ in
                            task.cancel()
                        }
                    }
                    return (stream, http)
                } catch {
                    throw Self.mapURLSessionError(error)
                }
            }
        }
    }

    private static func mapURLSessionError(_ error: any Error) -> any Error {
        if error is CancellationError { return CancellationError() }
        if let smbError = error as? SMBError { return smbError }
        if let filmError = error as? FilmError { return filmError }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled:
                return CancellationError()
            case .timedOut:
                return SMBError.timedOut
            case .userAuthenticationRequired, .userCancelledAuthentication:
                return SMBError.authenticationFailed
            case .fileDoesNotExist:
                return SMBError.notFound
            default:
                return SMBError.connectionFailed
            }
        }
        return SMBError.connectionFailed
    }

    public func testWebDAVConnection(_ connection: WebDAVConnection, password: String) async throws {
        _ = try await listWebDAVDirectory(connection, password: password, path: connection.rootPath)
    }

    public func listWebDAVDirectory(_ connection: WebDAVConnection, password: String, path: String) async throws -> [MediaItem] {
        let valid = try connection.validated()
        let target = try targetPath(path, root: valid.rootPath)
        let url = try buildURL(for: valid, path: target, isDirectory: true)
        var request = authorizedRequest(url: url, method: "PROPFIND", username: valid.username, password: password)
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <D:propfind xmlns:D="DAV:">
          <D:prop>
            <D:resourcetype/>
            <D:getcontentlength/>
            <D:getlastmodified/>
            <D:displayname/>
          </D:prop>
        </D:propfind>
        """.utf8)

        let (data, response) = try await perform(request)
        try validateStatus(response.statusCode, allowed: [200, 207])
        let entries = try WebDAVMultistatusParser.parse(data: data)

        var items: [MediaItem] = []
        var seen = Set<String>()
        for entry in entries {
            guard entry.isSuccess else { continue }
            guard let entryPath = normalizedRelativePath(fromHref: entry.href) else { continue }
            if entryPath == target { continue }
            // Only direct children of `target`
            let parentPath: String
            let childName: String
            if let slash = entryPath.lastIndex(of: "/") {
                parentPath = String(entryPath[..<slash])
                childName = String(entryPath[entryPath.index(after: slash)...])
            } else {
                parentPath = ""
                childName = entryPath
            }
            guard parentPath == target,
                  !childName.isEmpty,
                  childName != ".",
                  childName != "..",
                  !childName.hasPrefix("."),
                  !childName.contains("\\"),
                  !childName.contains("\0") else {
                continue
            }
            let itemPath = try SMBPath.joining(target, childName)
            guard seen.insert(itemPath).inserted else { continue }
            let item = MediaItem(
                name: childName,
                path: itemPath,
                sourceID: valid.id,
                isDirectory: entry.isDirectory,
                size: entry.isDirectory ? nil : entry.contentLength,
                modifiedAt: entry.lastModified
            )
            if item.isDirectory || item.isVideo || item.isSubtitle {
                items.append(item)
            }
        }
        return MediaFormats.sorted(items)
    }

    public func webdavFileSize(_ connection: WebDAVConnection, password: String, path: String) async throws -> Int64 {
        let valid = try connection.validated()
        let target = try targetPath(path, root: valid.rootPath)
        guard !target.isEmpty else { throw FilmError.invalidPath }
        let url = try buildURL(for: valid, path: target, isDirectory: false)

        let headRequest = authorizedRequest(url: url, method: "HEAD", username: valid.username, password: password)
        let (_, headResponse) = try await perform(headRequest)
        if (200...299).contains(headResponse.statusCode),
           let lengthString = headResponse.value(forHTTPHeaderField: "Content-Length"),
           let size = Int64(lengthString.trimmingCharacters(in: .whitespacesAndNewlines)),
           size >= 0 {
            return size
        }
        if headResponse.statusCode == 401 || headResponse.statusCode == 403 || headResponse.statusCode == 404 {
            try validateStatus(headResponse.statusCode, allowed: [200])
        }

        // Fallback to Depth: 0 PROPFIND when server does not return Content-Length on HEAD
        var propfind = authorizedRequest(url: url, method: "PROPFIND", username: valid.username, password: password)
        propfind.setValue("0", forHTTPHeaderField: "Depth")
        propfind.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let (data, propResponse) = try await perform(propfind)
        try validateStatus(propResponse.statusCode, allowed: [200, 207])
        let entries = try WebDAVMultistatusParser.parse(data: data)
        guard let first = entries.first(where: { $0.isSuccess && !$0.isDirectory }),
              let size = first.contentLength, size >= 0 else {
            throw SMBError.invalidResponse
        }
        return size
    }

    public func readWebDAVFile(_ connection: WebDAVConnection, password: String, path: String, range: Range<Int64>) async throws -> Data {
        let valid = try connection.validated()
        let target = try targetPath(path, root: valid.rootPath)
        guard !target.isEmpty else { throw FilmError.invalidPath }
        let requestedCount = range.upperBound - range.lowerBound
        guard range.lowerBound >= 0, requestedCount > 0, requestedCount <= Self.maximumReadSize else {
            throw FilmError.invalidRange
        }
        let url = try buildURL(for: valid, path: target, isDirectory: false)
        var request = authorizedRequest(url: url, method: "GET", username: valid.username, password: password)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")

        if let byteStreamTransport {
            return try await readBoundedFromStream(request: request, range: range, streamTransport: byteStreamTransport)
        }

        let (data, response) = try await perform(request)
        if response.statusCode == 206 {
            guard !data.isEmpty, Int64(data.count) <= requestedCount else {
                throw SMBError.invalidResponse
            }
            return data
        } else if response.statusCode == 200 {
            guard range.upperBound <= Self.maximumReadSize else {
                throw SMBError.invalidResponse
            }
            let start = Int(range.lowerBound)
            guard start < data.count else { throw SMBError.invalidResponse }
            let end = min(data.count, Int(range.upperBound))
            return data.subdata(in: start..<end)
        } else {
            try validateStatus(response.statusCode, allowed: [200, 206])
            throw SMBError.invalidResponse
        }
    }

    private func readBoundedFromStream(
        request: URLRequest,
        range: Range<Int64>,
        streamTransport: ByteStreamTransport
    ) async throws -> Data {
        try Task.checkCancellation()
        let (stream, response) = try await streamTransport(request)
        let requestedCount = range.upperBound - range.lowerBound

        if response.statusCode == 206 {
            var buffer = Data()
            buffer.reserveCapacity(Int(min(requestedCount, 2 * 1_048_576)))
            for try await chunk in stream {
                try Task.checkCancellation()
                guard Int64(buffer.count) + Int64(chunk.count) <= requestedCount else {
                    throw SMBError.invalidResponse
                }
                buffer.append(chunk)
                if Int64(buffer.count) == requestedCount {
                    break
                }
            }
            guard !buffer.isEmpty else { throw SMBError.invalidResponse }
            return buffer
        } else if response.statusCode == 200 {
            // Prevent OOM when a server ignores Range on a multi-GB file:
            // never skip/read beyond maximumReadSize, and stop immediately once range.upperBound is reached.
            guard range.upperBound <= Self.maximumReadSize else {
                throw SMBError.invalidResponse
            }
            var buffer = Data()
            buffer.reserveCapacity(Int(min(requestedCount, 2 * 1_048_576)))
            var seen: Int64 = 0
            for try await chunk in stream {
                try Task.checkCancellation()
                let chunkStart = seen
                let chunkEnd = seen + Int64(chunk.count)
                seen = chunkEnd

                if chunkEnd > range.lowerBound && chunkStart < range.upperBound {
                    let sliceStart = Int(max(0, range.lowerBound - chunkStart))
                    let sliceEnd = Int(min(Int64(chunk.count), range.upperBound - chunkStart))
                    if sliceStart < sliceEnd {
                        buffer.append(chunk[chunk.index(chunk.startIndex, offsetBy: sliceStart)..<chunk.index(chunk.startIndex, offsetBy: sliceEnd)])
                    }
                }
                if seen >= range.upperBound {
                    break
                }
            }
            guard !buffer.isEmpty else { throw SMBError.invalidResponse }
            return buffer
        } else {
            try validateStatus(response.statusCode, allowed: [200, 206])
            throw SMBError.invalidResponse
        }
    }

    // MARK: - SMBFileProviding Bridge (for SMBStreamingServer)

    public func testConnection(_ connection: SMBConnection, credentials: SMBCredentials) async throws {
        try await testWebDAVConnection(WebDAVConnection.fromSMBBridge(connection), password: credentials.password)
    }

    public func listDirectory(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> [MediaItem] {
        try await listWebDAVDirectory(WebDAVConnection.fromSMBBridge(connection), password: credentials.password, path: path)
    }

    public func fileSize(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> Int64 {
        try await webdavFileSize(WebDAVConnection.fromSMBBridge(connection), password: credentials.password, path: path)
    }

    public func readFile(_ connection: SMBConnection, credentials: SMBCredentials, path: String, range: Range<Int64>) async throws -> Data {
        try await readWebDAVFile(WebDAVConnection.fromSMBBridge(connection), password: credentials.password, path: path, range: range)
    }

    // MARK: - Internal Helpers

    private func targetPath(_ path: String, root: String) throws -> String {
        let normalizedRoot = try SMBPath.normalized(root)
        let candidate = path.isEmpty ? normalizedRoot : try SMBPath.normalized(path)
        guard try SMBPath.isWithin(candidate, root: normalizedRoot) else {
            throw FilmError.invalidPath
        }
        return candidate
    }

    private func buildURL(for connection: WebDAVConnection, path: String, isDirectory: Bool) throws -> URL {
        var components = URLComponents()
        components.scheme = connection.useHTTPS ? "https" : "http"
        components.host = connection.host
        components.port = connection.port
        if path.isEmpty {
            components.percentEncodedPath = "/"
        } else {
            let encodedSegments = path
                .split(separator: "/", omittingEmptySubsequences: true)
                .map { segment in
                    String(segment).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/+;"))) ?? String(segment)
                }
                .joined(separator: "/")
            components.percentEncodedPath = "/" + encodedSegments + (isDirectory ? "/" : "")
        }
        guard let url = components.url else { throw FilmError.invalidConnection }
        return url
    }

    private func authorizedRequest(url: URL, method: String, username: String, password: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if !username.isEmpty || !password.isEmpty {
            let token = Data("\(username):\(password)".utf8).base64EncodedString()
            request.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        do {
            return try await transport(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as SMBError {
            throw error
        } catch let error as FilmError {
            throw error
        } catch {
            throw SMBError.connectionFailed
        }
    }

    private func validateStatus(_ statusCode: Int, allowed: Set<Int>) throws {
        if allowed.contains(statusCode) { return }
        switch statusCode {
        case 401, 403:
            throw SMBError.authenticationFailed
        case 404, 410:
            throw SMBError.notFound
        case 408, 504:
            throw SMBError.timedOut
        default:
            throw SMBError.invalidResponse
        }
    }

    private func normalizedRelativePath(fromHref href: String) -> String? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Extract path without letting URLComponents split unencoded '#' or '?' in filenames.
        let pathPortion: String
        if let schemeRange = trimmed.range(of: "://") {
            let afterScheme = trimmed[schemeRange.upperBound...]
            if let firstSlash = afterScheme.firstIndex(of: "/") {
                pathPortion = String(afterScheme[firstSlash...])
            } else {
                pathPortion = ""
            }
        } else {
            pathPortion = trimmed
        }

        let decoded = pathPortion.removingPercentEncoding ?? pathPortion
        return try? SMBPath.normalized(decoded)
    }
}

struct WebDAVResourceEntry: Sendable {
    var href: String = ""
    var isDirectory = false
    var contentLength: Int64?
    var lastModified: Date?
    var status: String = ""

    var isSuccess: Bool {
        status.isEmpty || status.contains(" 200 ") || status.hasSuffix(" 200")
    }
}

private final class WebDAVMultistatusParser: NSObject, XMLParserDelegate {
    private var entries: [WebDAVResourceEntry] = []
    private var currentEntry: WebDAVResourceEntry?
    private var currentPropstatIsDirectory = false
    private var currentPropstatLength: Int64?
    private var currentPropstatModified: Date?
    private var currentPropstatStatus = ""
    private var inPropstat = false
    private var currentText = ""

    static func parse(data: Data) throws -> [WebDAVResourceEntry] {
        let delegate = WebDAVMultistatusParser()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.delegate = delegate
        guard parser.parse() else {
            throw SMBError.invalidResponse
        }
        return delegate.entries
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = localName(of: elementName)
        currentText = ""
        switch local {
        case "response":
            currentEntry = WebDAVResourceEntry()
        case "propstat":
            inPropstat = true
            currentPropstatIsDirectory = false
            currentPropstatLength = nil
            currentPropstatModified = nil
            currentPropstatStatus = ""
        case "collection":
            if inPropstat {
                currentPropstatIsDirectory = true
            } else {
                currentEntry?.isDirectory = true
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = localName(of: elementName)
        let text = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch local {
        case "href":
            if currentEntry?.href.isEmpty == true {
                currentEntry?.href = text
            }
        case "getcontentlength":
            if let length = Int64(text), length >= 0 {
                if inPropstat { currentPropstatLength = length }
                else { currentEntry?.contentLength = length }
            }
        case "getlastmodified":
            let parsedDate = Self.parseHTTPDate(text)
            if inPropstat { currentPropstatModified = parsedDate }
            else { currentEntry?.lastModified = parsedDate }
        case "status":
            if inPropstat { currentPropstatStatus = text }
            else { currentEntry?.status = text }
        case "propstat":
            inPropstat = false
            let ok = currentPropstatStatus.isEmpty || currentPropstatStatus.contains(" 200 ") || currentPropstatStatus.hasSuffix(" 200")
            if ok {
                if currentPropstatIsDirectory { currentEntry?.isDirectory = true }
                if let length = currentPropstatLength { currentEntry?.contentLength = length }
                if let modified = currentPropstatModified { currentEntry?.lastModified = modified }
                currentEntry?.status = currentPropstatStatus
            } else if currentEntry?.status.isEmpty == true {
                currentEntry?.status = currentPropstatStatus
            }
        case "response":
            if let entry = currentEntry {
                entries.append(entry)
            }
            currentEntry = nil
        default:
            break
        }
        currentText = ""
    }

    private func localName(of name: String) -> String {
        if let colon = name.lastIndex(of: ":") {
            return String(name[name.index(after: colon)...]).lowercased()
        }
        return name.lowercased()
    }

    private static func parseHTTPDate(_ string: String) -> Date? {
        guard !string.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        for format in ["EEE, dd MMM yyyy HH:mm:ss zzz", "EEEE, dd-MMM-yy HH:mm:ss zzz", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: string) {
                return date
            }
        }
        return nil
    }
}
