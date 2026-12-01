import FilmDomain
import SwiftUI

/// 「本地文件」顶部的水平「继续观看」电影海报卡片货架。
struct ContinueWatchingShelfView: View {
    let items: [MediaItem]
    let progressForItem: (MediaItem) -> PlaybackProgress?
    let onPlay: (MediaItem) -> Void
    let onSeeAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("继续观看", systemImage: "play.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                Button("查看全部", action: onSeeAll)
                    .font(.subheadline.weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(AetherTheme.brandAccent)
                    .accessibilityLabel("查看全部继续观看")
                    .accessibilityIdentifier("continue.shelf.seeAll")
            }
            .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(items) { item in
                        ContinueWatchingCard(
                            item: item,
                            progress: progressForItem(item),
                            onPlay: { onPlay(item) }
                        )
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("继续观看")
        .accessibilityIdentifier("continue.shelf")
    }
}

private struct ContinueWatchingCard: View {
    let item: MediaItem
    let progress: PlaybackProgress?
    let onPlay: () -> Void

    var body: some View {
        let meta = item.metadata
        Button(action: onPlay) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    AetherTheme.posterGradient(for: item.id)

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.55)],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    Image(systemName: "play.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(9)
                        .background(.black.opacity(0.35), in: Circle())
                        .accessibilityHidden(true)

                    VStack {
                        HStack(alignment: .top, spacing: 6) {
                            if let episode = meta.episodeCode {
                                MetadataBadgeView(episode, kind: .episode, compact: true)
                            }
                            Spacer(minLength: 4)
                            if let remaining = progress?.remainingMinutesText {
                                Text(remaining)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.black.opacity(0.55), in: Capsule())
                            }
                        }
                        .padding(8)

                        Spacer()

                        if let progress, progress.duration > 0 {
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(.white.opacity(0.28))
                                    Capsule()
                                        .fill(AetherTheme.brandAccent)
                                        .frame(width: max(6, proxy.size.width * progress.fraction))
                                }
                            }
                            .frame(height: 3.5)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 7)
                        }
                    }
                }
                .frame(width: 210, height: 108)
                .clipped()

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.displayCleanTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(captionText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(width: 210, alignment: .leading)
            }
            .frame(width: 210)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .adaptiveGlassCard(cornerRadius: 14)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.displayCleanTitle)
        .accessibilityValue(item.accessibilityDetail(progress: progress))
        .accessibilityHint("继续播放视频")
        .accessibilityIdentifier("continue.card." + item.id)
    }

    private var captionText: String {
        if let progress, progress.position > 0 {
            if progress.duration > 0 {
                return "\(PlaybackTimeLabel.string(progress.position)) / \(PlaybackTimeLabel.string(progress.duration))"
            }
            return "已看 \(PlaybackTimeLabel.string(progress.position))"
        }
        return item.formatBadgeText
    }
}
