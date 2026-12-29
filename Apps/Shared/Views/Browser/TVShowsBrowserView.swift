import SwiftUI
import FilmDomain

struct TVShowsBrowserView: View {
    let shows: [TVShowGroup]
    let store: AppStore
    let onPlay: (MediaItem) -> Void
    let onInspect: (MediaItem) -> Void

    @State private var selectedSeasons: [String: Int] = [:]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(shows) { show in
                    showCard(show)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .accessibilityIdentifier("browser.tvShowsList")
    }

    private func showCard(_ show: TVShowGroup) -> some View {
        let activeSeasonNumber = selectedSeasons[show.id] ?? show.seasons.first?.seasonNumber ?? 1
        let activeSeason = show.seasons.first(where: { $0.seasonNumber == activeSeasonNumber }) ?? show.seasons.first
        let unwatched = show.unwatchedCount(progress: store.snapshot.progress)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AetherTheme.posterGradient(for: show.id))
                    .frame(width: 54, height: 72)
                    .overlay(
                        Image(systemName: "tv")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.85))
                    )
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    Text(show.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text("\(show.seasons.count) 季 · 共 \(show.totalEpisodes) 集 · 未看 \(unwatched) 集")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 8)

                if let nextEp = show.nextUnwatchedEpisode(progress: store.snapshot.progress) {
                    Button {
                        onPlay(nextEp)
                    } label: {
                        Label(nextEp.metadata.episodeCode ?? "播放", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AetherTheme.brandAccent)
                    .accessibilityLabel("播放 \(show.title) \(nextEp.metadata.episodeCode ?? "")")
                }
            }

            if show.seasons.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(show.seasons) { season in
                            let selected = season.seasonNumber == activeSeason?.seasonNumber
                            Button(season.title) {
                                selectedSeasons[show.id] = season.seasonNumber
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .adaptiveGlassCapsule(isProminent: selected)
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if let season = activeSeason {
                VStack(spacing: 6) {
                    ForEach(season.episodes) { episode in
                        Button {
                            onPlay(episode)
                        } label: {
                            MediaRowView(
                                item: episode,
                                progress: store.progress(for: episode),
                                isFavorite: store.isFavorite(episode)
                            )
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("影片详情", systemImage: "info.circle") { onInspect(episode) }
                            Button(store.isFavorite(episode) ? "取消收藏" : "加入收藏",
                                   systemImage: store.isFavorite(episode) ? "star.slash" : "star") {
                                Task { await store.toggleFavorite(episode) }
                            }
                            Button("标记为已看", systemImage: "checkmark.circle") {
                                Task { await store.markWatched(episode) }
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .adaptiveGlassCard(cornerRadius: 16)
    }
}
