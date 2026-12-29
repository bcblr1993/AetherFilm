import FilmDomain
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct LibraryBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

/// 媒体库浏览布局模式（持久化在 UI 层的 `@AppStorage("browseLayout")`，默认 `.list`）。
enum MediaBrowseLayout: String, CaseIterable, Sendable {
    case list
    case grid

    var toggleLabel: String {
        switch self {
        case .list: "切换为卡片网格"
        case .grid: "切换为列表视图"
        }
    }

    var toggleSymbol: String {
        switch self {
        case .list: "square.grid.2x2"
        case .grid: "list.bullet"
        }
    }

    var toggled: MediaBrowseLayout {
        self == .list ? .grid : .list
    }
}

/// NAS 目录面包屑分段。
struct NASBreadcrumbSegment: Identifiable, Hashable, Sendable {
    let title: String
    let path: String
    let isRoot: Bool
    var id: String { isRoot ? "__root__" : path }
}

extension MediaItem {
    /// 解析后的干净展示标题（若包含年份且标题未含年份则附加年份）。
    var displayCleanTitle: String {
        guard !isDirectory else { return name }
        let meta = metadata
        let base = meta.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let primary = base.isEmpty ? title : base
        if let year = meta.year {
            let yearText = String(year)
            if !primary.contains(yearText) {
                return "\(primary) (\(yearText))"
            }
        }
        return primary
    }

    /// 格式徽章文本（如 `MP4`、`MKV`、`STREAM`）。
    var formatBadgeText: String {
        if isDirectStream { return "STREAM" }
        let ext = fileExtension.uppercased()
        return ext.isEmpty ? "VIDEO" : ext
    }

    /// 供行视图与卡片视图共用的文件大小与观看进度摘要。
    func progressSummary(progress: PlaybackProgress?) -> String {
        if isDirectory { return "文件夹" }
        var parts: [String] = []
        if let size {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if let progress {
            if progress.isWatched {
                parts.append("已看")
            } else if progress.position > 0 {
                let position = PlaybackTimeLabel.string(progress.position)
                if progress.duration > 0 {
                    parts.append("已看 \(position) / \(PlaybackTimeLabel.string(progress.duration))")
                } else {
                    parts.append("已看 \(position)")
                }
            }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 供 VoiceOver 与 XCUITest 使用的辅助功能值：始终包含大写格式（如 `MP4`），已看时包含「已看」。
    func accessibilityDetail(progress: PlaybackProgress?) -> String {
        if isDirectory { return "文件夹" }
        let format = formatBadgeText
        let summary = progressSummary(progress: progress)
        guard let progress else {
            return summary.isEmpty ? format : format + "，" + summary
        }
        if progress.isWatched {
            return summary.isEmpty ? "已看完，\(format)" : "已看完，\(format)，\(summary)"
        }
        if progress.duration > 0, progress.position > 0 {
            return "已观看 \(Int(progress.fraction * 100))%，\(format)，\(summary)"
        }
        return summary.isEmpty ? format : format + "，" + summary
    }
}

extension PlaybackProgress {
    /// 剩余观看分钟文本，用于「继续观看」卡片角标。
    var remainingMinutesText: String? {
        guard duration > 0, position < duration else { return nil }
        let remainingSeconds = max(0, duration - position)
        let minutes = Int(ceil(remainingSeconds / 60))
        if minutes <= 1 {
            return "剩余 1 分钟"
        }
        return "剩余 \(minutes) 分钟"
    }
}

extension AppStore {
    /// 当前远程 NAS 源的可点击路径面包屑列表（从 `rootPath` 开始）。
    var nasBreadcrumbSegments: [NASBreadcrumbSegment] {
        guard let source = activeRemoteSource else { return [] }
        let rootParts = source.rootPath.split(separator: "/").map(String.init)
        let currentParts = currentPath.split(separator: "/").map(String.init)
        let rootLabel = selectedConnection?.share.isEmpty == false ? "共享根目录" : "根目录"
        var segments: [NASBreadcrumbSegment] = [
            NASBreadcrumbSegment(title: rootLabel, path: source.rootPath, isRoot: true)
        ]
        guard currentParts.count > rootParts.count else { return segments }
        var accumulated = rootParts
        for part in currentParts.dropFirst(rootParts.count) {
            accumulated.append(part)
            segments.append(
                NASBreadcrumbSegment(
                    title: part,
                    path: accumulated.joined(separator: "/"),
                    isRoot: false
                )
            )
        }
        return segments
    }

    /// 常用目录芯片的简短显示名称。
    func favoriteDirectoryLabel(for path: String) -> String {
        if let last = path.split(separator: "/").last, !last.isEmpty {
            return String(last)
        }
        if let smb = selectedConnection {
            return smb.share
        }
        if let dav = selectedWebDAVConnection {
            return dav.name
        }
        return "根目录"
    }
}
