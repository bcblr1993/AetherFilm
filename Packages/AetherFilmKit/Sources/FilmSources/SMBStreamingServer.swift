import Foundation
@preconcurrency import Network
import FilmDomain

/// Bridges authenticated NAS byte-range reads to a private loopback HTTP Range stream understood by both playback backends.
public actor SMBStreamingServer {
    public static let initialChunkSize: Int64 = 256 * 1_024
    public static let sustainedChunkSize: Int64 = 2 * 1_024 * 1_024

    private let reader: any ByteRangeReadable
    private let size: Int64
    private let queue = DispatchQueue(label: "com.aethernative.film.smb-stream")
    private let route: String
    private let mimeType: String
    private var listener: NWListener?
    private var startTask: Task<URL, any Error>?
    private var sessions: [UUID: (NWConnection, Task<Void, Never>)] = [:]
    private var generation = UUID()
    private var sourceReadFailure: SMBError?
    private let readFailureObserver: (@Sendable (SMBError) -> Void)?
#if DEBUG
    private let debugRecorder = SMBStreamTraceRecorder()
    private var debugRequests: [UUID: SMBStreamTraceRequest] = [:]

    /// Enable once before playback; the origin can share a test's monotonic timeline.
    public func debugEnableTrace(origin: ContinuousClock.Instant = .now, capacity: Int = 1_024) {
        debugRecorder.enable(origin: origin, capacity: capacity)
    }

    /// A bounded numeric snapshot; nil until explicitly enabled. Encoding occurs outside the recorder lock.
    public func debugTraceData() -> Data? { debugRecorder.data() }
#endif

    /// A real source read failure remains set until retry creates a new stream.
    public func readFailure() -> SMBError? { sourceReadFailure }

    private func recordReadFailure(_ error: SMBError, requestID: UUID, generation: UUID) {
        guard !Task.isCancelled, sourceReadFailure == nil, self.generation == generation,
              listener != nil, let (client, task) = sessions[requestID], !task.isCancelled else { return }
        switch client.state {
        case .failed, .cancelled: return
        default: break
        }
        // Publish on the service actor before the failing HTTP response closes.
        sourceReadFailure = error
#if DEBUG
        debugRequests[requestID]?.record(.sourceReadFailure)
#endif
        readFailureObserver?(error)
    }

    public init(
        reader: any ByteRangeReadable,
        path: String,
        size: Int64,
        onReadFailure: (@Sendable (SMBError) -> Void)? = nil
    ) {
        self.readFailureObserver = onReadFailure
        self.reader = reader
        self.size = size
        let fileExtension = (path as NSString).pathExtension.lowercased()
        let safeExtension = fileExtension.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        route = "/" + UUID().uuidString + (safeExtension.isEmpty ? "" : "." + safeExtension)
        mimeType = Self.contentType(for: fileExtension)
    }

    public init(
        provider: any SMBFileProviding,
        connection: SMBConnection,
        credentials: SMBCredentials,
        path: String,
        size: Int64,
        onReadFailure: (@Sendable (SMBError) -> Void)? = nil
    ) {
        self.init(
            reader: SMBByteRangeReader(provider: provider, connection: connection, credentials: credentials, path: path),
            path: path,
            size: size,
            onReadFailure: onReadFailure
        )
    }

    public init(
        provider: any WebDAVFileProviding,
        connection: WebDAVConnection,
        password: String,
        path: String,
        size: Int64,
        onReadFailure: (@Sendable (SMBError) -> Void)? = nil
    ) {
        self.init(
            reader: WebDAVByteRangeReader(provider: provider, connection: connection, password: password, path: path),
            path: path,
            size: size,
            onReadFailure: onReadFailure
        )
    }

    deinit {
#if DEBUG
        debugRecorder.record(.serverDeinit)
#endif
        listener?.cancel()
        startTask?.cancel()
        for (connection, task) in sessions.values {
            task.cancel()
            connection.cancel()
        }
    }

    public func start() async throws -> URL {
        if let sourceReadFailure { throw sourceReadFailure }
        if let startTask { return try await startTask.value }
        guard size >= 0 else { throw FilmError.invalidRange }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters, on: .any)
        let generation = self.generation
        self.listener = listener
#if DEBUG
        let debugRecorder = self.debugRecorder
        listener.newConnectionHandler = { [weak self] connection in
            SMBStreamTraceScope.$request.withValue(debugRecorder.beginRequest()) {
                _ = Task<Void, Never> { await self?.accept(connection, generation: generation) }
            }
        }
#else
        listener.newConnectionHandler = { [weak self] connection in
            Task { await self?.accept(connection, generation: generation) }
        }
#endif
        let queue = self.queue, route = self.route
        let task = Task<URL, any Error> {
            try await withSMBDeadline(seconds: 5) {
                try await SMBNetworkWait.run(cancel: { listener.cancel() }) { completion in
                    listener.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            guard let port = listener.port,
                                  let url = URL(string: "http://127.0.0.1:\(port.rawValue)\(route)") else {
                                completion(.failure(SMBError.connectionFailed)); return
                            }
                            completion(.success(url))
                        case .failed: completion(.failure(SMBError.connectionFailed))
                        case .cancelled: completion(.failure(CancellationError()))
                        default: break
                        }
                    }
                    listener.start(queue: queue)
                }
            }
        }
        startTask = task
        do {
            return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            listener.cancel()
            if self.generation == generation { self.listener = nil; startTask = nil }
            throw error
        }
    }

    public func stop() async {
#if DEBUG
        debugRecorder.record(.stop, count: Int64(sessions.count))
        for request in debugRequests.values { request.record(.cancelRequested) }
        debugRequests.removeAll()
#endif
        generation = UUID()
        listener?.cancel(); listener = nil
        startTask?.cancel(); startTask = nil
        let active = Array(sessions.values)
        sessions.removeAll()
        for (connection, task) in active { task.cancel(); connection.cancel() }
        for (_, task) in active { await task.value }
#if DEBUG
        debugRecorder.record(.stopComplete)
#endif
    }

    private func accept(_ client: NWConnection, generation: UUID) {
        guard sourceReadFailure == nil, generation == self.generation, listener != nil, sessions.count < 8 else {
#if DEBUG
            SMBStreamTraceScope.request?.record(.requestRejected)
#endif
            client.cancel(); return
        }
        let id = UUID()
#if DEBUG
        let debugRequest = SMBStreamTraceScope.request
        debugRequest?.record(.requestAccepted)
        debugRequests[id] = debugRequest
#endif
        client.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
#if DEBUG
                if case .failed = state { debugRequest?.record(.connectionFailed) }
                else { debugRequest?.record(.connectionCancelled) }
#endif
                Task { await self?.cancelSession(id) }
            default: break
            }
        }
        client.start(queue: queue)
        let reader = self.reader
        let size = self.size, route = self.route, mimeType = self.mimeType
        let task = Task { [weak self] in
            await Self.serve(client, reader: reader, size: size, route: route, mimeType: mimeType,
                             onConsumerClosed: { [weak self] in Task { await self?.cancelSession(id) } },
                             onReadFailure: { [weak self] error in
                                 await self?.recordReadFailure(error, requestID: id, generation: generation)
                             })
#if DEBUG
            SMBStreamTraceScope.request?.record(.requestFinished)
#endif
            client.cancel()
            await self?.finished(id)
        }
        sessions[id] = (client, task)
    }

    private func finished(_ id: UUID) {
        sessions.removeValue(forKey: id)
#if DEBUG
        debugRequests.removeValue(forKey: id)
#endif
    }

    private func cancelSession(_ id: UUID) {
        guard let (client, task) = sessions.removeValue(forKey: id) else { return }
#if DEBUG
        debugRequests.removeValue(forKey: id)?.record(.cancelRequested)
#endif
        task.cancel()
        client.cancel()
    }

    private nonisolated static func serve(_ client: NWConnection, reader: any ByteRangeReadable,
                                         size: Int64, route: String, mimeType: String,
                                         onConsumerClosed: @escaping @Sendable () -> Void,
                                         onReadFailure: @escaping @Sendable (SMBError) async -> Void) async {
#if DEBUG
        let debugRequest = SMBStreamTraceScope.request
#endif
        var headersSent = false
        do {
            let request: SMBHTTPRequest
            let clientClosedWrite: Bool
            do {
                let (headerData, closedWrite) = try await client.readHTTPHeader()
                request = try SMBHTTPRequest(data: headerData)
                clientClosedWrite = closedWrite
            } catch {
                try await client.sendHTTP(SMBHTTPResponse(status: 400, length: 0).data)
                try? await client.closeOutboundHTTP()
                return
            }
            guard request.target == route else {
                try await client.sendHTTP(SMBHTTPResponse(status: 404, length: 0).data)
                try? await client.closeOutboundHTTP()
                return
            }
            guard request.method == "GET" || request.method == "HEAD" else {
                try await client.sendHTTP(SMBHTTPResponse(status: 405, length: 0, extraHeaders: ["Allow": "GET, HEAD"]).data)
                try? await client.closeOutboundHTTP()
                return
            }
            // RFC 9112 § 9.6: a client write half-close does not abandon the response.
            // Only transport errors cancel consumption; stop/deinit and write failures also release reads.
            if clientClosedWrite {
#if DEBUG
                debugRequest?.record(.consumerWriteEOF)
#endif
            } else {
                client.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, complete, error in
#if DEBUG
                    if error != nil { debugRequest?.record(.consumerTransportError) }
                    else if complete { debugRequest?.record(.consumerWriteEOF) }
#endif
                    if error != nil { onConsumerClosed() }
                }
            }
            // HTTP Range is defined for GET. HEAD describes the complete representation.
            let rangeHeader = request.method == "GET" ? request.range : nil
            if size == 0 && rangeHeader == nil {
                try await client.sendHTTP(SMBHTTPResponse(status: 200, length: 0, contentType: mimeType).data)
                try? await client.closeOutboundHTTP()
                return
            }
            let range: ByteRange
            do { range = try ByteRange(header: rangeHeader, size: size) }
            catch {
                try await client.sendHTTP(SMBHTTPResponse(status: 416, length: 0,
                                                         extraHeaders: ["Content-Range": "bytes */\(size)"]).data)
                try? await client.closeOutboundHTTP()
                return
            }
#if DEBUG
            debugRequest?.record(.rangeReceived, offset: range.lowerBound, count: range.length)
#endif
            var extraHeaders: [String: String] = [:]
            if rangeHeader != nil { extraHeaders["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(size)" }
            let response = SMBHTTPResponse(status: rangeHeader == nil ? 200 : 206, length: range.length,
                                           contentType: mimeType, extraHeaders: extraHeaders)
            try await client.sendHTTP(response.data)
            headersSent = true
#if DEBUG
            debugRequest?.record(.headersSent, offset: range.lowerBound, count: range.length, httpStatus: response.status)
#endif
            guard request.method == "GET" else {
                try? await client.closeOutboundHTTP()
                return
            }
            var offset = range.lowerBound
            let end = range.upperBound + 1
            var isFirstChunk = true
            var prefetched: (offset: Int64, task: Task<Data, any Error>)?
            defer { prefetched?.task.cancel() }

            @Sendable func readBoundedChunk(start: Int64, limit: Int64) async throws -> Data {
#if DEBUG
                debugRequest?.record(.readerSubmit, offset: start, count: limit - start)
#endif
                do {
                    let chunk = try await reader.read(range: start..<limit)
#if DEBUG
                    debugRequest?.record(.readerComplete, offset: start, count: Int64(chunk.count))
#endif
                    guard !chunk.isEmpty, Int64(chunk.count) <= limit - start else {
                        throw SMBError.invalidResponse
                    }
                    return chunk
                } catch {
#if DEBUG
                    debugRequest?.record(Task.isCancelled || error is CancellationError ? .readerCancelled : .readerFailed,
                                         offset: start, count: limit - start)
#endif
                    throw error
                }
            }

            while offset < end {
                try Task.checkCancellation()
                let targetChunkSize = isFirstChunk ? Self.initialChunkSize : Self.sustainedChunkSize
                let chunkEnd = offset + min(targetChunkSize, end - offset)

                let data: Data
                do {
                    if let pending = prefetched, pending.offset == offset {
                        prefetched = nil
                        data = try await withTaskCancellationHandler {
                            try await pending.task.value
                        } onCancel: {
                            pending.task.cancel()
                        }
                    } else {
                        if let stale = prefetched {
                            prefetched = nil
                            stale.task.cancel()
                            _ = await stale.task.result
                        }
                        data = try await readBoundedChunk(start: offset, limit: chunkEnd)
                    }
                } catch {
                    if !Task.isCancelled, !(error is CancellationError) {
                        let failure = SMBError.sanitized(error) as? SMBError ?? .invalidResponse
                        await onReadFailure(failure)
                    }
                    throw error
                }

                isFirstChunk = false
                let nextOffset = offset + Int64(data.count)

                // Pipeline 1-chunk async read-ahead while draining the current chunk over loopback TCP.
                if nextOffset < end, !Task.isCancelled {
                    let nextChunkEnd = nextOffset + min(Self.sustainedChunkSize, end - nextOffset)
                    let prefetchTask = Task<Data, any Error> {
                        try await readBoundedChunk(start: nextOffset, limit: nextChunkEnd)
                    }
                    prefetched = (offset: nextOffset, task: prefetchTask)
                }

                do {
                    try await client.sendHTTP(data)
                } catch {
                    if let pending = prefetched {
                        prefetched = nil
                        pending.task.cancel()
                        _ = await pending.task.result
                    }
                    throw error
                }
#if DEBUG
                debugRequest?.record(.chunkSendComplete, offset: offset, count: Int64(data.count))
#endif
                offset = nextOffset
            }
            try? await client.closeOutboundHTTP()
        } catch {
            if !headersSent, !Task.isCancelled {
                try? await client.sendHTTP(SMBHTTPResponse(status: 502, length: 0).data)
            }
            if !Task.isCancelled {
                try? await client.closeOutboundHTTP()
            }
        }
    }

    private nonisolated static func contentType(for fileExtension: String) -> String {
        switch fileExtension {
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "mkv": "video/x-matroska"
        case "webm": "video/webm"
        case "ts", "m2ts": "video/mp2t"
        case "avi": "video/x-msvideo"
        default: "application/octet-stream"
        }
    }
}

struct SMBHTTPRequest: Equatable, Sendable {
    let method: String
    let target: String
    let range: String?

    init(data: Data) throws {
        guard data.count <= 16 * 1_024, let header = String(data: data, encoding: .utf8),
              header.hasSuffix("\r\n\r\n") else { throw SMBError.invalidResponse }
        let lines = header.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3, requestLine[2] == "HTTP/1.1" || requestLine[2] == "HTTP/1.0",
              requestLine[1].hasPrefix("/"), !requestLine[0].isEmpty else { throw SMBError.invalidResponse }
        method = String(requestLine[0]); target = String(requestLine[1])
        var range: String?
        for line in lines.dropFirst() where !line.isEmpty {
            guard !line.hasPrefix(" "), !line.hasPrefix("\t"), let separator = line.firstIndex(of: ":") else {
                throw SMBError.invalidResponse
            }
            let key = line[..<separator].lowercased()
            let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            if key == "range" {
                guard range == nil else { throw FilmError.invalidRange }
                range = value
            }
        }
        self.range = range
    }
}

struct SMBHTTPResponse: Sendable {
    let status: Int
    let length: Int64
    var contentType: String = "application/octet-stream"
    var extraHeaders: [String: String] = [:]

    var data: Data {
        let phrase: String
        switch status {
        case 200: phrase = "OK"
        case 206: phrase = "Partial Content"
        case 400: phrase = "Bad Request"
        case 404: phrase = "Not Found"
        case 405: phrase = "Method Not Allowed"
        case 416: phrase = "Range Not Satisfiable"
        default: phrase = "Bad Gateway"
        }
        var headers = ["Content-Length": String(length), "Content-Type": contentType,
                       "Accept-Ranges": "bytes", "Connection": "close", "Cache-Control": "no-store"]
        headers.merge(extraHeaders) { _, new in new }
        let text = "HTTP/1.1 \(status) \(phrase)\r\n" + headers.sorted(by: { $0.key < $1.key })
            .map { "\($0.key): \($0.value)\r\n" }.joined() + "\r\n"
        return Data(text.utf8)
    }
}

private struct SMBHeaderChunk: Sendable {
    let data: Data
    let complete: Bool
}

private extension NWConnection {
    func readHTTPHeader() async throws -> (Data, Bool) {
        try await withSMBDeadline(seconds: 10) {
            var accumulated = Data()
            var sawComplete = false
            let terminator = Data("\r\n\r\n".utf8)
            while accumulated.count <= 16 * 1_024 {
                let chunk: SMBHeaderChunk = try await SMBNetworkWait.run(cancel: { self.cancel() }) { completion in
                    self.receive(minimumIncompleteLength: 1, maximumLength: 4 * 1_024) { data, _, complete, error in
                        if error != nil { completion(.failure(SMBError.connectionFailed)) }
                        else if let data, !data.isEmpty { completion(.success(SMBHeaderChunk(data: data, complete: complete))) }
                        else if complete { completion(.failure(SMBError.connectionFailed)) }
                        else { completion(.success(SMBHeaderChunk(data: Data(), complete: complete))) }
                    }
                }
                accumulated.append(chunk.data)
                if chunk.complete { sawComplete = true }
                if let range = accumulated.range(of: terminator) {
                    return (accumulated.subdata(in: 0..<range.upperBound), sawComplete)
                }
                if sawComplete {
                    throw SMBError.connectionFailed
                }
            }
            throw SMBError.invalidResponse
        }
    }

    func sendHTTP(_ data: Data) async throws {
#if DEBUG
        let debugRequest = SMBStreamTraceScope.request
        let byteCount = Int64(data.count)
#endif
        let _: Bool = try await withSMBDeadline(seconds: 15) {
            try await SMBNetworkWait.run(cancel: { self.cancel() }) { completion in
                self.send(content: data, completion: .contentProcessed { error in
#if DEBUG
                    debugRequest?.record(error == nil ? .sendCallbackComplete : .sendCallbackFailed, count: byteCount)
#endif
                    if error != nil { completion(.failure(SMBError.connectionFailed)) }
                    else { completion(.success(true)) }
                })
            }
        }
    }

    func closeOutboundHTTP() async throws {
        let _: Bool = try await withSMBDeadline(seconds: 5) {
            try await SMBNetworkWait.run(cancel: { self.cancel() }) { completion in
                self.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
                    if error != nil { completion(.failure(SMBError.connectionFailed)) }
                    else { completion(.success(true)) }
                })
            }
        }
    }
}

private func withSMBDeadline<Value: Sendable>(seconds: Int, operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask { try await operation() }
        group.addTask { try await Task.sleep(for: .seconds(seconds)); throw SMBError.timedOut }
        defer { group.cancelAll() }
        guard let value = try await group.next() else { throw CancellationError() }
        return value
    }
}

private final class SMBNetworkWait<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?
    private var cancelled = false
    private var finished = false

    static func run(cancel: @escaping @Sendable () -> Void,
                    start: @escaping @Sendable (@escaping @Sendable (Result<Value, any Error>) -> Void) -> Void) async throws -> Value {
        let wait = SMBNetworkWait<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldStart = wait.lock.withLock {
                    guard !wait.cancelled else { return false }
                    wait.continuation = continuation
                    return true
                }
                guard shouldStart else { continuation.resume(throwing: CancellationError()); return }
                start { _ = wait.finish($0) }
            }
        } onCancel: {
            wait.lock.withLock { wait.cancelled = true }
            if wait.finish(.failure(CancellationError())) {
                cancel()
            }
        }
    }

    @discardableResult
    private func finish(_ result: Result<Value, any Error>) -> Bool {
        let continuation = lock.withLock {
            guard !finished else { return Optional<CheckedContinuation<Value, any Error>>.none }
            finished = true
            defer { self.continuation = nil }
            return self.continuation
        }
        guard let continuation else { return false }
        continuation.resume(with: result)
        return true
    }
}
