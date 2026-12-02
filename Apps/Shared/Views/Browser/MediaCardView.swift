import FilmDomain
import SwiftUI

/// 16:9 影院海报网格卡片（高度严格控制在 <= 165pt，确保 620×440 窄窗口不裁切）。
struct MediaCardView: View {
    let item: MediaItem
    var progress: PlaybackProgress?
    var isFavorite = false

    var body: some View {
        let meta = item.metadata
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                if item.isDirectory {
                    LinearGradient(
                        colors: [
                            AetherTheme.brandAccent.opacity(0.24),
                            AetherTheme.brandAccent.opacity(0.10)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "folder.fill")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(AetherTheme.brandAccent)
                        .accessibilityHidden(true)
                } else {
                    AetherTheme.posterGradient(for: item.id)

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.55)],
                        startPoint: .top,
                        endPoint: .bottom
                    )

                    Image(systemName: progress?.isWatched == true ? "checkmark.circle.fill" : "play.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .padding(8)
                        .background(.black.opacity(0.32), in: Circle())
                        .accessibilityHidden(true)

                    VStack {
                        HStack(alignment: .top, spacing: 4) {
                            if let episode = meta.episodeCode {
                                MetadataBadgeView(episode, kind: .episode, compact: true)
                            } else {
                                Text(item.formatBadgeText)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(.black.opacity(0.52), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            Spacer(minLength: 4)
                            if isFavorite {
                                Image(systemName: "star.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.yellow)
                                    .padding(4)
                                    .background(.black.opacity(0.45), in: Circle())
                                    .accessibilityHidden(true)
                            } else if progress?.isWatched == true {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.white)
                                    .padding(3)
                                    .background(AetherTheme.brandAccent.opacity(0.85), in: Circle())
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(7)

                        Spacer()

                        if let progress, progress.canContinue, progress.duration > 0 {
                            GeometryReader { proxy in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(.white.opacity(0.28))
                                    Capsule()
                                        .fill(AetherTheme.brandAccent)
                                        .frame(width: max(6, proxy.size.width * progress.fraction))
                                }
                            }
                            .frame(height: 3)
                            .padding(.horizontal, 7)
                            .padding(.bottom, 6)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 92)
            .clipped()

            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayCleanTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if item.isDirectory {
                    Text("文件夹")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    HStack(spacing: 4) {
                        MetadataBadgeView(item.formatBadgeText, kind: .format, compact: true)
                        if let hdr = meta.hdrFormat {
                            MetadataBadgeView(hdr, kind: .hdr, compact: true)
                                .accessibilityHidden(true)
                        }
                        if let res = meta.resolution {
                            MetadataBadgeView(res, kind: .resolution, compact: true)
                                .accessibilityHidden(true)
                        } else if let audio = meta.audioCodec {
                            MetadataBadgeView(audio, kind: .audio, compact: true)
                                .accessibilityHidden(true)
                        }
                    }

                    let summary = item.progressSummary(progress: progress)
                    if !summary.isEmpty {
                        Text(summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: 162, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .adaptiveGlassCard(cornerRadius: 12)
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.isDirectory ? item.name + "，文件夹" : item.displayCleanTitle)
        .accessibilityValue(item.accessibilityDetail(progress: progress))
        .accessibilityIdentifier("media.row." + item.id)
    }
}
