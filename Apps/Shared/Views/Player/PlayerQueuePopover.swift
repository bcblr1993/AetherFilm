import SwiftUI
import FilmDomain

struct PlayerQueuePopover: View {
    let currentItem: MediaItem
    let store: AppStore
    let onSelect: (MediaItem) -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var queueItems: [MediaItem] {
        let items = store.playbackQueue
        return items.isEmpty ? [currentItem] : items
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Text("播放队列")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成", action: onDismiss)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .accessibilityLabel("完成")
                    .accessibilityIdentifier("player.queue.done")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            List {
                ForEach(queueItems) { entry in
                    queueRow(entry)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(reduceTransparency ? .automatic : .hidden)
            .accessibilityLabel("播放队列")
            .accessibilityIdentifier("player.queue.list")
        }
        .tint(AppStore.playerAccentColor)
        .frame(width: 340, height: 420)
        #else
        NavigationStack {
            List {
                ForEach(queueItems) { entry in
                    queueRow(entry)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(reduceTransparency ? .automatic : .hidden)
            .accessibilityIdentifier("player.queue.list")
            .navigationTitle("播放队列")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: onDismiss)
                        .accessibilityIdentifier("player.queue.done")
                }
            }
        }
        .tint(AppStore.playerAccentColor)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .modifier(QueueBackgroundModifier(reduceTransparency: reduceTransparency))
        #endif
    }

    private func queueRow(_ entry: MediaItem) -> some View {
        let isCurrent = entry.id == currentItem.id
        let metadata = entry.metadata
        let progress = store.progress(for: entry)

        return Button {
            onSelect(entry)
            onDismiss()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if isCurrent {
                        Image(systemName: "waveform")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(AppStore.playerAccentColor)
                            .accessibilityHidden(true)
                    }

                    Text(metadata.cleanTitle)
                        .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    Spacer(minLength: 4)

                    if let episodeCode = metadata.episodeCode {
                        Text(episodeCode)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(AppStore.playerAccentColor.opacity(0.2), in: Capsule())
                            .foregroundStyle(AppStore.playerAccentColor)
                    }
                }

                HStack(spacing: 8) {
                    if isCurrent {
                        Text("正在播放")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(AppStore.playerAccentColor)
                    } else if progress?.isWatched == true {
                        Text("已看完")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if let progress, progress.canContinue {
                        Text("已看 \(AppStore.formatPlaybackTime(progress.position))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else {
                        Text(entry.fileExtension.uppercased())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if let resolution = metadata.resolution {
                        Text(resolution)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if let progress, progress.fraction > 0 {
                    ProgressView(value: progress.isWatched ? 1 : progress.fraction)
                        .progressViewStyle(.linear)
                        .tint(isCurrent ? AppStore.playerAccentColor : .secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel(for: entry, isCurrent: isCurrent, progress: progress))
        .accessibilityIdentifier("player.queue.item.\(entry.id)")
    }

    private func accessibilityLabel(for entry: MediaItem, isCurrent: Bool, progress: PlaybackProgress?) -> String {
        var parts = [entry.metadata.cleanTitle]
        if let code = entry.metadata.episodeCode { parts.append(code) }
        if isCurrent {
            parts.append("正在播放")
        } else if progress?.isWatched == true {
            parts.append("已看完")
        }
        return parts.joined(separator: "，")
    }
}

#if !os(macOS)
private struct QueueBackgroundModifier: ViewModifier {
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
        } else {
            content.presentationBackground(.ultraThinMaterial)
        }
    }
}
#endif
