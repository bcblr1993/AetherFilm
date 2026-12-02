import FilmDomain
import FilmSources
import SwiftUI

/// Ephemeral form input. The password is handed to the app store and never persisted by the view.
struct SMBConnectionDraft: Sendable {
    var name = ""
    var host = ""
    var share = ""
    var username = ""
    var password = ""
    var port = "445"
    var directory = ""
    var domain = ""
    var requireEncryption = false

    init(name: String = "", host: String = "", share: String = "", username: String = "",
         password: String = "", port: String = "445", directory: String = "",
         domain: String = "", requireEncryption: Bool = false) {
        self.name = name
        self.host = host
        self.share = share
        self.username = username
        self.password = password
        self.port = port
        self.directory = directory
        self.domain = domain
        self.requireEncryption = requireEncryption
    }

    init(connection: SMBConnection) {
        self.name = connection.name
        self.host = connection.host
        self.share = connection.share
        self.username = connection.username
        self.password = ""
        self.port = String(connection.port)
        self.directory = connection.rootPath
        self.domain = connection.domain
        self.requireEncryption = connection.requireEncryption
    }

    var isValid: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && portNumber != nil
    }

    var canDiscoverShares: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && portNumber != nil
    }

    var portNumber: UInt16? {
        guard let value = UInt16(port.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 else { return nil }
        return value
    }
}

private enum NASAuthMode: String, CaseIterable, Identifiable {
    case account
    case guest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .account: "账号密码"
        case .guest: "访客匿名"
        }
    }
}

private enum NASQuickPreset: String, CaseIterable, Identifiable {
    case generic
    case fnos
    case synology
    case qnap
    case alist

    var id: String { rawValue }

    var title: String {
        switch self {
        case .generic: "通用 NAS"
        case .fnos: "飞牛 fnOS"
        case .synology: "群晖 Synology"
        case .qnap: "威联通 QNAP"
        case .alist: "Alist / OpenList 5244"
        }
    }

    var hint: String {
        switch self {
        case .generic:
            "支持粘贴 smb://、http(s):// 或 \\\\服务器\\共享 地址自动填充。"
        case .fnos:
            "飞牛 fnOS 默认使用 SMB 445 端口；请使用 NAS 控制台设置的 Samba 账号与密码。"
        case .synology:
            "群晖 Synology：SMB 默认 445；WebDAV Server 默认 HTTP 5005 / HTTPS 5006。"
        case .qnap:
            "威联通 QNAP：SMB 默认 445；WebDAV 通常使用 8080（HTTP）或 5001（HTTPS）。"
        case .alist:
            "Alist / OpenList 默认使用 HTTP 5244 端口，WebDAV 路径通常为 dav。"
        }
    }
}

// MARK: - Preserved Public Sheet Entry Points

struct SMBConnectionSheet: View {
    private let existing: SMBConnection?
    private let onDiscoverShares: (@MainActor (SMBConnectionDraft) async throws -> [String])?
    private let onConnect: @MainActor (SMBConnectionDraft) async throws -> Void

    init(
        existing: SMBConnection? = nil,
        onDiscoverShares: (@MainActor (SMBConnectionDraft) async throws -> [String])? = nil,
        onConnect: @escaping @MainActor (SMBConnectionDraft) async throws -> Void
    ) {
        self.existing = existing
        self.onDiscoverShares = onDiscoverShares
        self.onConnect = onConnect
    }

    var body: some View {
        NASConnectionWizardSheet(
            initialProtocol: .smb,
            existingSMB: existing,
            existingWebDAV: nil,
            onDiscoverShareDetails: discoverShareDetailsHandler,
            onTestSMB: { draft in
                let effectivePassword = Self.fallbackSavedPassword(
                    draftPassword: draft.password,
                    existingID: existing?.id
                )
                return try await AppStore.testSMBConnection(
                    draft: draft,
                    effectivePassword: effectivePassword,
                    provider: Self.makeFallbackSMBProvider()
                )
            },
            onTestWebDAV: { draft in
                try await AppStore.testWebDAVConnection(
                    draft: draft,
                    effectivePassword: draft.password,
                    provider: WebDAVProvider()
                )
            },
            onConnectSMB: onConnect,
            onConnectWebDAV: nil
        )
    }

    private var discoverShareDetailsHandler: (@MainActor (SMBConnectionDraft) async throws -> [SMBShare])? {
        guard let onDiscoverShares else { return nil }
        return { draft in
            try await onDiscoverShares(draft).map { SMBShare(name: $0) }
        }
    }

    private static func fallbackSavedPassword(draftPassword: String, existingID: UUID?) -> String {
        guard draftPassword.isEmpty, let existingID else { return draftPassword }
        return (try? KeychainStore.read(sourceID: existingID).password) ?? ""
    }

    private static func makeFallbackSMBProvider() -> any SMBFileProviding {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            return UIFixtureSMBProvider()
        }
        #endif
        return SMBProvider()
    }
}

struct WebDAVConnectionSheet: View {
    private let existing: WebDAVConnection?
    private let onConnect: @MainActor (WebDAVConnectionDraft) async throws -> Void

    init(
        existing: WebDAVConnection? = nil,
        onConnect: @escaping @MainActor (WebDAVConnectionDraft) async throws -> Void
    ) {
        self.existing = existing
        self.onConnect = onConnect
    }

    var body: some View {
        NASConnectionWizardSheet(
            initialProtocol: .webdav,
            existingSMB: nil,
            existingWebDAV: existing,
            onDiscoverShareDetails: { draft in
                try await AppStore.discoverSMBShareDetails(
                    draft: draft,
                    effectivePassword: draft.password,
                    provider: Self.makeFallbackSMBProvider()
                )
            },
            onTestSMB: { draft in
                try await AppStore.testSMBConnection(
                    draft: draft,
                    effectivePassword: draft.password,
                    provider: Self.makeFallbackSMBProvider()
                )
            },
            onTestWebDAV: { draft in
                let effectivePassword: String
                if draft.password.isEmpty, let existingID = existing?.id {
                    effectivePassword = (try? KeychainStore.read(sourceID: existingID).password) ?? ""
                } else {
                    effectivePassword = draft.password
                }
                return try await AppStore.testWebDAVConnection(
                    draft: draft,
                    effectivePassword: effectivePassword,
                    provider: WebDAVProvider()
                )
            },
            onConnectSMB: nil,
            onConnectWebDAV: onConnect
        )
    }

    private static func makeFallbackSMBProvider() -> any SMBFileProviding {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            return UIFixtureSMBProvider()
        }
        #endif
        return SMBProvider()
    }
}

// MARK: - Unified NAS Connection Wizard

struct NASConnectionWizardSheet: View {
    private let isEditing: Bool
    private let onDiscoverShareDetails: (@MainActor (SMBConnectionDraft) async throws -> [SMBShare])?
    private let onTestSMB: (@MainActor (SMBConnectionDraft) async throws -> NASConnectionTestResult)?
    private let onTestWebDAV: (@MainActor (WebDAVConnectionDraft) async throws -> NASConnectionTestResult)?
    private let onConnectSMB: (@MainActor (SMBConnectionDraft) async throws -> Void)?
    private let onConnectWebDAV: (@MainActor (WebDAVConnectionDraft) async throws -> Void)?

    private enum FocusedHostField: Hashable {
        case smbHost
        case webdavHost
    }

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedHostField: FocusedHostField?
    @State private var activeProtocol: NASProtocolKind
    @State private var selectedPreset: NASQuickPreset
    @State private var authMode: NASAuthMode
    @State private var smbDraft: SMBConnectionDraft
    @State private var webdavDraft: WebDAVConnectionDraft
    @State private var discoveredShares: [SMBShare] = []
    @State private var isDiscoveringShares = false
    @State private var isTestingConnection = false
    @State private var isConnecting = false
    @State private var isAdvancedExpanded = false
    @State private var smartParseHint: String?
    @State private var shareDiscoveryDiagnostic: NASDiagnosticContent?
    @State private var testDiagnostic: NASDiagnosticContent?
    @State private var connectErrorDiagnostic: NASDiagnosticContent?
    @State private var activeTask: Task<Void, Never>?

    init(
        store: AppStore,
        initialProtocol: NASProtocolKind = .smb,
        existingSMB: SMBConnection? = nil,
        existingWebDAV: WebDAVConnection? = nil
    ) {
        self.init(
            initialProtocol: existingWebDAV != nil ? .webdav : (existingSMB != nil ? .smb : initialProtocol),
            existingSMB: existingSMB,
            existingWebDAV: existingWebDAV,
            onDiscoverShareDetails: { draft in
                try await store.discoverSMBShareDetails(draft, existingID: existingSMB?.id)
            },
            onTestSMB: { draft in
                try await store.testSMBConnection(draft, existingID: existingSMB?.id)
            },
            onTestWebDAV: { draft in
                try await store.testWebDAVConnection(draft, existingID: existingWebDAV?.id)
            },
            onConnectSMB: { draft in
                if let existingSMB {
                    try await store.updateSMB(existingSMB.id, draft: draft)
                } else {
                    try await store.addSMB(draft)
                }
            },
            onConnectWebDAV: { draft in
                if let existingWebDAV {
                    try await store.updateWebDAV(existingWebDAV.id, draft: draft)
                } else {
                    try await store.addWebDAV(draft)
                }
            }
        )
    }

    init(
        initialProtocol: NASProtocolKind,
        existingSMB: SMBConnection?,
        existingWebDAV: WebDAVConnection?,
        onDiscoverShareDetails: (@MainActor (SMBConnectionDraft) async throws -> [SMBShare])?,
        onTestSMB: (@MainActor (SMBConnectionDraft) async throws -> NASConnectionTestResult)?,
        onTestWebDAV: (@MainActor (WebDAVConnectionDraft) async throws -> NASConnectionTestResult)?,
        onConnectSMB: (@MainActor (SMBConnectionDraft) async throws -> Void)?,
        onConnectWebDAV: (@MainActor (WebDAVConnectionDraft) async throws -> Void)?
    ) {
        self.isEditing = existingSMB != nil || existingWebDAV != nil
        self.onDiscoverShareDetails = onDiscoverShareDetails
        self.onTestSMB = onTestSMB
        self.onTestWebDAV = onTestWebDAV
        self.onConnectSMB = onConnectSMB
        self.onConnectWebDAV = onConnectWebDAV
        _activeProtocol = State(initialValue: initialProtocol)
        _selectedPreset = State(initialValue: .generic)
        let initialSMB = existingSMB.map(SMBConnectionDraft.init(connection:)) ?? SMBConnectionDraft()
        let initialWebDAV = existingWebDAV.map(WebDAVConnectionDraft.init(connection:)) ?? WebDAVConnectionDraft()
        _smbDraft = State(initialValue: initialSMB)
        _webdavDraft = State(initialValue: initialWebDAV)
        let initialGuest: Bool
        if let existingSMB {
            initialGuest = existingSMB.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } else if let existingWebDAV {
            initialGuest = existingWebDAV.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } else {
            initialGuest = false
        }
        _authMode = State(initialValue: initialGuest ? .guest : .account)
    }

    private var navigationTitle: String {
        switch activeProtocol {
        case .smb: isEditing ? "编辑 SMB" : "连接 SMB"
        case .webdav: isEditing ? "编辑 WebDAV" : "连接 WebDAV"
        }
    }

    private var confirmTitle: String {
        isEditing ? "保存" : "连接"
    }

    private var isBusy: Bool {
        isConnecting || isTestingConnection || isDiscoveringShares
    }

    private var canConnectCurrentProtocol: Bool {
        switch activeProtocol {
        case .smb: smbDraft.isValid
        case .webdav: webdavDraft.isValid
        }
    }

    private var canTestCurrentProtocol: Bool {
        switch activeProtocol {
        case .smb: smbDraft.canDiscoverShares
        case .webdav: webdavDraft.isValid
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                #if os(macOS)
                if !isEditing {
                    macOSProtocolAndPresetHeader
                    Divider()
                }
                #endif

                Form {
                    #if !os(macOS)
                    if !isEditing {
                        protocolAndPresetSection
                    }
                    #endif

                    switch activeProtocol {
                    case .smb:
                        smbSourceSection
                        authenticationSection(isSMB: true)
                        smbAdvancedSection
                    case .webdav:
                        webdavSourceSection
                        authenticationSection(isSMB: false)
                    }

                    connectionTestSection

                    if let connectErrorDiagnostic {
                        Section {
                            NASDiagnosticBanner(content: connectErrorDiagnostic)
                                .accessibilityIdentifier(activeProtocol == .smb ? "smb.error" : "webdav.error")
                        }
                    }

                    if isConnecting {
                        Section {
                            ProgressView(activeProtocol == .smb ? "正在连接 NAS…" : "正在连接 WebDAV…")
                                .accessibilityIdentifier(activeProtocol == .smb ? "smb.connecting" : "webdav.connecting")
                        }
                    }
                }
                .formStyle(.grouped)
            }
            .navigationTitle(navigationTitle)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        activeTask?.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier(activeProtocol == .smb ? "smb.cancel" : "webdav.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, action: connect)
                        .disabled(!canConnectCurrentProtocol || isConnecting)
                        .accessibilityIdentifier(activeProtocol == .smb ? "smb.connect" : "webdav.connect")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 540, minHeight: isAdvancedExpanded ? 640 : 600, idealHeight: 620)
        #endif
        .onChange(of: activeProtocol) { _, _ in
            smartParseHint = nil
            shareDiscoveryDiagnostic = nil
            testDiagnostic = nil
            connectErrorDiagnostic = nil
        }
        .onChange(of: focusedHostField) { oldField, newField in
            if oldField == .smbHost, newField != .smbHost {
                applySmartEndpointIfNeeded(from: smbDraft.host)
            } else if oldField == .webdavHost, newField != .webdavHost {
                applySmartEndpointIfNeeded(from: webdavDraft.host)
            }
        }
        .onDisappear {
            activeTask?.cancel()
            smbDraft.password = ""
            webdavDraft.password = ""
        }
    }

    // MARK: - Form Sections

    #if os(macOS)
    private var macOSProtocolAndPresetHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("协议", selection: $activeProtocol) {
                Text("SMB 共享").tag(NASProtocolKind.smb)
                Text("WebDAV").tag(NASProtocolKind.webdav)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("协议")
            .accessibilityIdentifier("nas.protocolPicker")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(NASQuickPreset.allCases) { preset in
                        Button {
                            applyPreset(preset)
                        } label: {
                            Text(preset.title)
                                .font(.caption.weight(selectedPreset == preset ? .semibold : .medium))
                                .foregroundStyle(selectedPreset == preset ? .primary : .secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .adaptiveGlassCapsule(isProminent: selectedPreset == preset)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("nas.preset.\(preset.rawValue)")
                        .accessibilityLabel(preset.title)
                    }
                }
                .padding(.vertical, 1)
            }

            Text(selectedPreset.hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .disabled(isConnecting)
    }
    #endif

    #if !os(macOS)
    private var protocolAndPresetSection: some View {
        Section {
            Picker("协议", selection: $activeProtocol) {
                Text("SMB 共享").tag(NASProtocolKind.smb)
                Text("WebDAV").tag(NASProtocolKind.webdav)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("nas.protocolPicker")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(NASQuickPreset.allCases) { preset in
                        Button {
                            applyPreset(preset)
                        } label: {
                            Text(preset.title)
                                .font(.caption.weight(selectedPreset == preset ? .semibold : .medium))
                                .foregroundStyle(selectedPreset == preset ? .primary : .secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .adaptiveGlassCapsule(isProminent: selectedPreset == preset)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("nas.preset.\(preset.rawValue)")
                        .accessibilityLabel(preset.title)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("NAS 类型与快捷预设")
        } footer: {
            Text(selectedPreset.hint)
        }
        .disabled(isConnecting)
    }
    #endif

    private var smbSourceSection: some View {
        Section {
            plainField("名称（可选）", text: $smbDraft.name, identifier: "smb.name")
            plainField("服务器", text: $smbDraft.host, identifier: "smb.host")
                .focused($focusedHostField, equals: .smbHost)
                .onChange(of: smbDraft.host) { oldValue, newValue in
                    if newValue.count - oldValue.count >= 4, Self.shouldAutoParseEndpoint(newValue) {
                        applySmartEndpointIfNeeded(from: newValue)
                    }
                }
                .onSubmit {
                    applySmartEndpointIfNeeded(from: smbDraft.host)
                }

            if let smartParseHint {
                Label(smartParseHint, systemImage: "wand.and.stars")
                    .font(.caption)
                    .foregroundStyle(AetherTheme.brandAccent)
            }

            plainField("共享名称", text: $smbDraft.share, identifier: "smb.share")

            if onDiscoverShareDetails != nil {
                Button {
                    discoverShares()
                } label: {
                    HStack(spacing: 8) {
                        if isDiscoveringShares {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "magnifyingglass")
                                .accessibilityHidden(true)
                        }
                        Text(isDiscoveringShares ? "正在发现共享目录…" : "自动发现共享目录")
                    }
                }
                .disabled(!smbDraft.canDiscoverShares || isBusy)
                .accessibilityIdentifier("smb.discoverShares")
            }

            if !discoveredShares.isEmpty {
                Picker("可用共享", selection: $smbDraft.share) {
                    ForEach(discoveredShares, id: \.name) { share in
                        Text(share.comment.isEmpty ? share.name : "\(share.name)（\(share.comment)）")
                            .tag(share.name)
                    }
                }
                .accessibilityIdentifier("smb.sharePicker")
            }

            if let shareDiscoveryDiagnostic {
                NASDiagnosticBanner(content: shareDiscoveryDiagnostic)
                    .accessibilityIdentifier("nas.shareDiscoveryBanner")
            }
        } header: {
            Text("NAS 片源")
        } footer: {
            Text("服务器填写 IP、主机名或完整 smb:// 地址；可直接手动输入共享名称，或点击「自动发现共享目录」。")
        }
        .disabled(isConnecting)
    }

    private var webdavSourceSection: some View {
        Section {
            plainField("名称（可选）", text: $webdavDraft.name, identifier: "webdav.name")
            plainField("服务器", text: $webdavDraft.host, identifier: "webdav.host")
                .focused($focusedHostField, equals: .webdavHost)
                .onChange(of: webdavDraft.host) { oldValue, newValue in
                    if newValue.count - oldValue.count >= 4, Self.shouldAutoParseEndpoint(newValue) {
                        applySmartEndpointIfNeeded(from: newValue)
                    }
                }
                .onSubmit {
                    applySmartEndpointIfNeeded(from: webdavDraft.host)
                }

            if let smartParseHint {
                Label(smartParseHint, systemImage: "wand.and.stars")
                    .font(.caption)
                    .foregroundStyle(AetherTheme.brandAccent)
            }

            Toggle("使用 HTTPS", isOn: Binding(
                get: { webdavDraft.useHTTPS },
                set: { enabled in
                    webdavDraft.useHTTPS = enabled
                    if webdavDraft.port == "443" && !enabled {
                        webdavDraft.port = "80"
                    } else if webdavDraft.port == "80" && enabled {
                        webdavDraft.port = "443"
                    } else if webdavDraft.port == "5006" && !enabled {
                        webdavDraft.port = "5005"
                    } else if webdavDraft.port == "5005" && enabled {
                        webdavDraft.port = "5006"
                    }
                }
            ))
            .accessibilityIdentifier("webdav.https")

            plainField("端口", text: $webdavDraft.port, identifier: "webdav.port")
            plainField("路径（例如 dav 或 dav/Movies）", text: $webdavDraft.directory, identifier: "webdav.directory")

            if webdavDraft.portNumber == nil {
                Text("端口应为 1 到 65535 的数字。")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("WebDAV 片源")
        } footer: {
            Text("支持群晖、威联通、Alist / OpenList、Nextcloud 等 WebDAV 服务，也支持直接粘贴 http(s):// 地址。")
        }
        .disabled(isConnecting)
    }

    private func authenticationSection(isSMB: Bool) -> some View {
        Section {
            Picker("登录方式", selection: $authMode) {
                ForEach(NASAuthMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("nas.authMode")

            if authMode == .account {
                if isSMB {
                    plainField("用户名", text: $smbDraft.username, identifier: "smb.username")
                    SecureField(isEditing ? "密码（留空则沿用已保存密码）" : "密码", text: $smbDraft.password)
                        .accessibilityIdentifier("smb.password")
                } else {
                    plainField("用户名", text: $webdavDraft.username, identifier: "webdav.username")
                    SecureField(isEditing ? "密码（留空则沿用已保存密码）" : "密码", text: $webdavDraft.password)
                        .accessibilityIdentifier("webdav.password")
                }
            }
        } header: {
            Text("登录")
        } footer: {
            if authMode == .guest {
                Text("访客模式不会发送账号密码，仅适用于开启了匿名访问的共享目录。")
            } else {
                Text("支持访客访问的共享可留空。密码仅保存在系统钥匙串。")
            }
        }
        .disabled(isConnecting)
    }

    private var smbAdvancedSection: some View {
        Section {
            DisclosureGroup(isExpanded: $isAdvancedExpanded) {
                plainField("端口", text: $smbDraft.port, identifier: "smb.port")
                plainField("起始目录（可选）", text: $smbDraft.directory, identifier: "smb.directory")
                plainField("域（可选）", text: $smbDraft.domain, identifier: "smb.domain")
                Toggle("要求 SMB 3 加密", isOn: $smbDraft.requireEncryption)
                    .accessibilityIdentifier("smb.encryption")
                Text("仅在 NAS 要求加密时启用。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if smbDraft.portNumber == nil {
                    Text("端口应为 1 到 65535 的数字。")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } label: {
                Text("高级选项")
                    .accessibilityIdentifier("smb.advanced")
                #if os(macOS)
                    .contentShape(Rectangle())
                    .onTapGesture { isAdvancedExpanded.toggle() }
                #endif
            }
        }
        .disabled(isConnecting)
    }

    private var connectionTestSection: some View {
        Section {
            Button {
                testConnection()
            } label: {
                HStack(spacing: 8) {
                    if isTestingConnection {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "network")
                            .accessibilityHidden(true)
                    }
                    Text(isTestingConnection ? "正在测试连接…" : "测试连接")
                }
            }
            .disabled(!canTestCurrentProtocol || isBusy)
            .accessibilityIdentifier("nas.testConnection")

            if let testDiagnostic {
                NASDiagnosticBanner(content: testDiagnostic)
                    .accessibilityIdentifier("nas.diagnosticBanner")
            }
        } footer: {
            Text("测试连接不会保存配置，可用于预先验证网络延迟、账号权限与共享目录。")
        }
        .disabled(isConnecting)
    }

    @ViewBuilder
    private func plainField(_ title: String, text: Binding<String>, identifier: String) -> some View {
        TextField(title, text: text)
            .accessibilityIdentifier(identifier)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            #endif
    }

    // MARK: - Presets & Smart Endpoint Parsing

    private func applyPreset(_ preset: NASQuickPreset) {
        selectedPreset = preset
        smartParseHint = nil
        shareDiscoveryDiagnostic = nil
        testDiagnostic = nil
        connectErrorDiagnostic = nil

        switch preset {
        case .generic:
            if activeProtocol == .smb {
                smbDraft.port = "445"
            } else {
                webdavDraft.useHTTPS = true
                webdavDraft.port = "443"
            }
        case .fnos:
            if !isEditing { activeProtocol = .smb }
            smbDraft.port = "445"
        case .synology:
            if activeProtocol == .smb {
                smbDraft.port = "445"
            } else {
                webdavDraft.useHTTPS = true
                webdavDraft.port = "5006"
            }
        case .qnap:
            if activeProtocol == .smb {
                smbDraft.port = "445"
            } else {
                webdavDraft.useHTTPS = true
                webdavDraft.port = "5001"
            }
        case .alist:
            if !isEditing { activeProtocol = .webdav }
            webdavDraft.useHTTPS = false
            webdavDraft.port = "5244"
            if webdavDraft.directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                webdavDraft.directory = "dav"
            }
        }
    }

    private static func shouldAutoParseEndpoint(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains("://") || trimmed.hasPrefix("\\\\") || trimmed.contains("/") || trimmed.contains("@") {
            return true
        }
        if let colon = trimmed.lastIndex(of: ":"), trimmed.firstIndex(of: ":") == colon {
            let portText = String(trimmed[trimmed.index(after: colon)...])
            if let port = UInt16(portText), port > 0 {
                return true
            }
        }
        return false
    }

    private func applySmartEndpointIfNeeded(from raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.shouldAutoParseEndpoint(trimmed),
              let parsed = AppStore.parsePastedEndpoint(trimmed, defaultProtocol: activeProtocol) else {
            return
        }
        let hasExplicitScheme = trimmed.contains("://") || trimmed.hasPrefix("\\\\")
        if hasExplicitScheme && !isEditing {
            activeProtocol = parsed.kind
        }
        switch activeProtocol {
        case .smb:
            smbDraft.host = parsed.host
            if let port = parsed.port {
                smbDraft.port = String(port)
            }
            if !parsed.share.isEmpty {
                smbDraft.share = parsed.share
            }
            if !parsed.directory.isEmpty {
                smbDraft.directory = parsed.directory
            }
            if !parsed.username.isEmpty {
                smbDraft.username = parsed.username
                authMode = .account
            }
        case .webdav:
            webdavDraft.host = parsed.host
            webdavDraft.useHTTPS = parsed.useHTTPS
            if let port = parsed.port {
                webdavDraft.port = String(port)
            } else if hasExplicitScheme {
                webdavDraft.port = parsed.useHTTPS ? "443" : "80"
            }
            if !parsed.directory.isEmpty {
                webdavDraft.directory = parsed.directory
            }
            if !parsed.username.isEmpty {
                webdavDraft.username = parsed.username
                authMode = .account
            }
        }
        smartParseHint = "已自动识别地址并填充连接参数"
    }

    // MARK: - Actions

    private func effectiveSMBDraft() -> SMBConnectionDraft {
        var copy = smbDraft
        if authMode == .guest {
            copy.username = ""
            copy.password = ""
            copy.domain = ""
        }
        return copy
    }

    private func effectiveWebDAVDraft() -> WebDAVConnectionDraft {
        var copy = webdavDraft
        if authMode == .guest {
            copy.username = ""
            copy.password = ""
        }
        return copy
    }

    private func discoverShares() {
        guard let onDiscoverShareDetails, smbDraft.canDiscoverShares, !isBusy else { return }
        shareDiscoveryDiagnostic = nil
        connectErrorDiagnostic = nil
        isDiscoveringShares = true
        let draftSnapshot = effectiveSMBDraft()
        activeTask?.cancel()
        activeTask = Task { @MainActor in
            defer { isDiscoveringShares = false }
            do {
                let shares = try await onDiscoverShareDetails(draftSnapshot)
                guard !Task.isCancelled else { return }
                discoveredShares = shares
                if shares.isEmpty {
                    shareDiscoveryDiagnostic = NASDiagnosticContent(
                        tone: .info,
                        title: "未发现可枚举的共享目录",
                        detail: "服务器未返回可见共享列表。",
                        suggestion: "请直接在上方手动填写「共享名称」，然后点击「测试连接」或「连接」。"
                    )
                } else if smbDraft.share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          let first = shares.first {
                    smbDraft.share = first.name
                }
            } catch is CancellationError {
                // Cancelled by user or sheet dismissal.
            } catch {
                guard !Task.isCancelled else { return }
                shareDiscoveryDiagnostic = NASDiagnosticContent.shareDiscoveryFallback(for: error)
            }
        }
    }

    private func testConnection() {
        guard canTestCurrentProtocol, !isBusy else { return }
        testDiagnostic = nil
        connectErrorDiagnostic = nil
        isTestingConnection = true
        let currentProtocol = activeProtocol
        let smbSnapshot = effectiveSMBDraft()
        let davSnapshot = effectiveWebDAVDraft()

        activeTask?.cancel()
        activeTask = Task { @MainActor in
            defer { isTestingConnection = false }
            do {
                let result: NASConnectionTestResult
                switch currentProtocol {
                case .smb:
                    guard let onTestSMB else { return }
                    result = try await onTestSMB(smbSnapshot)
                case .webdav:
                    guard let onTestWebDAV else { return }
                    result = try await onTestWebDAV(davSnapshot)
                }
                guard !Task.isCancelled else { return }
                if currentProtocol == .smb, !result.discoveredShares.isEmpty {
                    discoveredShares = result.discoveredShares
                    if smbDraft.share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       let first = result.discoveredShares.first {
                        smbDraft.share = first.name
                    }
                }
                testDiagnostic = NASDiagnosticContent.success(from: result)
            } catch is CancellationError {
                // Cancelled by user or sheet dismissal.
            } catch {
                guard !Task.isCancelled else { return }
                testDiagnostic = NASDiagnosticContent.diagnostic(for: error, protocolKind: currentProtocol)
            }
        }
    }

    private func connect() {
        guard canConnectCurrentProtocol, !isConnecting else { return }
        connectErrorDiagnostic = nil
        let currentProtocol = activeProtocol
        let smbSnapshot = effectiveSMBDraft()
        let davSnapshot = effectiveWebDAVDraft()

        switch currentProtocol {
        case .smb:
            guard let onConnectSMB else {
                connectErrorDiagnostic = NASDiagnosticContent(
                    tone: .info,
                    title: "请从「连接 SMB」入口保存 SMB 片源",
                    detail: "当前窗口仅绑定了 WebDAV 保存通道，但你仍可使用「测试连接」验证参数。",
                    suggestion: "关闭本窗口后，从侧边栏或「+」菜单选择「连接 SMB」。"
                )
                return
            }
            runConnectTask(protocolKind: .smb) {
                try await onConnectSMB(smbSnapshot)
            }
        case .webdav:
            guard let onConnectWebDAV else {
                connectErrorDiagnostic = NASDiagnosticContent(
                    tone: .info,
                    title: "请从「连接 WebDAV」入口保存 WebDAV 片源",
                    detail: "当前窗口仅绑定了 SMB 保存通道，但你仍可使用「测试连接」验证参数。",
                    suggestion: "关闭本窗口后，从侧边栏或「+」菜单选择「连接 WebDAV」。"
                )
                return
            }
            runConnectTask(protocolKind: .webdav) {
                try await onConnectWebDAV(davSnapshot)
            }
        }
    }

    private func runConnectTask(
        protocolKind: NASProtocolKind,
        action: @escaping @MainActor () async throws -> Void
    ) {
        isConnecting = true
        activeTask?.cancel()
        activeTask = Task { @MainActor in
            do {
                try await action()
                guard !Task.isCancelled else { return }
                smbDraft.password = ""
                webdavDraft.password = ""
                isConnecting = false
                dismiss()
            } catch is CancellationError {
                isConnecting = false
            } catch {
                guard !Task.isCancelled else { return }
                isConnecting = false
                connectErrorDiagnostic = NASDiagnosticContent.diagnostic(for: error, protocolKind: protocolKind)
            }
        }
    }
}

struct DirectStreamSheet: View {
    let onAdd: @MainActor (String, String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var urlString = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("标题（可选）", text: $title)
                        .accessibilityIdentifier("stream.title")
                    TextField("视频地址 (https://...)", text: $urlString)
                        .accessibilityIdentifier("stream.url")
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                } header: {
                    Text("直链流媒体")
                } footer: {
                    Text("支持 HTTP / HTTPS 视频文件或 HLS (m3u8) 播放地址。请勿在地址中包含明文账号密码。")
                }
                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("stream.error")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("添加网络视频地址")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .accessibilityIdentifier("stream.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("添加") {
                        Task { @MainActor in
                            do {
                                try await onAdd(title, urlString)
                                dismiss()
                            } catch {
                                errorMessage = error.localizedDescription
                            }
                        }
                    }
                    .disabled(urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("stream.add")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 280)
        #endif
    }
}
