import SwiftUI
import FilmDomain

struct MediaServerConnectionSheet: View {
    let onConnect: @MainActor (MediaServerDraft) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft = MediaServerDraft()
    @State private var isConnecting = false
    @State private var errorMessage: String?
    @State private var connectionTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("服务器类型", selection: $draft.kind) {
                        ForEach(MediaServerKind.allCases, id: \.self) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("mediaserver.kind")

                    plainField("显示名称（可选）", text: $draft.name, identifier: "mediaserver.name")
                    plainField("服务器地址 (http://IP:8096)", text: $draft.baseURL, identifier: "mediaserver.url")
                } header: {
                    Text("媒体服务器")
                } footer: {
                    Text("支持 Jellyfin / Emby 直连模式，播放时自动走本地安全代理且原画直出，不泄露令牌。")
                }
                .disabled(isConnecting)

                Section {
                    Toggle("使用 API 密钥登录", isOn: $draft.useAPIKey)
                        .accessibilityIdentifier("mediaserver.useAPIKey")

                    plainField(draft.useAPIKey ? "用户名（可选）" : "用户名", text: $draft.username, identifier: "mediaserver.username")

                    if draft.useAPIKey {
                        SecureField("API 密钥", text: $draft.apiKey)
                            .accessibilityIdentifier("mediaserver.apiKey")
                    } else {
                        SecureField("密码", text: $draft.password)
                            .accessibilityIdentifier("mediaserver.password")
                    }
                } header: {
                    Text("认证")
                } footer: {
                    Text("访问令牌仅保存在系统钥匙串，不会写入媒体库文件或日志。")
                }
                .disabled(isConnecting)

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("mediaserver.error")
                    }
                }

                if isConnecting {
                    Section {
                        ProgressView("正在连接 \(draft.kind.label)…")
                            .accessibilityIdentifier("mediaserver.connecting")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("连接 Jellyfin / Emby")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        connectionTask?.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier("mediaserver.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("连接", action: connect)
                        .disabled(!draft.isValid || isConnecting)
                        .accessibilityIdentifier("mediaserver.connect")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 420)
        #endif
        .onDisappear {
            connectionTask?.cancel()
            draft.password = ""
            draft.apiKey = ""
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
                draft.apiKey = ""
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
