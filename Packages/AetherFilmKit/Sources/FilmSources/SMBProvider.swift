import Foundation
@preconcurrency import Network
import FilmDomain
import AMSMB2

public typealias SMBShare = FilmDomain.SMBShare

public enum SMBError: Error, LocalizedError, Equatable, Sendable {
    case authenticationFailed, permissionDenied, notFound, timedOut, connectionFailed, invalidResponse
    case encryptedConnectionFailed, encryptedShareDiscoveryUnavailable
    case shareNotFound, localNetworkPermissionDenied, guestAccessDenied

    public var errorDescription: String? {
        switch self {
        case .authenticationFailed: "登录 NAS 失败，请检查用户名、密码和域。"
        case .permissionDenied: "没有权限访问这个 NAS 目录。"
        case .notFound: "NAS 文件或共享目录不存在。"
        case .timedOut: "NAS 响应超时，请检查网络后重试。"
        case .connectionFailed: "无法连接 NAS，请检查服务器和网络。"
        case .invalidResponse: "NAS 返回了无法读取的文件信息。"
        case .encryptedConnectionFailed: "无法建立加密 SMB 连接，请检查登录信息和网络，并确认 NAS 支持 SMB3 加密。"
        case .encryptedShareDiscoveryUnavailable: "加密连接请手动填写共享目录，暂不支持自动发现共享。"
        case .shareNotFound: "找不到该共享目录，请点击“自动发现共享目录”选择可用共享。"
        case .localNetworkPermissionDenied: "请在系统设置 > 隐私与安全性 > 本地网络中允许 AetherFilm 访问局域网。"
        case .guestAccessDenied: "该共享目录不允许访客访问，请输入 NAS 用户名和密码。"
        }
    }

    static func sanitized(_ error: any Error, authenticating: Bool = false, isGuest: Bool = false) -> any Error {
        if error is CancellationError { return CancellationError() }
        if let error = error as? SMBError { return error }
        if let error = error as? FilmError { return error }
        let value = error as NSError

        // Inspect internal protocol status tokens without ever exposing raw error strings.
        let tokenSource = Self.diagnosticTokenString(from: value)
        if tokenSource.contains("STATUS_BAD_NETWORK_NAME") {
            return SMBError.shareNotFound
        }
        if tokenSource.contains("STATUS_LOGON_FAILURE")
            || tokenSource.contains("STATUS_WRONG_PASSWORD")
            || tokenSource.contains("STATUS_NO_SUCH_USER")
            || tokenSource.contains("STATUS_ACCOUNT_")
            || tokenSource.contains("STATUS_PASSWORD_")
            || tokenSource.contains("Session setup failed") {
            return isGuest ? SMBError.guestAccessDenied : SMBError.authenticationFailed
        }
        if tokenSource.contains("STATUS_ACCESS_DENIED") {
            if authenticating {
                return isGuest ? SMBError.guestAccessDenied : SMBError.authenticationFailed
            }
            return SMBError.permissionDenied
        }

        if value.domain == NSPOSIXErrorDomain {
            switch value.code {
            case Int(EACCES), Int(EPERM):
                if authenticating {
                    return isGuest ? SMBError.guestAccessDenied : SMBError.authenticationFailed
                }
                return SMBError.permissionDenied
            case Int(ENOENT), Int(ENOTDIR):
                return SMBError.notFound
            case Int(ETIMEDOUT):
                return SMBError.timedOut
            default:
                break
            }
        }
        if value.domain == NSURLErrorDomain && value.code == NSURLErrorTimedOut { return SMBError.timedOut }
        // Raw protocol error descriptions can contain endpoint or credential details.
        return SMBError.connectionFailed
    }

    static func posixCode(from error: any Error) -> Int32? {
        let value = error as NSError
        if value.domain == NSPOSIXErrorDomain {
            return Int32(value.code)
        }
        if let underlying = value.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain {
            return Int32(underlying.code)
        }
        return nil
    }

    static func isRetryableTransportDrop(_ error: any Error) -> Bool {
        guard let code = posixCode(from: error) else { return false }
        return code == ENETRESET || code == EPIPE || code == ECONNRESET
    }

    static func needsReachabilityProbe(_ error: any Error) -> Bool {
        guard let code = posixCode(from: error) else { return false }
        return code == ECONNREFUSED || code == EHOSTUNREACH || code == ETIMEDOUT
    }

    private static func diagnosticTokenString(from error: NSError) -> String {
        var parts: [String] = []
        if let desc = error.userInfo[NSLocalizedDescriptionKey] as? String { parts.append(desc) }
        if let reason = error.userInfo[NSLocalizedFailureReasonErrorKey] as? String { parts.append(reason) }
        if let debug = error.userInfo[NSDebugDescriptionErrorKey] as? String { parts.append(debug) }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            if let desc = underlying.userInfo[NSLocalizedDescriptionKey] as? String { parts.append(desc) }
        }
        return parts.joined(separator: " ")
    }
}

public enum SMBReachabilityOutcome: Equatable, Sendable {
    case reachable
    case localNetworkDenied
    case unreachable
}

public struct SMBEntry: Equatable, Sendable {
    public let name: String
    public let isDirectory: Bool
    public let size: Int64?
    public let modifiedAt: Date?
    public init(name: String, isDirectory: Bool, size: Int64? = nil, modifiedAt: Date? = nil) {
        self.name = name; self.isDirectory = isDirectory; self.size = size; self.modifiedAt = modifiedAt
    }
}

/// The adapter exposes read-only operations; removing a library item cannot mutate a NAS.
public protocol SMBTransport: Sendable {
    func connect(share: String) async throws
    func listShares() async throws -> [SMBShare]
    func listDirectory(path: String) async throws -> [SMBEntry]
    func fileSize(path: String) async throws -> Int64
    func read(path: String, range: Range<Int64>) async throws -> Data
}

public actor SMBProvider: SMBFileProviding {
    public typealias TransportFactory = @Sendable (SMBConnection, SMBCredentials) throws -> any SMBTransport
    public typealias ReachabilityProbe = @Sendable (String, Int) async -> SMBReachabilityOutcome
    public typealias GuestShareEnumerator = @Sendable (String, Int) async throws -> [SMBShare]
    public static let maximumReadSize: Int64 = 16 * 1_024 * 1_024

    private enum SessionRole: Hashable, Sendable {
        case metadata
        case streaming
    }

    private struct SessionKey: Hashable, Sendable {
        let sourceID: UUID
        let role: SessionRole
    }

    private struct Session {
        let id: UUID
        let connection: SMBConnection
        let credentials: SMBCredentials
        let transport: any SMBTransport
        var lastUsed: UInt64

        func matches(_ connection: SMBConnection, _ credentials: SMBCredentials) -> Bool {
            self.connection == connection && self.credentials.username == credentials.username
                && self.credentials.domain == credentials.domain && self.credentials.password == credentials.password
        }
    }

    private let factory: TransportFactory
    private let reachabilityProbe: ReachabilityProbe?
    private let guestShareEnumerator: GuestShareEnumerator?
    private var sessions: [SessionKey: Session] = [:]
    private var usageCounter: UInt64 = 0

    public init(timeout: TimeInterval = 12) {
        factory = { connection, credentials in
            try AMSMB2Transport(connection: connection, credentials: credentials, timeout: timeout)
        }
        reachabilityProbe = { host, port in
            await Self.probeTCPReachability(host: host, port: port, timeoutSeconds: 1.5)
        }
        guestShareEnumerator = { host, port in
            try await SMB2GuestShareEnumerator.enumerate(host: host, port: port, timeout: min(max(timeout, 2), 6))
        }
    }

    public init(
        transportFactory: @escaping TransportFactory,
        reachabilityProbe: ReachabilityProbe? = nil,
        guestShareEnumerator: GuestShareEnumerator? = nil
    ) {
        self.factory = transportFactory
        self.reachabilityProbe = reachabilityProbe
        self.guestShareEnumerator = guestShareEnumerator
    }

    public func testConnection(_ connection: SMBConnection, credentials: SMBCredentials) async throws {
        let valid = try connection.validated()
        let path = try checkedPath(valid.rootPath, connection: valid)
        _ = try await listDirectory(valid, credentials: credentials, path: path)
    }

    public func listShares(_ connection: SMBConnection, credentials: SMBCredentials) async throws -> [SMBShare] {
        // AMSMB2's share enumeration creates its own unencrypted IPC connection.
        // Do not perform that operation when the user requires encrypted transport.
        guard !connection.requireEncryption else { throw SMBError.encryptedShareDiscoveryUnavailable }
        var endpoint = connection
        endpoint.share = "IPC$"
        endpoint = try endpoint.validated()
        try Task.checkCancellation()
        let isGuest = credentials.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && credentials.password.isEmpty
        let transport = try factory(endpoint, credentials)
        do {
            let shares = try await transport.listShares()
            try Task.checkCancellation()
            return shares.filter { !$0.name.isEmpty && !$0.name.hasSuffix("$") }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            if error is CancellationError { throw CancellationError() }
            // Stage 2: Guest IPC$ fallback over SMB 2.1 (0x0210) works around AMSMB2's SMB 3.1.1 guest signing bug.
            if isGuest, !endpoint.requireEncryption, let guestShareEnumerator {
                do {
                    let guestShares = try await guestShareEnumerator(endpoint.host, endpoint.port)
                    try Task.checkCancellation()
                    return guestShares.filter { !$0.name.isEmpty && !$0.name.hasSuffix("$") }
                        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                } catch let guestError as SMBError where guestError == .localNetworkPermissionDenied {
                    throw guestError
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Fall through to sanitized error classification below.
                }
            }
            throw await classifyError(error, connection: endpoint, authenticating: true, isGuest: isGuest)
        }
    }

    public func listDirectory(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> [MediaItem] {
        let valid = try connection.validated()
        let normalizedPath = try checkedPath(path, connection: valid)
        return try await perform(valid, credentials: credentials, role: .metadata, retryOnDrop: true) { transport in
            let entries = try await transport.listDirectory(path: normalizedPath)
            try Task.checkCancellation()
            return try MediaFormats.sorted(entries.map { entry in
                let entryPath = try SMBPath.joining(normalizedPath, entry.name)
                guard entry.size.map({ $0 >= 0 }) ?? true else { throw SMBError.invalidResponse }
                return MediaItem(name: entry.name, path: entryPath, sourceID: valid.id,
                                 isDirectory: entry.isDirectory, size: entry.size, modifiedAt: entry.modifiedAt)
            })
        }
    }

    public func fileSize(_ connection: SMBConnection, credentials: SMBCredentials, path: String) async throws -> Int64 {
        let valid = try connection.validated()
        let normalizedPath = try checkedPath(path, connection: valid)
        return try await perform(valid, credentials: credentials, role: .metadata, retryOnDrop: true) { transport in
            let size = try await transport.fileSize(path: normalizedPath)
            guard size >= 0 else { throw SMBError.invalidResponse }
            return size
        }
    }

    public func readFile(_ connection: SMBConnection, credentials: SMBCredentials, path: String, range: Range<Int64>) async throws -> Data {
        let valid = try connection.validated()
        let normalizedPath = try checkedPath(path, connection: valid)
        guard range.lowerBound >= 0, range.upperBound >= range.lowerBound,
              range.upperBound - range.lowerBound <= Self.maximumReadSize else { throw FilmError.invalidRange }
        if range.isEmpty { return Data() }
        return try await perform(valid, credentials: credentials, role: .streaming, retryOnDrop: true) { transport in
            let data = try await transport.read(path: normalizedPath, range: range)
            guard Int64(data.count) <= range.upperBound - range.lowerBound else { throw SMBError.invalidResponse }
            return data
        }
    }

    /// Eviction drops our ownership. In-flight callbacks keep their context alive until completion.
    public func forgetConnection(_ sourceID: UUID) {
        sessions.removeValue(forKey: SessionKey(sourceID: sourceID, role: .metadata))
        sessions.removeValue(forKey: SessionKey(sourceID: sourceID, role: .streaming))
    }

    public func close() { sessions.removeAll() }

    private func checkedPath(_ path: String, connection: SMBConnection) throws -> String {
        let valid = try connection.validated()
        let canonical = try SMBPath.normalized(path)
        guard try SMBPath.isWithin(canonical, root: valid.rootPath) else { throw FilmError.invalidPath }
        return canonical
    }

    private func acquireSession(
        for connection: SMBConnection,
        credentials: SMBCredentials,
        role: SessionRole
    ) throws -> Session {
        let key = SessionKey(sourceID: connection.id, role: role)
        // If any slot for this sourceID has mismatched connection/credentials, evict all slots for this sourceID.
        let otherRole: SessionRole = role == .metadata ? .streaming : .metadata
        let otherKey = SessionKey(sourceID: connection.id, role: otherRole)
        if let other = sessions[otherKey], !other.matches(connection, credentials) {
            sessions.removeValue(forKey: otherKey)
        }

        usageCounter &+= 1
        let session: Session
        if let existing = sessions[key], existing.matches(connection, credentials) {
            session = Session(
                id: existing.id,
                connection: existing.connection,
                credentials: existing.credentials,
                transport: existing.transport,
                lastUsed: usageCounter
            )
        } else {
            let transport = try factory(connection, credentials)
            session = Session(
                id: UUID(),
                connection: connection,
                credentials: credentials,
                transport: transport,
                lastUsed: usageCounter
            )
        }
        sessions[key] = session
        if sessions.count > 16, let oldest = sessions.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
            sessions.removeValue(forKey: oldest)
        }
        return session
    }

    private func perform<T: Sendable>(
        _ connection: SMBConnection,
        credentials: SMBCredentials,
        role: SessionRole,
        retryOnDrop: Bool,
        operation: @Sendable (any SMBTransport) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let key = SessionKey(sourceID: connection.id, role: role)
        let isGuest = credentials.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && credentials.password.isEmpty
        var attemptsRemaining = retryOnDrop ? 1 : 0

        while true {
            try Task.checkCancellation()
            let session = try acquireSession(for: connection, credentials: credentials, role: role)
            var connecting = true
            do {
                try await session.transport.connect(share: connection.share)
                connecting = false
                try Task.checkCancellation()
                let result = try await operation(session.transport)
                try Task.checkCancellation()
                return result
            } catch is CancellationError {
                // Only evict the slot if cancellation happened inside the active C/transport call for this slot;
                // sibling slot (e.g. metadata vs streaming) remains untouched.
                if sessions[key]?.id == session.id {
                    sessions.removeValue(forKey: key)
                }
                throw CancellationError()
            } catch {
                if sessions[key]?.id == session.id {
                    sessions.removeValue(forKey: key)
                }
                if attemptsRemaining > 0, !Task.isCancelled, SMBError.isRetryableTransportDrop(error) {
                    attemptsRemaining -= 1
                    continue
                }
                throw await classifyError(error, connection: connection, authenticating: connecting, isGuest: isGuest)
            }
        }
    }

    private func classifyError(
        _ error: any Error,
        connection: SMBConnection,
        authenticating: Bool,
        isGuest: Bool
    ) async -> any Error {
        if error is CancellationError { return CancellationError() }
        if let smbError = error as? SMBError { return smbError }
        if let filmError = error as? FilmError { return filmError }

        let sanitized = SMBError.sanitized(error, authenticating: authenticating, isGuest: isGuest)
        // If we already resolved a specific non-generic error (e.g. from NTSTATUS token), return it immediately.
        if let smbError = sanitized as? SMBError,
           smbError != .connectionFailed && smbError != .timedOut {
            return smbError
        }

        // Disambiguate ECONNREFUSED / EHOSTUNREACH / ETIMEDOUT via a bounded 1.5s NWConnection TCP probe.
        if SMBError.needsReachabilityProbe(error), let probe = reachabilityProbe {
            let outcome = await probe(connection.host, connection.port)
            switch outcome {
            case .localNetworkDenied:
                return SMBError.localNetworkPermissionDenied
            case .reachable:
                if SMBError.posixCode(from: error) == ECONNREFUSED {
                    // libsmb2 maps NT_STATUS_LOGON_FAILURE to POSIX ECONNREFUSED.
                    return isGuest ? SMBError.guestAccessDenied : SMBError.authenticationFailed
                }
                return sanitized
            case .unreachable:
                return SMBError.posixCode(from: error) == ETIMEDOUT ? SMBError.timedOut : SMBError.connectionFailed
            }
        }
        return sanitized
    }

    static func probeTCPReachability(host: String, port: Int, timeoutSeconds: TimeInterval = 1.5) async -> SMBReachabilityOutcome {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0, port <= 65535 else {
            return .unreachable
        }
        let queue = DispatchQueue(label: "com.aethernative.film.smb-reachability")
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        defer { conn.cancel() }

        return await withTaskGroup(of: SMBReachabilityOutcome.self) { group in
            group.addTask {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        let gate = ReachabilityGate(continuation)
                        conn.stateUpdateHandler = { state in
                            switch state {
                            case .ready:
                                gate.finish(.reachable)
                            case .waiting(let err):
                                if conn.currentPath?.unsatisfiedReason == .localNetworkDenied {
                                    gate.finish(.localNetworkDenied)
                                } else if case .posix(let code) = err, code == .ECONNREFUSED {
                                    gate.finish(.unreachable)
                                }
                            case .failed:
                                if conn.currentPath?.unsatisfiedReason == .localNetworkDenied {
                                    gate.finish(.localNetworkDenied)
                                } else {
                                    gate.finish(.unreachable)
                                }
                            case .cancelled:
                                gate.finish(.unreachable)
                            default:
                                break
                            }
                        }
                        conn.start(queue: queue)
                    }
                } onCancel: {
                    conn.cancel()
                }
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1_000)))
                return .unreachable
            }
            let first = await group.next() ?? .unreachable
            group.cancelAll()
            return first
        }
    }
}

private final class ReachabilityGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<SMBReachabilityOutcome, Never>?

    init(_ continuation: CheckedContinuation<SMBReachabilityOutcome, Never>) {
        self.continuation = continuation
    }

    func finish(_ outcome: SMBReachabilityOutcome) {
        let cont = lock.withLock { () -> CheckedContinuation<SMBReachabilityOutcome, Never>? in
            defer { self.continuation = nil }
            return self.continuation
        }
        cont?.resume(returning: outcome)
    }
}

private final class AMSMB2Transport: SMBTransport, @unchecked Sendable {
    private let manager: SMB2Manager
    private let requireEncryption: Bool
    private let isGuest: Bool
    private let lock = NSLock()
    private var connectedShare: String?

    init(connection: SMBConnection, credentials: SMBCredentials, timeout: TimeInterval) throws {
        guard let endpoint = connection.endpoint else {
            throw FilmError.invalidConnection
        }
        let trimmedUser = credentials.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGuest = trimmedUser.isEmpty && credentials.password.isEmpty
        guard let manager = SMB2Manager(url: endpoint, domain: credentials.domain,
                                        credential: URLCredential(user: trimmedUser.isEmpty ? "guest" : trimmedUser,
                                                                  password: credentials.password, persistence: .forSession)) else {
            throw FilmError.invalidConnection
        }
        manager.timeout = max(1, min(timeout.isFinite ? timeout : 12, 60))
        self.manager = manager
        self.requireEncryption = connection.requireEncryption
        self.isGuest = isGuest
    }

    func connect(share: String) async throws {
        if lock.withLock({ connectedShare == share }) { return }
        let _: Bool = try await SMBOperation.run { completion, _ in
            self.manager.connectShare(name: share, encrypted: self.requireEncryption) { error in
                if let error {
                    // Preserve raw POSIX/NSError for ECONNREFUSED/EHOSTUNREACH/ETIMEDOUT so SMBProvider
                    // can run the reachability probe and map STATUS_LOGON_FAILURE deterministically.
                    if self.requireEncryption {
                        let sanitized = SMBError.sanitized(error, authenticating: true, isGuest: self.isGuest)
                        if sanitized is SMBError {
                            completion(.failure(SMBError.encryptedConnectionFailed))
                            return
                        }
                    }
                    let sanitized = SMBError.sanitized(error, authenticating: true, isGuest: self.isGuest)
                    if let smbError = sanitized as? SMBError,
                       smbError != .connectionFailed && smbError != .timedOut {
                        completion(.failure(smbError))
                    } else if SMBError.needsReachabilityProbe(error) || SMBError.isRetryableTransportDrop(error) {
                        completion(.failure(error))
                    } else {
                        completion(.failure(sanitized))
                    }
                } else {
                    completion(.success(true))
                }
            }
        }
        lock.withLock { connectedShare = share }
    }

    func listShares() async throws -> [SMBShare] {
        try await SMBOperation.run { completion, _ in
            self.manager.listShares { result in
                completion(result.map { $0.map { SMBShare(name: $0.name, comment: $0.comment) } }
                    .mapError { error in
                        let sanitized = SMBError.sanitized(error, authenticating: true, isGuest: self.isGuest)
                        if let smbError = sanitized as? SMBError,
                           smbError != .connectionFailed && smbError != .timedOut {
                            return smbError
                        }
                        if SMBError.needsReachabilityProbe(error) {
                            return error
                        }
                        return sanitized
                    })
            }
        }
    }

    func listDirectory(path: String) async throws -> [SMBEntry] {
        try await SMBOperation.run { completion, _ in
            self.manager.contentsOfDirectory(atPath: path) { result in
                completion(result.flatMap { dictionaries in
                    Result {
                        try dictionaries.compactMap { values in
                            guard let name = values[.nameKey] as? String,
                                  let type = values[.fileResourceTypeKey] as? URLFileResourceType else { throw SMBError.invalidResponse }
                            // Symbolic links returned by the server are not exposed as navigable items.
                            guard type == .directory || type == .regular else { return nil }
                            return SMBEntry(name: name, isDirectory: type == .directory,
                                            size: Self.size(in: values), modifiedAt: values[.contentModificationDateKey] as? Date)
                        }
                    }
                }.mapError { Self.preserveRetryableOrSanitize($0) })
            }
        }
    }

    func fileSize(path: String) async throws -> Int64 {
        try await SMBOperation.run { completion, _ in
            self.manager.attributesOfItem(atPath: path) { result in
                completion(result.flatMap { values in
                    Result {
                        guard values[.fileResourceTypeKey] as? URLFileResourceType == .regular,
                              let size = Self.size(in: values), size >= 0 else { throw SMBError.invalidResponse }
                        return size
                    }
                }.mapError { Self.preserveRetryableOrSanitize($0) })
            }
        }
    }

    func read(path: String, range: Range<Int64>) async throws -> Data {
        try await SMBOperation.run { completion, isCancelled in
            self.manager.contents(atPath: path, range: range, progress: { _, _ in !isCancelled() }) { result in
                completion(result.mapError { Self.preserveRetryableOrSanitize($0) })
            }
        }
    }

    private static func preserveRetryableOrSanitize(_ error: any Error) -> any Error {
        if SMBError.isRetryableTransportDrop(error) || SMBError.needsReachabilityProbe(error) {
            return error
        }
        return SMBError.sanitized(error)
    }

    private static func size(in values: [URLResourceKey: any Sendable]) -> Int64? {
        if let value = values[.fileSizeKey] as? Int64 { return value }
        if let value = values[.fileSizeKey] as? Int { return Int64(value) }
        if let value = values[.fileSizeKey] as? NSNumber { return value.int64Value }
        return nil
    }
}

/// Cancellation resumes the caller once and signals progress callbacks without destroying active C contexts.
private final class SMBOperation<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?
    private var cancelled = false
    private var finished = false

    static func run(_ start: @escaping @Sendable (@escaping @Sendable (Result<Value, any Error>) -> Void,
                                                  @escaping @Sendable () -> Bool) -> Void) async throws -> Value {
        let operation = SMBOperation<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let shouldStart = operation.lock.withLock {
                    if operation.cancelled { return false }
                    operation.continuation = continuation
                    return true
                }
                guard shouldStart else { continuation.resume(throwing: CancellationError()); return }
                start({ operation.finish($0) }, { operation.lock.withLock { operation.cancelled } })
            }
        } onCancel: { operation.cancel() }
    }

    private func finish(_ result: Result<Value, any Error>) {
        let continuation = lock.withLock {
            guard !finished else { return Optional<CheckedContinuation<Value, any Error>>.none }
            finished = true
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(with: result)
    }

    private func cancel() {
        let continuation = lock.withLock {
            cancelled = true
            guard !finished else { return Optional<CheckedContinuation<Value, any Error>>.none }
            finished = true
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(throwing: CancellationError())
    }
}
