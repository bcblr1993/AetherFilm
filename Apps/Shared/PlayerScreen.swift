import SwiftUI
import UniformTypeIdentifiers
import FilmDomain
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct PlayerScreen: View {
    let item: MediaItem
    let store: AppStore
    @State private var player = FilmPlayer()
    @State private var openingError: String?
    @State private var subtitleError: String?
    @State private var subtitles: [MediaItem] = []
    @State private var playbackSessionID: UUID?
    @State private var showingSubtitlePicker = false
    @State private var showingOptions = false
    @State private var showingQueue = false
    @State private var isScrubbing = false
    @State private var scrubPosition: Double = 0
    @State private var gesturePosition: Double?
    @State private var gestureVolume: Float?
    @State private var feedbackHUD: PlayerFeedbackHUD?
    @State private var feedbackDismissTask: Task<Void, Never>?
    @State private var controlsVisible = true
    @State private var controlsInteraction = 0
    @State private var showsRemainingTime = false
    @State private var showingStatsOverlay = false
    @State private var sleepTimer: SleepTimerPreset = .off
    @State private var sleepDeadline: Date?
    @State private var sleepRemainingText: String?
    @State private var nowPlaying = NowPlayingCoordinator()
    #if os(macOS)
    @State private var isPinnedOnTop = false
    #endif
    #if os(iOS)
    @State private var gestureBrightness: CGFloat?
    @State private var isTouchLocked = false
    #endif
    @AppStorage("preferredPlaybackRate") private var preferredPlaybackRate = 1.0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var skipStep: Double {
        let configured = store.snapshot.skipInterval
        return configured >= 5 ? configured : 10
    }

    private var canSeek: Bool {
        player.isSeekable && player.duration > 0
    }

    var body: some View {
        playbackLifecycle
            .fileImporter(
                isPresented: $showingSubtitlePicker,
                allowedContentTypes: [
                    .plainText,
                    UTType(filenameExtension: "srt") ?? .data,
                    UTType(filenameExtension: "ass") ?? .data,
                    UTType(filenameExtension: "vtt") ?? .data
                ],
                onCompletion: handleSubtitleImport
            )
            .sheet(isPresented: $showingOptions) {
                PlayerInspectorSheet(
                    item: item,
                    store: store,
                    player: player,
                    subtitles: subtitles,
                    sleepTimer: $sleepTimer,
                    showingStatsOverlay: $showingStatsOverlay,
                    sleepRemainingText: sleepRemainingText,
                    onDismiss: { showingOptions = false },
                    onSelectExternalSubtitle: loadExternalSubtitle,
                    onImportSubtitle: { showingSubtitlePicker = true }
                )
            }
            #if os(iOS)
            .sheet(isPresented: $showingQueue) {
                PlayerQueuePopover(
                    currentItem: item,
                    store: store,
                    onSelect: selectQueueItem,
                    onDismiss: { showingQueue = false }
                )
            }
            #endif
            .alert("无法打开字幕", isPresented: Binding(
                get: { subtitleError != nil },
                set: { if !$0 { subtitleError = nil } }
            )) {
                Button("好", role: .cancel) { subtitleError = nil }
            } message: {
                Text(subtitleError ?? "")
            }
    }

    private var playbackContent: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()
                PlayerSurface(player: player)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)

                Rectangle()
                    .fill(Color.clear)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("视频画面")
                    .accessibilityIdentifier("player.surface")
                    .gesture(
                        SpatialTapGesture(count: 2).onEnded { value in
                            #if os(iOS)
                            guard !isTouchLocked else { revealControls(); return }
                            #endif
                            revealControls()
                            guard canSeek else { return }
                            let delta = value.location.x < geometry.size.width / 2 ? -skipStep : skipStep
                            player.seek(player.position + delta)
                            showTransientFeedback(.skip(seconds: delta))
                        }
                        .exclusively(before: TapGesture().onEnded {
                            if player.seekStatus != nil {
                                revealControls()
                            } else {
                                withAnimation(.easeInOut(duration: 0.2)) { controlsVisible.toggle() }
                                controlsInteraction += 1
                            }
                        })
                    )
                    .accessibilityAction(named: "显示播放控制") { revealControls() }
                    .simultaneousGesture(scrubbingGesture(width: geometry.size.width))

                PlayerGestureOverlay(
                    feedback: feedbackHUD,
                    onToggleMute: {
                        player.toggleMute()
                        showTransientFeedback(.volume(player.volume, muted: player.isMuted))
                    },
                    onAdjustVolume: { delta in
                        let next = max(0, min(1, player.volume + delta))
                        if player.isMuted && delta > 0 { player.setMuted(false) }
                        player.setVolume(next)
                        showTransientFeedback(.volume(player.volume, muted: player.isMuted))
                    },
                    onStepRate: { direction in
                        let nextRate = AppStore.steppedPlaybackRate(from: player.rate, direction: direction)
                        preferredPlaybackRate = nextRate
                        player.setRate(Float(nextRate))
                        showTransientFeedback(.message(icon: "gauge.with.needle", text: String(format: "%g×", nextRate)))
                    },
                    onCycleSubtitle: {
                        let status = AppStore.cycleSubtitleTrack(on: player)
                        showTransientFeedback(.message(icon: "captions.bubble", text: status))
                    },
                    onToggleFullscreen: toggleFullscreen
                )

                VStack(spacing: 12) {
                    #if os(iOS)
                    if isTouchLocked {
                        HStack {
                            Spacer()
                            if showsControls {
                                Button {
                                    isTouchLocked = false
                                    revealControls()
                                } label: {
                                    Label("解锁屏幕", systemImage: "lock.fill")
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                }
                                .buttonStyle(.glass)
                                .accessibilityIdentifier("player.unlock")
                            }
                        }
                        Spacer()
                    } else {
                        playbackControls { headerHUD }
                        Spacer()
                        statusOverlay
                        playbackControls { bottomStack(availableWidth: max(0, geometry.size.width - 32)) }
                    }
                    #else
                    playbackControls { headerHUD }
                    if showingStatsOverlay {
                        HStack {
                            PlaybackStatsOverlay(
                                stats: player.playbackStatistics,
                                abLoop: player.abLoop,
                                sleepRemainingText: sleepRemainingText,
                                onClose: { showingStatsOverlay = false }
                            )
                            Spacer()
                        }
                    }
                    Spacer()
                    statusOverlay
                    playbackControls { bottomStack(availableWidth: max(0, geometry.size.width - 32)) }
                    #endif
                }
                .padding(16)
                #if os(iOS)
                if showingStatsOverlay && !isTouchLocked {
                    VStack {
                        HStack {
                            PlaybackStatsOverlay(
                                stats: player.playbackStatistics,
                                abLoop: player.abLoop,
                                sleepRemainingText: sleepRemainingText,
                                onClose: { showingStatsOverlay = false }
                            )
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(.top, 84)
                    .padding(.horizontal, 16)
                }
                #endif
            }
        }
    }

    private var headerHUD: some View {
        PlayerHeaderHUD(
            item: item,
            queueCount: store.playbackQueue.count,
            isPinnedOnTop: pinnedOnTopState,
            onClose: closePlayer,
            onLock: lockTouchControls,
            onTogglePin: togglePinOnTop,
            onOpenQueue: {
                revealControls()
                showingQueue = true
            },
            onOpenOptions: {
                revealControls()
                showingOptions = true
            }
        )
        #if os(macOS)
        .popover(isPresented: $showingQueue, arrowEdge: .bottom) {
            PlayerQueuePopover(
                currentItem: item,
                store: store,
                onSelect: selectQueueItem,
                onDismiss: { showingQueue = false }
            )
        }
        #endif
    }

    private func bottomStack(availableWidth: CGFloat) -> some View {
        VStack(spacing: 10) {
            PlayerContextualPillsView(
                showSkipIntro: store.shouldShowSkipIntro(
                    position: player.position,
                    duration: player.duration,
                    isSeekable: player.isSeekable
                ),
                introSkipSeconds: Int(store.snapshot.introSkipDuration.rounded()),
                nextUpItem: store.nextUpBannerItem(
                    for: item,
                    position: player.position,
                    duration: player.duration
                ),
                onSkipIntro: {
                    revealControls()
                    guard canSeek else { return }
                    let introSeconds = store.snapshot.introSkipDuration
                    player.skipIntro(seconds: introSeconds)
                    showTransientFeedback(.skip(seconds: introSeconds))
                },
                onPlayNextUp: selectQueueItem
            )

            PlayerBottomHUD(
                item: item,
                store: store,
                player: player,
                subtitles: subtitles,
                skipStep: skipStep,
                availableWidth: availableWidth,
                isScrubbing: $isScrubbing,
                scrubPosition: $scrubPosition,
                showsRemainingTime: $showsRemainingTime,
                preferredPlaybackRate: $preferredPlaybackRate,
                onRevealControls: revealControls,
                onSkipBackward: {
                    revealControls()
                    guard canSeek else { return }
                    player.seek(player.position - skipStep)
                    showTransientFeedback(.skip(seconds: -skipStep))
                },
                onTogglePlayPause: {
                    revealControls()
                    player.toggle()
                    Task { await store.flushProgress() }
                },
                onSkipForward: {
                    revealControls()
                    guard canSeek else { return }
                    player.seek(player.position + skipStep)
                    showTransientFeedback(.skip(seconds: skipStep))
                },
                onPlayPrevious: {
                    Task { await store.playPrevious(before: item) }
                },
                onPlayNext: {
                    Task { await store.playNext(after: item) }
                },
                onSelectExternalSubtitle: loadExternalSubtitle,
                onImportSubtitle: { showingSubtitlePicker = true },
                onToggleFullscreen: toggleFullscreen
            )
        }
    }

    private func lockTouchControls() {
        #if os(iOS)
        isTouchLocked = true
        revealControls()
        #endif
    }

    private var pinnedOnTopState: Bool {
        #if os(macOS)
        isPinnedOnTop
        #else
        false
        #endif
    }

    private func togglePinOnTop() {
        #if os(macOS)
        isPinnedOnTop.toggle()
        NSApp.keyWindow?.level = isPinnedOnTop ? .floating : .normal
        showTransientFeedback(.message(icon: isPinnedOnTop ? "pin.fill" : "pin.slash", text: isPinnedOnTop ? "窗口已置顶" : "已取消置顶"))
        #endif
    }

    private func toggleFullscreen() {
        #if os(macOS)
        revealControls()
        NSApp.keyWindow?.toggleFullScreen(nil)
        #endif
    }

    @ViewBuilder
    private var statusOverlay: some View {
        if let error = openingError ?? store.playbackErrorMessage ?? player.errorMessage {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.largeTitle)
                    .accessibilityHidden(true)
                Text(error)
                    .multilineTextAlignment(.center)
                Button("重新播放") { Task { await open() } }
                    .buttonStyle(.glassProminent)
            }
            .padding(24)
            .modifier(PlayerGlassSurface(cornerRadius: 24, reduceTransparency: reduceTransparency))
            .accessibilityIdentifier("player.error")
            Spacer()
        } else if let status = player.seekStatus {
            ProgressView(status == .seeking ? "正在跳转…" : "正在等待片源…")
                .padding(20)
                .modifier(PlayerGlassSurface(cornerRadius: 20, reduceTransparency: reduceTransparency))
                .accessibilityIdentifier("player.seekStatus")
            Spacer()
        } else if player.isLoading {
            ProgressView("正在打开视频…")
                .padding(20)
                .modifier(PlayerGlassSurface(cornerRadius: 20, reduceTransparency: reduceTransparency))
                .accessibilityIdentifier("player.loading")
            Spacer()
        }
    }

    private var playbackLifecycle: some View {
        playbackContent
            .preferredColorScheme(.dark)
            .tint(AppStore.playerAccentColor)
            #if os(iOS)
            .statusBarHidden(!showsControls)
            .persistentSystemOverlays(showsControls ? .automatic : .hidden)
            #endif
            #if os(macOS)
            .frame(minWidth: 620, minHeight: 400, idealHeight: 620)
            #endif
            .task(id: item.id) { await open() }
            .onChange(of: store.replayTrigger) { _, _ in
                Task { await open() }
            }
            .onChange(of: sleepTimer) { _, preset in
                if let duration = preset.durationSeconds {
                    sleepDeadline = Date().addingTimeInterval(duration)
                    sleepRemainingText = AppStore.formatPlaybackTime(duration)
                } else {
                    sleepDeadline = nil
                    sleepRemainingText = preset == .endOfVideo ? "播完本集后暂停" : nil
                }
            }
            .task(id: sleepTimer) {
                guard sleepTimer.durationSeconds != nil else { return }
                while !Task.isCancelled, let deadline = sleepDeadline {
                    let remaining = deadline.timeIntervalSinceNow
                    if remaining <= 0 {
                        player.pause()
                        sleepTimer = .off
                        sleepDeadline = nil
                        sleepRemainingText = nil
                        showTransientFeedback(.message(icon: "moon.zzz.fill", text: "睡眠定时已到达，已暂停"))
                        break
                    }
                    sleepRemainingText = AppStore.formatPlaybackTime(remaining)
                    do { try await Task.sleep(for: .seconds(1)) } catch { break }
                }
            }
            .task(id: "\(controlsInteraction)-\(player.isPlaying)-\(showingOptions)-\(showingQueue)-\(isScrubbing)-\(voiceOverEnabled)-\(player.seekStatus != nil)") {
                guard player.isPlaying, player.seekStatus == nil, !showingOptions, !showingQueue, !isScrubbing, !voiceOverEnabled else { return }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard !Task.isCancelled, player.isPlaying, player.seekStatus == nil, openingError == nil, store.playbackErrorMessage == nil, player.errorMessage == nil else { return }
                withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
            }
            .onChange(of: player.position) { _, _ in
                nowPlaying.update(
                    title: item.metadata.cleanTitle,
                    subtitle: item.metadata.episodeCode,
                    position: player.position,
                    duration: player.duration,
                    rate: player.rate,
                    isPlaying: player.isPlaying
                )
            }
            .onChange(of: player.isPlaying) { _, playing in
                if !playing { revealControls() }
                nowPlaying.update(
                    title: item.metadata.cleanTitle,
                    subtitle: item.metadata.episodeCode,
                    position: player.position,
                    duration: player.duration,
                    rate: player.rate,
                    isPlaying: playing
                )
            }
            .onChange(of: player.seekStatus) { _, status in if status != nil { revealControls() } }
            .onChange(of: player.errorMessage) { _, message in if message != nil { revealControls() } }
            .onChange(of: store.playbackErrorMessage) { _, message in
                if message != nil { player.stop(); revealControls() }
            }
            .onChange(of: player.subtitleErrorMessage) { _, message in
                if let message { subtitleError = message; revealControls() }
            }
            .onChange(of: showingOptions) { _, _ in revealControls() }
            .onChange(of: showingQueue) { _, _ in revealControls() }
            .onDisappear(perform: stopPlaybackOnDisappear)
            .onChange(of: scenePhase) { _, phase in
                #if os(iOS)
                if phase == .background { player.pause() }
                #endif
                if phase != .active { Task { await store.flushProgress() } }
            }
    }

    private func closePlayer() {
        guard store.playingItem?.id == item.id else { return }
        let sessionID = playbackSessionID
        feedbackDismissTask?.cancel()
        nowPlaying.deactivate()
        #if os(macOS)
        if isPinnedOnTop {
            NSApp.keyWindow?.level = .normal
            isPinnedOnTop = false
        }
        #endif
        player.stop()
        store.playingItem = nil
        #if os(iOS)
        dismiss()
        #endif
        Task {
            await store.flushProgress()
            if let sessionID { await store.stopStreaming(for: item.id, sessionID: sessionID) }
        }
    }

    private func selectQueueItem(_ target: MediaItem) {
        revealControls()
        Task { await store.playFromQueue(target) }
    }

    private func loadExternalSubtitle(_ subtitle: MediaItem) {
        Task {
            do {
                player.addSubtitle(try await store.subtitleURL(subtitle))
                showTransientFeedback(.message(icon: "captions.bubble", text: "已加载：\(subtitle.name)"))
            } catch is CancellationError {
            } catch {
                subtitleError = "请检查字幕文件和 NAS 连接。"
            }
        }
    }

    private func handleSubtitleImport(_ result: Result<URL, Error>) {
        if case .success(let url) = result {
            player.addSubtitle(url)
            showTransientFeedback(.message(icon: "captions.bubble", text: "已加载外置字幕"))
        }
    }

    private func stopPlaybackOnDisappear() {
        let sessionID = playbackSessionID
        feedbackDismissTask?.cancel()
        nowPlaying.deactivate()
        #if os(macOS)
        if isPinnedOnTop {
            NSApp.keyWindow?.level = .normal
            isPinnedOnTop = false
        }
        #endif
        player.stop()
        Task {
            await store.flushProgress()
            if let sessionID { await store.stopStreaming(for: item.id, sessionID: sessionID) }
        }
    }

    private var showsControls: Bool { controlsVisible || player.seekStatus != nil }

    @ViewBuilder
    private func playbackControls<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        #if os(macOS)
        // Keep native keyboard shortcuts registered while the overlay fades.
        // Hidden controls must not receive pointer or VoiceOver interaction.
        content()
            .opacity(showsControls ? 1 : 0)
            .allowsHitTesting(showsControls)
            .accessibilityHidden(!showsControls)
        #else
        if showsControls { content().transition(.opacity) }
        #endif
    }

    private func open() async {
        revealControls()
        openingError = nil
        subtitleError = nil
        player.stop()
        player.setRate(Float(preferredPlaybackRate))
        player.setPreferredLanguages(
            audio: store.vlcPreferredAudioLanguage,
            subtitles: store.vlcPreferredSubtitleLanguage
        )
        player.onProgress = nil
        player.onPlaybackSessionStarted = nil
        player.onPlaybackFailure = nil
        player.onEnded = nil
        player.completionValidator = nil
        var preparedSessionID: UUID?
        do {
            let source = try await store.preparePlayback(item)
            let sessionID = source.sessionID
            preparedSessionID = sessionID
            try Task.checkCancellation()
            guard store.playbackSession(for: item) == sessionID, store.playingItem?.id == item.id else { throw CancellationError() }
            playbackSessionID = sessionID
            player.onPlaybackSessionStarted = { store.beginPlaybackProgress(item, sessionID: sessionID) }
            player.onProgress = { position, duration, confirmed in
                store.recordProgress(
                    item,
                    position: position,
                    duration: duration,
                    allowsAutomaticWatched: confirmed,
                    sessionID: sessionID
                )
            }
            player.onPlaybackFailure = { store.rejectAutomaticWatched(item, sessionID: sessionID) }
            player.completionValidator = { await store.canCompletePlayback(after: item, sessionID: sessionID) }
            player.onEnded = {
                Task {
                    await store.syncMediaServerWatched(item, watched: true)
                    if sleepTimer == .endOfVideo {
                        sleepTimer = .off
                        sleepRemainingText = nil
                        await store.flushProgress()
                        return
                    }
                    await store.completePlayback(after: item, sessionID: sessionID)
                }
            }
            nowPlaying.activate(
                skipInterval: skipStep,
                hasNext: store.nextItem(after: item) != nil,
                hasPrevious: store.previousItem(before: item) != nil,
                handlers: NowPlayingCoordinator.Handlers(
                    play: { player.play() },
                    pause: { player.pause() },
                    togglePlayPause: { player.toggle() },
                    skipForward: { delta in if canSeek { player.seek(player.position + delta) } },
                    skipBackward: { delta in if canSeek { player.seek(player.position - delta) } },
                    seek: { target in if canSeek { player.seek(target) } },
                    nextTrack: { Task { await store.playNext(after: item) } },
                    previousTrack: { Task { await store.playPrevious(before: item) } }
                )
            )
            player.load(url: source.url, startAt: store.progress(for: item)?.resumePosition ?? 0)
            subtitles = (try? await store.subtitleCandidates(for: item)) ?? []
            try Task.checkCancellation()
            guard store.playbackSession(for: item) == sessionID, store.playingItem?.id == item.id else { throw CancellationError() }
            let preferredLang = store.snapshot.preferredSubtitleLanguage
            let matchedSubtitles = MediaFormats.matchingSubtitles(for: item, in: subtitles, preferredLanguage: preferredLang)
            if let match = matchedSubtitles.first {
                if let url = try? await store.subtitleURL(match) {
                    try Task.checkCancellation()
                    guard store.playbackSession(for: item) == sessionID, store.playingItem?.id == item.id else { throw CancellationError() }
                    player.addSubtitle(url)
                }
            }
        } catch is CancellationError {
            if let preparedSessionID { await store.stopStreaming(for: item.id, sessionID: preparedSessionID) }
        } catch {
            openingError = error.localizedDescription
        }
    }

    private func scrubbingGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 20).onChanged { value in
            #if os(iOS)
            guard !isTouchLocked else { return }
            #endif
            controlsVisible = true
            if abs(value.translation.width) > abs(value.translation.height) {
                guard canSeek else { return }
                if gesturePosition == nil { gesturePosition = player.position }
                let base = gesturePosition ?? player.position
                let target = max(0, min(player.duration, base + value.translation.width / max(1, width) * player.duration))
                scrubPosition = target
                isScrubbing = true
                setLiveFeedback(.scrub(target: target, delta: target - base))
            } else {
                #if os(iOS)
                if value.startLocation.x < width / 2,
                   let screen = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first?.screen {
                    if gestureBrightness == nil { gestureBrightness = screen.brightness }
                    let next = min(1, max(0.05, (gestureBrightness ?? 0.5) - value.translation.height / 300))
                    screen.brightness = next
                    setLiveFeedback(.brightness(Double(next)))
                } else {
                    if gestureVolume == nil { gestureVolume = player.volume }
                    let next = max(0, min(1, (gestureVolume ?? 1) - Float(value.translation.height / 300)))
                    player.setVolume(next)
                    setLiveFeedback(.volume(next, muted: player.isMuted))
                }
                #else
                if gestureVolume == nil { gestureVolume = player.volume }
                let next = max(0, min(1, (gestureVolume ?? 1) - Float(value.translation.height / 300)))
                player.setVolume(next)
                setLiveFeedback(.volume(next, muted: player.isMuted))
                #endif
            }
        }.onEnded { _ in
            #if os(iOS)
            guard !isTouchLocked else { return }
            #endif
            controlsInteraction += 1
            if isScrubbing, canSeek { player.seek(scrubPosition) }
            isScrubbing = false
            gesturePosition = nil
            gestureVolume = nil
            #if os(iOS)
            gestureBrightness = nil
            #endif
            scheduleFeedbackDismiss(after: .milliseconds(350))
        }
    }

    private func setLiveFeedback(_ feedback: PlayerFeedbackHUD) {
        feedbackDismissTask?.cancel()
        feedbackHUD = feedback
    }

    private func showTransientFeedback(_ feedback: PlayerFeedbackHUD) {
        feedbackHUD = feedback
        scheduleFeedbackDismiss(after: .seconds(1.1))
    }

    private func scheduleFeedbackDismiss(after delay: Duration) {
        feedbackDismissTask?.cancel()
        feedbackDismissTask = Task {
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled else { return }
            feedbackHUD = nil
        }
    }

    private func revealControls() {
        controlsVisible = true
        controlsInteraction += 1
    }
}
