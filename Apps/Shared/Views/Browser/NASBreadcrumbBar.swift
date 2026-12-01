import FilmDomain
import SwiftUI

/// NAS 可点击路径面包屑、常用目录快捷芯片与可关闭的筛选状态条。
struct NASBreadcrumbBar: View {
    let isRemoteSource: Bool
    let canGoUp: Bool
    let isLoading: Bool
    let currentPath: String
    let segments: [NASBreadcrumbSegment]
    let favoriteDirectories: [String]
    let favoriteLabel: (String) -> String
    let watchFilter: MediaWatchFilter
    let onGoUp: () -> Void
    let onBrowse: (String) -> Void
    let onClearFilter: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isRemoteSource && (!segments.isEmpty || canGoUp) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if canGoUp {
                            Button(action: onGoUp) {
                                Label("上一级", systemImage: "arrow.up")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                            .disabled(isLoading)
                            .accessibilityLabel("返回上一级目录")
                            .accessibilityIdentifier("browser.up")
                        }

                        ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                            if index > 0 {
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            let isCurrent = index == segments.count - 1
                            Button {
                                onBrowse(segment.path)
                            } label: {
                                HStack(spacing: 4) {
                                    if segment.isRoot {
                                        Image(systemName: "externaldrive")
                                            .font(.caption2)
                                            .accessibilityHidden(true)
                                    }
                                    Text(segment.title)
                                        .font(.caption.weight(isCurrent ? .semibold : .regular))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .foregroundStyle(isCurrent ? .primary : .secondary)
                                .adaptiveGlassCapsule(isProminent: isCurrent)
                            }
                            .buttonStyle(.plain)
                            .disabled(isLoading || isCurrent)
                            .accessibilityLabel(segment.isRoot ? "前往\(segment.title)" : "前往目录 \(segment.title)")
                            .accessibilityIdentifier(segment.isRoot ? "browser.breadcrumb.root" : "browser.breadcrumb.\(index)")
                        }
                    }
                    .padding(.vertical, 1)
                }
                .accessibilityIdentifier("browser.breadcrumbs")
            }

            if (isRemoteSource && !favoriteDirectories.isEmpty) || watchFilter != .all {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if watchFilter != .all {
                            Button(action: onClearFilter) {
                                HStack(spacing: 4) {
                                    Image(systemName: "line.3.horizontal.decrease")
                                        .font(.caption2)
                                        .accessibilityHidden(true)
                                    Text("筛选：\(watchFilter.label)")
                                        .font(.caption.weight(.medium))
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .accessibilityHidden(true)
                                }
                                .foregroundStyle(AetherTheme.brandAccent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .adaptiveGlassCapsule(isProminent: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("清除筛选：\(watchFilter.label)")
                            .accessibilityIdentifier("browser.activeFilterChip")
                        }

                        if isRemoteSource {
                            ForEach(favoriteDirectories, id: \.self) { path in
                                let isActive = path == currentPath
                                let title = favoriteLabel(path)
                                Button {
                                    onBrowse(path)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "star.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.yellow)
                                            .accessibilityHidden(true)
                                        Text(title)
                                            .font(.caption.weight(isActive ? .semibold : .regular))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(isActive ? .primary : .secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .adaptiveGlassCapsule(isProminent: isActive)
                                }
                                .buttonStyle(.plain)
                                .disabled(isLoading)
                                .accessibilityLabel("常用目录：\(title)")
                                .accessibilityIdentifier("browser.favoriteChip." + (path.isEmpty ? "root" : path))
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
    }
}
