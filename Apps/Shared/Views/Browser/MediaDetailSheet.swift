import SwiftUI
import FilmDomain

struct MediaDetailSheet: View {
    let item: MediaItem
    @Bindable var store: AppStore
    let onPlay: () -> Void
    let onDismiss: () -> Void

    @State private var nfo: NFOMetadata?
    @State private var isLoadingNFO = false

    private var metadata: MediaMetadata { item.metadata }
    private var progress: PlaybackProgress? { store.progress(for: item) }
    private var isFavorite: Bool { store.isFavorite(item) }
    private var isDownloaded: Bool { store.isDownloadedOffline(item) }
    private var downloadProgress: Double? { store.activeDownloadProgress[item.id] }

    private var displayTitle: String {
        if let title = nfo?.title, !title.isEmpty { return title }
        return item.displayCleanTitle
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    heroCard

                    actionRow

                    if let plot = nfo?.plot, !plot.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("简介")
                                .font(.headline)
                            Text(plot)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    metadataDetailsCard
                }
                .padding(20)
            }
            .navigationTitle("影片详情")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: onDismiss)
                        .accessibilityIdentifier("detail.done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 500)
        #endif
        .task(id: item.id) {
            nfo = store.nfoMetadata(for: item)
            if nfo == nil {
                isLoadingNFO = true
                nfo = await store.loadSidecarNFOIfAvailable(for: item)
                isLoadingNFO = false
            }
        }
    }

    private var heroCard: some View {
        ZStack(alignment: .bottomLeading) {
            AetherTheme.posterGradient(for: item.id)
                .frame(height: 170)
                .overlay(
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.68)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if let ep = metadata.episodeCode {
                        Text(ep)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(AetherTheme.brandAccent.opacity(0.85), in: Capsule())
                    }
                    if let rating = nfo?.rating {
                        Label(String(format: "%.1f", rating), systemImage: "star.fill")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.yellow)
                    }
                    if let runtime = nfo?.runtimeMinutes {
                        Text("\(runtime) 分钟")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    if isDownloaded {
                        Label("已离线缓存", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                }
                Text(displayTitle)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .accessibilityIdentifier("detail.title")

                if let original = nfo?.originalTitle, !original.isEmpty, original != displayTitle {
                    Text(original)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }

                let badges = metadata.badges
                if !badges.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(badges, id: \.self) { badge in
                                MetadataBadgeView(badge)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var actionRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    onDismiss()
                    onPlay()
                } label: {
                    Label(progress?.canContinue == true ? "继续播放" : "立即播放", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(AetherTheme.brandAccent)
                .accessibilityIdentifier("detail.play")

                Button {
                    Task { await store.toggleFavorite(item) }
                } label: {
                    Label(isFavorite ? "已收藏" : "收藏", systemImage: isFavorite ? "star.fill" : "star")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("detail.favorite")

                Button {
                    Task {
                        if progress?.isWatched == true {
                            await store.clearProgress(item)
                            await store.syncMediaServerWatched(item, watched: false)
                        } else {
                            await store.markWatched(item)
                            await store.syncMediaServerWatched(item, watched: true)
                        }
                    }
                } label: {
                    Label(progress?.isWatched == true ? "标为未看" : "标为已看",
                          systemImage: progress?.isWatched == true ? "checkmark.circle.fill" : "checkmark.circle")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("detail.watched")
            }

            if item.sourceID != nil {
                if let fraction = downloadProgress {
                    HStack(spacing: 10) {
                        ProgressView(value: fraction)
                        Text("\(Int((fraction * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button("取消") {
                            store.cancelOfflineDownload(item)
                        }
                        .buttonStyle(.bordered)
                    }
                } else if isDownloaded {
                    Button(role: .destructive) {
                        Task { await store.deleteOfflineDownload(item) }
                    } label: {
                        Label("删除本地离线副本（保留远端原文件）", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("detail.deleteDownload")
                } else {
                    Button {
                        Task { await store.downloadForOffline(item) }
                    } label: {
                        Label("离线下载到本机", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("detail.download")
                }
            }
        }
    }

    private var metadataDetailsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("文件与演职信息")
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                detailLine("文件名", value: item.name)
                if let size = item.size {
                    detailLine("文件大小", value: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                }
                if let year = nfo?.year ?? metadata.year {
                    detailLine("年份", value: String(year))
                }
                if let genres = nfo?.genres, !genres.isEmpty {
                    detailLine("类型", value: genres.joined(separator: " / "))
                }
                if let directors = nfo?.directors, !directors.isEmpty {
                    detailLine("导演", value: directors.joined(separator: "、"))
                }
                if let actors = nfo?.actors, !actors.isEmpty {
                    detailLine("主演", value: actors.prefix(6).joined(separator: "、"))
                }
                if let studio = nfo?.studio, !studio.isEmpty {
                    detailLine("制片方", value: studio)
                }
                if isLoadingNFO {
                    ProgressView("正在读取同目录 NFO 信息…")
                        .font(.caption)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .adaptiveGlassCard(cornerRadius: 12)
        }
    }

    private func detailLine(_ label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
