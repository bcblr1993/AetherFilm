import SwiftUI
import FilmDomain
#if os(macOS)
import AppKit
#endif

struct PlayerHeaderHUD: View {
    let item: MediaItem
    let queueCount: Int
    var isPinnedOnTop: Bool = false
    let onClose: () -> Void
    var onLock: () -> Void = {}
    var onTogglePin: () -> Void = {}
    let onOpenQueue: () -> Void
    let onOpenOptions: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var metadata: MediaMetadata { item.metadata }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.glass)
                .help("关闭播放器 (Esc)")
                .keyboardShortcut(.escape, modifiers: [])
                .accessibilityLabel("关闭播放器")
                .accessibilityIdentifier("player.close")

                HStack(spacing: 8) {
                    Text(metadata.cleanTitle)
                        .font(.headline)
                        .lineLimit(1)
                        .accessibilityIdentifier("player.title")

                    if let episodeCode = metadata.episodeCode {
                        Text(episodeCode)
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(AppStore.playerAccentColor.opacity(0.28), in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(AppStore.playerAccentColor.opacity(0.55), lineWidth: 0.75)
                            )
                            .accessibilityIdentifier("player.episodeCode")
                    }
                }
                .foregroundStyle(.white)

                Spacer(minLength: 0)

                #if os(iOS)
                Button(action: onLock) {
                    Image(systemName: "lock.open")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.glass)
                .accessibilityLabel("锁定触控")
                .accessibilityIdentifier("player.lock")
                #else
                Button(action: onTogglePin) {
                    Image(systemName: isPinnedOnTop ? "pin.fill" : "pin")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.glass)
                .help(isPinnedOnTop ? "取消窗口置顶" : "窗口置顶播放")
                .accessibilityLabel(isPinnedOnTop ? "取消窗口置顶" : "窗口置顶播放")
                .accessibilityIdentifier("player.pinOnTop")
                #endif

                Button(action: onOpenQueue) {
                    Image(systemName: "list.bullet")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.glass)
                .help(queueCount > 1 ? "播放队列 (\(queueCount))" : "播放队列")
                .accessibilityLabel("播放队列")
                .accessibilityValue(queueCount > 0 ? "\(queueCount)项" : "")
                .accessibilityIdentifier("player.queue")

                Button(action: onOpenOptions) {
                    Image(systemName: "slider.horizontal.3")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.glass)
                .help("字幕、音轨与播放设置")
                .accessibilityLabel("字幕、音轨与播放设置")
                .accessibilityIdentifier("player.options")
            }
            .padding(12)
            .modifier(PlayerGlassSurface(cornerRadius: 22, reduceTransparency: reduceTransparency))
        }
    }
}

struct PlayerContextualPillsView: View {
    let showSkipIntro: Bool
    var introSkipSeconds: Int = 85
    let nextUpItem: MediaItem?
    let onSkipIntro: () -> Void
    let onPlayNextUp: (MediaItem) -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if showSkipIntro || nextUpItem != nil {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    if showSkipIntro {
                        Button(action: onSkipIntro) {
                            Label("跳过片头 +\(introSkipSeconds)s", systemImage: "forward.end.alt.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)
                        .modifier(PlayerGlassSurface(cornerRadius: 18, reduceTransparency: reduceTransparency))
                        .accessibilityLabel("跳过片头 \(introSkipSeconds) 秒")
                        .accessibilityIdentifier("player.floatingSkipIntro")
                    }

                    Spacer(minLength: 0)

                    if let next = nextUpItem {
                        let nextTitle = next.metadata.episodeCode.map { "\($0) · \(next.metadata.cleanTitle)" } ?? next.metadata.cleanTitle
                        Button {
                            onPlayNextUp(next)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "play.circle.fill")
                                    .foregroundStyle(AppStore.playerAccentColor)
                                Text("下一集：\(nextTitle)")
                                    .lineLimit(1)
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(.plain)
                        .modifier(PlayerGlassSurface(cornerRadius: 18, reduceTransparency: reduceTransparency))
                        .accessibilityLabel("播放下一集 \(nextTitle)")
                        .accessibilityIdentifier("player.upNextBanner")
                    }
                }
            }
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }
}

struct PlayerBottomHUD: View {
    let item: MediaItem
    let store: AppStore
    let player: FilmPlayer
    let subtitles: [MediaItem]
    let skipStep: Double
    let availableWidth: CGFloat
    @Binding var isScrubbing: Bool
    @Binding var scrubPosition: Double
    @Binding var showsRemainingTime: Bool
    @Binding var preferredPlaybackRate: Double
    let onRevealControls: () -> Void
    let onSkipBackward: () -> Void
    let onTogglePlayPause: () -> Void
    let onSkipForward: () -> Void
    let onPlayPrevious: () -> Void
    let onPlayNext: () -> Void
    let onSelectExternalSubtitle: (MediaItem) -> Void
    let onImportSubtitle: () -> Void
    var onToggleFullscreen: () -> Void = {}

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var canSeek: Bool {
        player.isSeekable && player.duration > 0
    }

    private var displayedPosition: Double {
        isScrubbing ? scrubPosition : player.position
    }

    private var skipSeconds: Int {
        Int(skipStep.rounded())
    }

    private var backwardSymbol: String {
        switch skipSeconds {
        case 5: "gobackward.5"
        case 15: "gobackward.15"
        case 30: "gobackward.30"
        default: "gobackward.10"
        }
    }

    private var forwardSymbol: String {
        switch skipSeconds {
        case 5: "goforward.5"
        case 15: "goforward.15"
        case 30: "goforward.30"
        default: "goforward.10"
        }
    }

    private var durationLabelText: String {
        if showsRemainingTime, player.duration > 0 {
            let remaining = max(0, player.duration - displayedPosition)
            return "-" + AppStore.formatPlaybackTime(remaining)
        }
        return AppStore.formatPlaybackTime(player.duration)
    }

    private enum ControlsLayoutTier {
        case stacked
        case compactRow
        case centeredRow
    }

    private var controlsLayoutTier: ControlsLayoutTier {
        if availableWidth < 500 { return .stacked }
        if availableWidth < 720 { return .compactRow }
        return .centeredRow
    }

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 10) {
                Slider(
                    value: Binding(
                        get: { displayedPosition },
                        set: { scrubPosition = $0 }
                    ),
                    in: 0...max(1, player.duration)
                ) { editing in
                    onRevealControls()
                    if editing { scrubPosition = player.position }
                    isScrubbing = editing
                    if !editing, canSeek { player.seek(scrubPosition) }
                }
                .disabled(!canSeek)
                .accessibilityLabel("播放进度")
                .accessibilityValue(AppStore.formatPlaybackTime(displayedPosition))
                .accessibilityIdentifier("player.seek")

                HStack {
                    Text(AppStore.formatPlaybackTime(displayedPosition))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .accessibilityIdentifier("player.time")
                    Spacer()
                    Text(durationLabelText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .accessibilityHint("轻点切换剩余时间")
                        .accessibilityIdentifier("player.duration")
                        .onTapGesture {
                            onRevealControls()
                            showsRemainingTime.toggle()
                        }
                }
                .font(.caption)

                Group {
                    switch controlsLayoutTier {
                    case .stacked:
                        VStack(spacing: 4) {
                            transportCluster
                            quickPillsCluster
                        }
                    case .compactRow:
                        HStack(spacing: 8) {
                            transportCluster
                            Spacer(minLength: 8)
                            quickPillsCluster
                        }
                    case .centeredRow:
                        ZStack {
                            transportCluster
                            HStack {
                                Spacer(minLength: 0)
                                quickPillsCluster
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
            }
            .padding(16)
            .modifier(PlayerGlassSurface(cornerRadius: 24, reduceTransparency: reduceTransparency))
        }
    }

    private var transportCluster: some View {
        HStack(spacing: 6) {
            if store.previousItem(before: item) != nil {
                Button(action: onPlayPrevious) {
                    Image(systemName: "backward.end.fill")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .help("上一个视频")
                .accessibilityLabel("上一个视频")
                .accessibilityIdentifier("player.previous")
            }

            Button(action: onSkipBackward) {
                Image(systemName: backwardSymbol)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(!canSeek)
            .help("后退 \(skipSeconds) 秒 (←)")
            .accessibilityLabel("后退 \(skipSeconds) 秒")
            .accessibilityIdentifier("player.skipBackward")
            .keyboardShortcut(.leftArrow, modifiers: [])

            Button(action: onTogglePlayPause) {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title2.weight(.semibold))
                    .frame(width: 48, height: 44)
                    .contentShape(Rectangle())
            }
            .help(player.isPlaying ? "暂停 (空格)" : "播放 (空格)")
            .accessibilityLabel(player.isPlaying ? "暂停" : "播放")
            .accessibilityValue(player.isPlaying ? "正在播放" : "已暂停")
            .accessibilityIdentifier("player.playPause")
            .keyboardShortcut(.space, modifiers: [])

            Button(action: onSkipForward) {
                Image(systemName: forwardSymbol)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(!canSeek)
            .help("前进 \(skipSeconds) 秒 (→)")
            .accessibilityLabel("前进 \(skipSeconds) 秒")
            .accessibilityIdentifier("player.skipForward")
            .keyboardShortcut(.rightArrow, modifiers: [])

            if store.nextItem(after: item) != nil {
                Button(action: onPlayNext) {
                    Image(systemName: "forward.end.fill")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .help("下一个视频")
                .accessibilityLabel("下一个视频")
                .accessibilityIdentifier("player.next")
            }
        }
        .font(.title3)
    }

    private var quickPillsCluster: some View {
        HStack(spacing: 4) {
            Menu {
                Section("字幕") {
                    Button {
                        onRevealControls()
                        player.selectSubtitle(nil)
                    } label: {
                        HStack {
                            Text("关闭字幕")
                            if player.selectedSubtitleID == nil {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    ForEach(player.subtitleTracks) { track in
                        Button {
                            onRevealControls()
                            player.selectSubtitle(track.id)
                        } label: {
                            HStack {
                                Text(track.name)
                                if player.selectedSubtitleID == track.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    ForEach(subtitles) { subtitle in
                        Button(AppStore.subtitleDisplayLabel(for: subtitle, video: item)) {
                            onRevealControls()
                            onSelectExternalSubtitle(subtitle)
                        }
                    }
                    Button("选择外置字幕…") {
                        onRevealControls()
                        onImportSubtitle()
                    }
                }
                if !player.audioTracks.isEmpty {
                    Section("音轨") {
                        ForEach(player.audioTracks) { track in
                            Button {
                                onRevealControls()
                                player.selectAudio(track.id)
                            } label: {
                                HStack {
                                    Text(track.name)
                                    if player.selectedAudioID == track.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: player.selectedSubtitleID != nil ? "captions.bubble.fill" : "captions.bubble")
                    .font(.subheadline)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .help("音轨与字幕")
            .accessibilityLabel("音轨与字幕")
            .accessibilityIdentifier("player.quickTracks")
            .simultaneousGesture(TapGesture().onEnded { onRevealControls() })

            Menu {
                ForEach(AppStore.supportedPlaybackRates, id: \.self) { rate in
                    Button(String(format: "%g×", rate)) {
                        onRevealControls()
                        preferredPlaybackRate = rate
                        player.setRate(Float(rate))
                    }
                }
            } label: {
                Text(String(format: "%g×", player.rate))
                    .font(.subheadline.monospacedDigit())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .help("播放速度")
            .accessibilityLabel("播放速度")
            .accessibilityValue(String(format: "%g倍", player.rate))
            .accessibilityIdentifier("player.rate")
            .simultaneousGesture(TapGesture().onEnded { onRevealControls() })

            Menu {
                ForEach(VideoAspectMode.allCases, id: \.self) { mode in
                    Button {
                        onRevealControls()
                        player.setAspectMode(mode)
                    } label: {
                        HStack {
                            Text(mode.label)
                            if player.aspectMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "aspectratio")
                    .font(.subheadline)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .help("画面比例")
            .accessibilityLabel("画面比例")
            .accessibilityValue(player.aspectMode.label)
            .accessibilityIdentifier("player.quickAspect")
            .simultaneousGesture(TapGesture().onEnded { onRevealControls() })

            #if os(macOS)
            Button(action: onToggleFullscreen) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.subheadline)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .help("切换全屏 (⌃⌘F / F)")
            .accessibilityLabel("切换全屏")
            .accessibilityIdentifier("player.fullscreen")
            .keyboardShortcut("f", modifiers: [.control, .command])
            #endif
        }
    }
}
