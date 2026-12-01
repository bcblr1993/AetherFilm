import FilmDomain
import SwiftUI

struct MediaRowView: View {
    let item: MediaItem
    var progress: PlaybackProgress?
    var isFavorite = false
    @ScaledMetric(relativeTo: .title2) private var iconWidth = 32

    var body: some View {
        let meta = item.metadata
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: iconName)
                .font(.title2)
                .foregroundStyle(iconColor)
                .frame(width: iconWidth)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.displayCleanTitle)
                        .font(.body.weight(.medium))
                        .lineLimit(2)

                    if !item.isDirectory, let episode = meta.episodeCode {
                        MetadataBadgeView(episode, kind: .episode, compact: true)
                            .accessibilityHidden(true)
                    }
                }

                if item.isDirectory {
                    Text("文件夹")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    MetadataBadgeStrip(
                        formatText: item.formatBadgeText,
                        metadata: meta,
                        includeEpisode: false,
                        maxTechBadges: 4
                    )

                    let summary = item.progressSummary(progress: progress)
                    if !summary.isEmpty {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }

                if let progress, progress.canContinue, progress.duration > 0 {
                    ProgressView(value: progress.fraction)
                        .progressViewStyle(.linear)
                        .tint(AetherTheme.brandAccent)
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
            }

            Spacer(minLength: 4)

            if isFavorite && !item.isDirectory {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
                    .accessibilityHidden(true)
            }

            if item.isDirectory {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            } else if progress?.isWatched == true {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.isDirectory ? item.name + "，文件夹" : item.displayCleanTitle)
        .accessibilityValue(item.accessibilityDetail(progress: progress))
        .accessibilityIdentifier("media.row." + item.id)
    }

    private var iconName: String {
        if item.isDirectory { return "folder.fill" }
        if progress?.canContinue == true || progress?.isWatched == true { return "play.rectangle.fill" }
        return "play.rectangle"
    }

    private var iconColor: Color {
        if item.isDirectory || progress?.canContinue == true { return AetherTheme.brandAccent }
        return .secondary
    }
}

enum PlaybackTimeLabel {
    static func string(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(min(seconds, Double(Int.max / 2)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        let secondsText = seconds < 10 ? "0\(seconds)" : "\(seconds)"
        if hours > 0 {
            let minutesText = minutes < 10 ? "0\(minutes)" : "\(minutes)"
            return "\(hours):\(minutesText):\(secondsText)"
        }
        return "\(minutes):\(secondsText)"
    }
}
