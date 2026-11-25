import FilmDomain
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
        guard let value = UInt16(port), value > 0 else { return nil }
        return value
    }
}

struct SMBConnectionSheet: View {
    let title: String
    let confirmTitle: String
    let onDiscoverShares: (@MainActor (SMBConnectionDraft) async throws -> [String])?
    let onConnect: @MainActor (SMBConnectionDraft) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: SMBConnectionDraft
    @State private var discoveredShares: [String] = []
    @State private var isDiscoveringShares = false
    @State private var isConnecting = false
    @State private var isAdvancedExpanded = false
    @State private var errorMessage: String?
    @State private var connectionTask: Task<Void, Never>?

    init(
        existing: SMBConnection? = nil,
        onDiscoverShares: (@MainActor (SMBConnectionDraft) async throws -> [String])? = nil,
        onConnect: @escaping @MainActor (SMBConnectionDraft) async throws -> Void
    ) {
        self.title = existing == nil ? "连接 SMB" : "编辑 SMB"
        self.confirmTitle = existing == nil ? "连接" : "保存"
        self.onDiscoverShares = onDiscoverShares
        self.onConnect = onConnect
        _draft = State(initialValue: existing.map(SMBConnectionDraft.init(connection:)) ?? SMBConnectionDraft())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    plainField("名称（可选）", text: $draft.name, identifier: "smb.name")
                    plainField("服务器", text: $draft.host, identifier: "smb.host")
                    plainField("共享名称", text: $draft.share, identifier: "smb.share")
                    if !discoveredShares.isEmpty {
                        Picker("可用共享", selection: $draft.share) {
                            ForEach(discoveredShares, id: \.self) { share in
                                Text(share).tag(share)
                            }
                        }
                        .accessibilityIdentifier("smb.sharePicker")
                    }
                } header: {
                    Text("NAS 片源")
                } footer: {
                    Text("服务器填写 IP 地址或主机名，例如 nas.local；共享名称填写 NAS 上的共享文件夹名称。")
                }
                .disabled(isConnecting)

                Section {
                    plainField("用户名", text: $draft.username, identifier: "smb.username")
                    SecureField("密码", text: $draft.password)
                        .accessibilityIdentifier("smb.password")
                } header: {
                    Text("登录")
                } footer: {
                    Text("支持访客访问的共享可留空。密码仅保存在系统钥匙串。")
                }
                .disabled(isConnecting)

                Section {
                    DisclosureGroup(isExpanded: $isAdvancedExpanded) {
                        plainField("端口", text: $draft.port, identifier: "smb.port")
                        plainField("起始目录（可选）", text: $draft.directory, identifier: "smb.directory")
                        plainField("域（可选）", text: $draft.domain, identifier: "smb.domain")
                        Toggle("要求 SMB 3 加密", isOn: $draft.requireEncryption)
                            .accessibilityIdentifier("smb.encryption")
                        if let onDiscoverShares {
                            Button {
                                discoverShares(using: onDiscoverShares)
                            } label: {
                                Label(isDiscoveringShares ? "正在发现共享目录…" : "自动发现共享目录", systemImage: "magnifyingglass")
                            }
                            .disabled(!draft.canDiscoverShares || isConnecting || isDiscoveringShares)
                            .accessibilityIdentifier("smb.discoverShares")
                        }
                        Text("仅在 NAS 要求加密时启用。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if draft.portNumber == nil {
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

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("smb.error")
                    }
                }

                if isConnecting {
                    Section {
                        ProgressView("正在连接 NAS…")
                            .accessibilityIdentifier("smb.connecting")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        connectionTask?.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier("smb.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, action: connect)
                        .disabled(!draft.isValid || isConnecting)
                        .accessibilityIdentifier("smb.connect")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: isAdvancedExpanded ? 650 : 470)
        #endif
        .onDisappear {
            connectionTask?.cancel()
            draft.password = ""
        }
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

    private func discoverShares(using handler: @escaping @MainActor (SMBConnectionDraft) async throws -> [String]) {
        guard draft.canDiscoverShares, !isDiscoveringShares else { return }
        errorMessage = nil
        isDiscoveringShares = true
        Task { @MainActor in
            defer { isDiscoveringShares = false }
            do {
                let shares = try await handler(draft)
                discoveredShares = shares
                if draft.share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let first = shares.first {
                    draft.share = first
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func connect() {
        guard draft.isValid, !isConnecting else { return }
        errorMessage = nil
        isConnecting = true
        connectionTask = Task { @MainActor in
            do {
                try await onConnect(draft)
                guard !Task.isCancelled else { return }
                draft.password = ""
                isConnecting = false
                dismiss()
            } catch is CancellationError {
                isConnecting = false
            } catch {
                guard !Task.isCancelled else { return }
                isConnecting = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct WebDAVConnectionSheet: View {
    let title: String
    let confirmTitle: String
    let onConnect: @MainActor (WebDAVConnectionDraft) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: WebDAVConnectionDraft
    @State private var isConnecting = false
    @State private var errorMessage: String?
    @State private var connectionTask: Task<Void, Never>?

    init(
        existing: WebDAVConnection? = nil,
        onConnect: @escaping @MainActor (WebDAVConnectionDraft) async throws -> Void
    ) {
        self.title = existing == nil ? "连接 WebDAV" : "编辑 WebDAV"
        self.confirmTitle = existing == nil ? "连接" : "保存"
        self.onConnect = onConnect
        _draft = State(initialValue: existing.map(WebDAVConnectionDraft.init(connection:)) ?? WebDAVConnectionDraft())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    plainField("名称（可选）", text: $draft.name, identifier: "webdav.name")
                    plainField("服务器", text: $draft.host, identifier: "webdav.host")
                    Toggle("使用 HTTPS", isOn: Binding(
                        get: { draft.useHTTPS },
                        set: { enabled in
                            draft.useHTTPS = enabled
                            if draft.port == "443" && !enabled { draft.port = "80" }
                            else if draft.port == "80" && enabled { draft.port = "443" }
                        }
                    ))
                    .accessibilityIdentifier("webdav.https")
                    plainField("端口", text: $draft.port, identifier: "webdav.port")
                    plainField("路径（例如 dav 或 dav/Movies）", text: $draft.directory, identifier: "webdav.directory")
                } header: {
                    Text("WebDAV 片源")
                } footer: {
                    Text("支持群晖、威联通、Alist / OpenList、Nextcloud 等 WebDAV 服务。")
                }
                .disabled(isConnecting)

                Section {
                    plainField("用户名", text: $draft.username, identifier: "webdav.username")
                    SecureField("密码", text: $draft.password)
                        .accessibilityIdentifier("webdav.password")
                } header: {
                    Text("登录")
                } footer: {
                    Text("密码仅保存在系统钥匙串。")
                }
                .disabled(isConnecting)

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("webdav.error")
                    }
                }

                if isConnecting {
                    Section {
                        ProgressView("正在连接 WebDAV…")
                            .accessibilityIdentifier("webdav.connecting")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        connectionTask?.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier("webdav.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle, action: connect)
                        .disabled(!draft.isValid || isConnecting)
                        .accessibilityIdentifier("webdav.connect")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 460)
        #endif
        .onDisappear {
            connectionTask?.cancel()
            draft.password = ""
        }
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

    private func connect() {
        guard draft.isValid, !isConnecting else { return }
        errorMessage = nil
        isConnecting = true
        connectionTask = Task { @MainActor in
            do {
                try await onConnect(draft)
                guard !Task.isCancelled else { return }
                draft.password = ""
                isConnecting = false
                dismiss()
            } catch is CancellationError {
                isConnecting = false
            } catch {
                guard !Task.isCancelled else { return }
                isConnecting = false
                errorMessage = error.localizedDescription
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
