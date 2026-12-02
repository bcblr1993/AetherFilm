import FilmDomain
import FilmSources
import SwiftUI

/// NAS 连接向导内联诊断横幅的语义级别。
enum NASDiagnosticTone: Equatable, Sendable {
    case success
    case info
    case warning
    case error

    var symbolName: String {
        switch self {
        case .success: "checkmark.circle.fill"
        case .info: "info.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        }
    }

    var tintColor: Color {
        switch self {
        case .success: .green
        case .info: AetherTheme.brandAccent
        case .warning: .orange
        case .error: .red
        }
    }
}

/// 面向用户的结构化 NAS 诊断信息（严禁包含任何凭据或原始协议调试字符串）。
struct NASDiagnosticContent: Equatable, Sendable {
    let tone: NASDiagnosticTone
    let title: String
    let detail: String?
    let suggestion: String?
    let latencyMilliseconds: Int?

    init(
        tone: NASDiagnosticTone,
        title: String,
        detail: String? = nil,
        suggestion: String? = nil,
        latencyMilliseconds: Int? = nil
    ) {
        self.tone = tone
        self.title = title
        self.detail = detail
        self.suggestion = suggestion
        self.latencyMilliseconds = latencyMilliseconds
    }

    static func success(from result: NASConnectionTestResult) -> NASDiagnosticContent {
        NASDiagnosticContent(
            tone: .success,
            title: result.summary,
            detail: result.discoveredShares.isEmpty ? nil : "可在上方共享列表中直接选择目标目录。",
            suggestion: nil,
            latencyMilliseconds: result.latencyMilliseconds
        )
    }

    /// 共享目录自动发现失败时的温和降级提示，明确告知用户可直接手动填写共享名称。
    static func shareDiscoveryFallback(for error: any Error) -> NASDiagnosticContent {
        if let smbError = error as? SMBError {
            switch smbError {
            case .localNetworkPermissionDenied:
                return diagnostic(for: smbError, protocolKind: .smb)
            case .connectionFailed, .timedOut:
                return diagnostic(for: smbError, protocolKind: .smb)
            case .encryptedShareDiscoveryUnavailable:
                return NASDiagnosticContent(
                    tone: .info,
                    title: "SMB3 加密模式下请手动填写共享名称",
                    detail: "为保障传输安全，要求 SMB3 加密时不会建立未加密的共享发现连接。",
                    suggestion: "直接在「共享名称」输入目标文件夹（例如 nas 或 Media），即可测试或连接。"
                )
            case .guestAccessDenied, .authenticationFailed, .permissionDenied:
                return NASDiagnosticContent(
                    tone: .warning,
                    title: "NAS 限制了共享目录枚举（IPC$）",
                    detail: "部分 NAS 默认禁止匿名或受限账号列出共享列表，但这不影响直接连接已知共享。",
                    suggestion: "可先填写 NAS 账号密码后再试，或直接在上方手动输入「共享名称」继续连接。"
                )
            default:
                break
            }
        }
        return NASDiagnosticContent(
            tone: .warning,
            title: "暂时无法自动获取共享列表",
            detail: error.localizedDescription,
            suggestion: "可直接在上方手动输入「共享名称」后点击「测试连接」或「连接」。"
        )
    }

    /// 将脱敏后的协议错误映射为可执行排查建议。
    static func diagnostic(for error: any Error, protocolKind: NASProtocolKind) -> NASDiagnosticContent {
        if let smbError = error as? SMBError {
            switch smbError {
            case .authenticationFailed:
                return NASDiagnosticContent(
                    tone: .error,
                    title: "身份验证失败",
                    detail: protocolKind == .smb
                        ? "NAS 拒绝了当前用户名或密码（Samba 认证未通过）。"
                        : "WebDAV 服务器拒绝了当前用户名或密码。",
                    suggestion: protocolKind == .smb
                        ? "请确认输入的是 NAS 的 Samba 密码（而非 SSH 密钥或系统登录密码），并检查域设置。"
                        : "请检查 WebDAV 账号密码，若使用 Alist / 群晖请确认已为该账号开启 WebDAV 权限。"
                )
            case .localNetworkPermissionDenied:
                return NASDiagnosticContent(
                    tone: .error,
                    title: "缺少本地网络访问权限",
                    detail: "系统当前禁止 AetherFilm 访问局域网设备。",
                    suggestion: "请前往「系统设置 > 隐私与安全性 > 本地网络」，开启 AetherFilm 权限后重试。"
                )
            case .shareNotFound:
                return NASDiagnosticContent(
                    tone: .error,
                    title: "找不到该共享目录",
                    detail: "服务器已连通，但指定的共享名称不存在或不可见。",
                    suggestion: "请点击「自动发现共享目录」选择可用共享，或核对共享名称拼写与大小写。"
                )
            case .guestAccessDenied:
                return NASDiagnosticContent(
                    tone: .warning,
                    title: "该共享目录不允许访客访问",
                    detail: "NAS 已关闭此共享的匿名/访客权限。",
                    suggestion: "请将登录方式切换为「账号密码」，并输入有权限访问的 NAS 账号。"
                )
            case .connectionFailed:
                return NASDiagnosticContent(
                    tone: .error,
                    title: "无法连接服务器或端口未开放",
                    detail: protocolKind == .smb
                        ? "无法建立到 SMB 端口的网络连接。"
                        : "无法建立到 WebDAV 服务的网络连接。",
                    suggestion: protocolKind == .smb
                        ? "请确认服务器 IP、端口（默认 445）以及 NAS 上的 SMB 服务已开启。"
                        : "请确认服务器 IP、端口（如 5005/5006/5244）及 HTTPS 开关设置正确。"
                )
            case .timedOut:
                return NASDiagnosticContent(
                    tone: .error,
                    title: "NAS 响应超时",
                    detail: "服务器在限定时间内未返回响应。",
                    suggestion: "请确认当前设备与 NAS 处于同一局域网，且防火墙未拦截对应端口。"
                )
            case .encryptedConnectionFailed:
                return NASDiagnosticContent(
                    tone: .error,
                    title: "SMB3 加密连接失败",
                    detail: "未能与服务器协商加密会话。",
                    suggestion: "请确认 NAS 支持 SMB3 加密，或在「高级选项」中关闭「要求 SMB 3 加密」后重试。"
                )
            case .encryptedShareDiscoveryUnavailable:
                return shareDiscoveryFallback(for: smbError)
            case .permissionDenied:
                return NASDiagnosticContent(
                    tone: .error,
                    title: "目录访问权限不足",
                    detail: "当前账号没有权限读取目标共享或起始目录。",
                    suggestion: "请在 NAS 控制台为该账号授予目标文件夹的只读权限。"
                )
            case .notFound:
                return NASDiagnosticContent(
                    tone: .error,
                    title: "目录或路径不存在",
                    detail: "指定的共享目录或起始路径未找到。",
                    suggestion: protocolKind == .smb
                        ? "请核对「共享名称」与「起始目录」，或先留空起始目录测试根目录。"
                        : "请核对 WebDAV 路径（例如 dav 或 dav/Movies）。"
                )
            case .invalidResponse:
                return NASDiagnosticContent(
                    tone: .error,
                    title: "服务器返回了无法解析的响应",
                    detail: protocolKind == .webdav
                        ? "目标地址可能不是标准 WebDAV 入口，或返回了 HTML 登录页。"
                        : "NAS 返回了异常的文件列表数据。",
                    suggestion: protocolKind == .webdav
                        ? "请确认路径包含 WebDAV 前缀（如 Alist 通常为 /dav）并核对 HTTPS 设置。"
                        : "请稍后重试或检查 NAS 的 SMB 服务状态。"
                )
            }
        }

        if let filmError = error as? FilmError {
            switch filmError {
            case .invalidConnection:
                return NASDiagnosticContent(
                    tone: .warning,
                    title: "连接参数不完整",
                    detail: "请检查服务器地址、端口（1–65535）及必填项。",
                    suggestion: nil
                )
            case .invalidPath:
                return NASDiagnosticContent(
                    tone: .warning,
                    title: "目录路径格式无效",
                    detail: "起始目录不能包含上级跳转或非法字符。",
                    suggestion: "请使用相对路径，例如 Movies 或 dav/Videos。"
                )
            default:
                break
            }
        }

        return NASDiagnosticContent(
            tone: .error,
            title: error.localizedDescription,
            detail: nil,
            suggestion: nil
        )
    }
}

/// 适配 Liquid Glass 与「降低透明度」的 NAS 内联状态/诊断横幅。
struct NASDiagnosticBanner: View {
    let content: NASDiagnosticContent

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: content.tone.symbolName)
                .font(.body.weight(.semibold))
                .foregroundStyle(content.tone.tintColor)
                .accessibilityHidden(true)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(content.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let ms = content.latencyMilliseconds {
                        Text("\(ms) ms")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(content.tone.tintColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(content.tone.tintColor.opacity(0.14), in: Capsule())
                    }
                }

                if let detail = content.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let suggestion = content.suggestion, !suggestion.isEmpty {
                    Text(suggestion)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(bannerBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    content.tone.tintColor.opacity(reduceTransparency ? 0.55 : 0.28),
                    lineWidth: 1
                )
        )
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var bannerBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        if reduceTransparency {
            shape.fill(content.tone.tintColor.opacity(0.12))
                .background(.regularMaterial, in: shape)
        } else {
            shape.fill(content.tone.tintColor.opacity(0.10))
        }
    }
}
