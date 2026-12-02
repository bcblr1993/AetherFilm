import FilmDomain
import FilmSources
import Foundation

/// 非破坏性 NAS 连接测试结果，不包含任何凭据或密码。
struct NASConnectionTestResult: Sendable, Equatable {
    let latencyMilliseconds: Int
    let summary: String
    let discoveredShares: [SMBShare]
}

extension AppStore {
    /// 解析用户粘贴的 NAS 地址（支持 `smb://`、`cifs://`、`http(s)://`、`dav(s)://`、`\\host\share` 等格式）。
    static func parsePastedEndpoint(
        _ raw: String,
        defaultProtocol: NASProtocolKind = .smb
    ) -> ParsedNASEndpoint? {
        ParsedNASEndpoint.parse(raw, defaultProtocol: defaultProtocol)
    }

    /// 自动发现 SMB 共享列表（包含共享备注），用于向导主界面展示。
    func discoverSMBShareDetails(
        _ draft: SMBConnectionDraft,
        existingID: UUID? = nil
    ) async throws -> [SMBShare] {
        let effectivePassword = resolvedSMBPassword(draft: draft, existingID: existingID)
        return try await Self.discoverSMBShareDetails(
            draft: draft,
            effectivePassword: effectivePassword,
            provider: smb
        )
    }

    /// 非破坏性测试 SMB 连接：仅验证网络可达性、认证及共享目录列表，不保存配置也不写入钥匙串。
    func testSMBConnection(
        _ draft: SMBConnectionDraft,
        existingID: UUID? = nil
    ) async throws -> NASConnectionTestResult {
        let effectivePassword = resolvedSMBPassword(draft: draft, existingID: existingID)
        return try await Self.testSMBConnection(
            draft: draft,
            effectivePassword: effectivePassword,
            provider: smb
        )
    }

    /// 非破坏性测试 WebDAV 连接：验证协议、端口、认证与目录列表，不保存配置也不写入钥匙串。
    func testWebDAVConnection(
        _ draft: WebDAVConnectionDraft,
        existingID: UUID? = nil
    ) async throws -> NASConnectionTestResult {
        let effectivePassword = resolvedWebDAVPassword(draft: draft, existingID: existingID)
        return try await Self.testWebDAVConnection(
            draft: draft,
            effectivePassword: effectivePassword,
            provider: webdav
        )
    }

    // MARK: - Internal Helpers

    private func resolvedSMBPassword(draft: SMBConnectionDraft, existingID: UUID?) -> String {
        guard draft.password.isEmpty,
              let existingID,
              let existing = snapshot.connections.first(where: { $0.id == existingID }) else {
            return draft.password
        }
        return (try? credentials(for: existing).password) ?? ""
    }

    private func resolvedWebDAVPassword(draft: WebDAVConnectionDraft, existingID: UUID?) -> String {
        guard draft.password.isEmpty,
              let existingID,
              let existing = snapshot.webdavConnections.first(where: { $0.id == existingID }) else {
            return draft.password
        }
        return (try? credentials(for: existing.asSMBConnection).password) ?? ""
    }

    static func discoverSMBShareDetails(
        draft: SMBConnectionDraft,
        effectivePassword: String,
        provider: any SMBFileProviding
    ) async throws -> [SMBShare] {
        guard let port = draft.portNumber else { throw FilmError.invalidConnection }
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw FilmError.invalidConnection }
        let trimmedShare = draft.share.trimmingCharacters(in: .whitespacesAndNewlines)
        let probe = SMBConnection(
            name: host,
            host: host,
            port: Int(port),
            share: trimmedShare.isEmpty ? "IPC$" : trimmedShare,
            rootPath: "",
            username: draft.username.trimmingCharacters(in: .whitespacesAndNewlines),
            domain: draft.domain.trimmingCharacters(in: .whitespacesAndNewlines),
            requireEncryption: draft.requireEncryption
        )
        let creds = SMBCredentials(
            username: probe.username,
            password: effectivePassword,
            domain: probe.domain
        )
        return try await provider.listShares(probe, credentials: creds)
    }

    static func testSMBConnection(
        draft: SMBConnectionDraft,
        effectivePassword: String,
        provider: any SMBFileProviding
    ) async throws -> NASConnectionTestResult {
        guard let port = draft.portNumber else { throw FilmError.invalidConnection }
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw FilmError.invalidConnection }

        let trimmedShare = draft.share.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDomain = draft.domain.trimmingCharacters(in: .whitespacesAndNewlines)
        let creds = SMBCredentials(
            username: trimmedUser,
            password: effectivePassword,
            domain: trimmedDomain
        )

        let clock = ContinuousClock()
        let start = clock.now

        if !trimmedShare.isEmpty {
            let normalizedRoot = try SMBPath.normalized(draft.directory)
            let connection = try SMBConnection(
                name: host,
                host: host,
                port: Int(port),
                share: trimmedShare,
                rootPath: normalizedRoot,
                username: trimmedUser,
                domain: trimmedDomain,
                requireEncryption: draft.requireEncryption
            ).validated()
            let entries = try await provider.listDirectory(
                connection,
                credentials: creds,
                path: connection.rootPath
            )
            try Task.checkCancellation()
            let latencyMs = elapsedMilliseconds(since: start, on: clock)
            return NASConnectionTestResult(
                latencyMilliseconds: latencyMs,
                summary: "连接正常 · \(latencyMs) ms · 读取到 \(entries.count) 个项目",
                discoveredShares: []
            )
        } else {
            let probe = SMBConnection(
                name: host,
                host: host,
                port: Int(port),
                share: "IPC$",
                rootPath: "",
                username: trimmedUser,
                domain: trimmedDomain,
                requireEncryption: draft.requireEncryption
            )
            let shares = try await provider.listShares(probe, credentials: creds)
            try Task.checkCancellation()
            let latencyMs = elapsedMilliseconds(since: start, on: clock)
            let summary: String
            if shares.isEmpty {
                summary = "服务器可达 · \(latencyMs) ms · 未返回共享列表，请手动填写共享名称"
            } else {
                summary = "连接正常 · \(latencyMs) ms · 发现 \(shares.count) 个共享目录"
            }
            return NASConnectionTestResult(
                latencyMilliseconds: latencyMs,
                summary: summary,
                discoveredShares: shares
            )
        }
    }

    static func testWebDAVConnection(
        draft: WebDAVConnectionDraft,
        effectivePassword: String,
        provider: any WebDAVFileProviding
    ) async throws -> NASConnectionTestResult {
        guard let port = draft.portNumber else { throw FilmError.invalidConnection }
        let host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { throw FilmError.invalidConnection }

        let normalizedRoot = try SMBPath.normalized(draft.directory)
        let trimmedUser = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let connection = try WebDAVConnection(
            name: host,
            host: host,
            port: Int(port),
            rootPath: normalizedRoot,
            username: trimmedUser,
            useHTTPS: draft.useHTTPS
        ).validated()

        let clock = ContinuousClock()
        let start = clock.now
        let entries = try await provider.listWebDAVDirectory(
            connection,
            password: effectivePassword,
            path: connection.rootPath
        )
        try Task.checkCancellation()
        let latencyMs = elapsedMilliseconds(since: start, on: clock)
        return NASConnectionTestResult(
            latencyMilliseconds: latencyMs,
            summary: "连接正常 · \(latencyMs) ms · 读取到 \(entries.count) 个项目",
            discoveredShares: []
        )
    }

    private static func elapsedMilliseconds(
        since start: ContinuousClock.Instant,
        on clock: ContinuousClock
    ) -> Int {
        let elapsed = start.duration(to: clock.now)
        let secondsPart = elapsed.components.seconds * 1_000
        let millisPart = elapsed.components.attoseconds / 1_000_000_000_000_000
        return max(1, Int(secondsPart + millisPart))
    }
}
