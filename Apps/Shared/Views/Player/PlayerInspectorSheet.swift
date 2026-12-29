import SwiftUI
import FilmDomain

enum PlayerInspectorTab: String, CaseIterable, Identifiable, Sendable {
    case all = "全部"
    case subtitles = "字幕"
    case audio = "音轨"
    case video = "画面"
    case playback = "连播"

    var id: String { rawValue }
}

struct PlayerInspectorSheet: View {
    let item: MediaItem
    let store: AppStore
    let player: FilmPlayer
    let subtitles: [MediaItem]
    @Binding var sleepTimer: SleepTimerPreset
    @Binding var showingStatsOverlay: Bool
    let sleepRemainingText: String?
    let onDismiss: () -> Void
    let onSelectExternalSubtitle: (MediaItem) -> Void
    let onImportSubtitle: () -> Void

    @State private var selectedTab: PlayerInspectorTab = .all
    #if os(iOS)
    @State private var selectedDetent: PresentationDetent = .large
    #endif
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var audioLanguageBinding: Binding<PlayerLanguageOption> {
        Binding(
            get: { PlayerLanguageOption.normalized(from: store.snapshot.preferredAudioLanguage) },
            set: { newValue in
                let subtitle = store.snapshot.preferredSubtitleLanguage
                Task { await store.setPreferredLanguages(audio: newValue.rawValue, subtitle: subtitle) }
            }
        )
    }

    private var subtitleLanguageBinding: Binding<PlayerLanguageOption> {
        Binding(
            get: { PlayerLanguageOption.normalized(from: store.snapshot.preferredSubtitleLanguage) },
            set: { newValue in
                let audio = store.snapshot.preferredAudioLanguage
                Task { await store.setPreferredLanguages(audio: audio, subtitle: newValue.rawValue) }
            }
        )
    }

    private var showsPlaybackSection: Bool { selectedTab == .all || selectedTab == .playback }
    private var showsAudioSection: Bool { selectedTab == .all || selectedTab == .audio }
    private var showsSubtitleSection: Bool { selectedTab == .all || selectedTab == .subtitles }
    private var showsVideoSection: Bool { selectedTab == .all || selectedTab == .video }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("设置分类", selection: $selectedTab) {
                    ForEach(PlayerInspectorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("播放设置分类")
                .accessibilityIdentifier("player.options.segment")
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 6)

                Form {
                    if showsPlaybackSection {
                        playbackSection
                    }
                    if showsAudioSection {
                        audioSection
                    }
                    if showsSubtitleSection {
                        subtitleSection
                    }
                    if showsPlaybackSection {
                        playbackToolsSection
                    }
                    if selectedTab == .all || selectedTab == .playback, !player.chapters.isEmpty {
                        chaptersSection
                    }
                    if showsVideoSection {
                        videoAndSoundSection
                    }
                    if selectedTab == .all || selectedTab == .audio || selectedTab == .subtitles {
                        defaultLanguageSection
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(reduceTransparency ? .automatic : .hidden)
            }
            .navigationTitle("播放设置")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: onDismiss)
                        .accessibilityIdentifier("player.options.done")
                }
            }
        }
        .tint(AppStore.playerAccentColor)
        #if os(iOS)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
        .modifier(InspectorBackgroundModifier(reduceTransparency: reduceTransparency))
        #else
        .frame(width: 440, height: 520)
        .modifier(InspectorBackgroundModifier(reduceTransparency: reduceTransparency))
        #endif
    }

    private var playbackSection: some View {
        Section("连续播放") {
            Toggle("自动播放下一条", isOn: Binding(
                get: { store.snapshot.automaticallyPlayNext },
                set: { enabled in Task { await store.setAutomaticallyPlayNext(enabled) } }
            ))
            .accessibilityIdentifier("player.autoNext")

            Picker("循环模式", selection: Binding(
                get: { store.snapshot.repeatMode },
                set: { mode in Task { await store.setRepeatMode(mode) } }
            )) {
                ForEach(MediaRepeatMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .accessibilityIdentifier("player.repeatMode")

            if let next = store.nextItem(after: item) {
                LabeledContent("下一条", value: next.metadata.cleanTitle)
                    .accessibilityIdentifier("player.nextTitle")
            } else {
                Text("已经是列表最后一条")
                    .foregroundStyle(.secondary)
            }

            Picker("快进/快退秒数", selection: Binding(
                get: { store.snapshot.skipInterval },
                set: { seconds in Task { await store.setSkipInterval(seconds) } }
            )) {
                Text("5 秒").tag(5.0)
                Text("10 秒").tag(10.0)
                Text("15 秒").tag(15.0)
                Text("30 秒").tag(30.0)
            }
            .accessibilityIdentifier("player.skipInterval")

            Button("跳过片头 (+\(Int(store.snapshot.introSkipDuration.rounded())) 秒)") {
                player.skipIntro(seconds: store.snapshot.introSkipDuration)
                onDismiss()
            }
            .disabled(!(player.isSeekable && player.duration > 0))
            .accessibilityIdentifier("player.skipIntro")

            Text("按当前列表的顺序连续播放。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var playbackToolsSection: some View {
        Section("定时与复读") {
            Picker("跳过片头秒数", selection: Binding(
                get: { store.snapshot.introSkipDuration },
                set: { seconds in Task { await store.setIntroSkipDuration(seconds) } }
            )) {
                Text("30 秒").tag(30.0)
                Text("60 秒").tag(60.0)
                Text("85 秒").tag(85.0)
                Text("90 秒").tag(90.0)
                Text("120 秒").tag(120.0)
            }
            .accessibilityIdentifier("player.introSkipDuration")

            Picker("睡眠定时", selection: $sleepTimer) {
                ForEach(SleepTimerPreset.allCases) { preset in
                    Text(preset.label).tag(preset)
                }
            }
            .accessibilityIdentifier("player.sleepTimer")

            if let sleepRemainingText {
                LabeledContent("定时剩余", value: sleepRemainingText)
                    .monospacedDigit()
            }

            HStack {
                Button(player.abLoop.pointA != nil ? "A: \(AppStore.formatPlaybackTime(player.abLoop.pointA ?? 0))" : "设起点 A") {
                    player.setABLoopPointA()
                }
                .disabled(!(player.isSeekable && player.duration > 0))
                .accessibilityIdentifier("player.abLoopA")

                Spacer()

                Button(player.abLoop.pointB != nil ? "B: \(AppStore.formatPlaybackTime(player.abLoop.pointB ?? 0))" : "设终点 B") {
                    player.setABLoopPointB()
                }
                .disabled(!(player.isSeekable && player.duration > 0 && player.abLoop.pointA != nil))
                .accessibilityIdentifier("player.abLoopB")

                if player.abLoop.pointA != nil || player.abLoop.pointB != nil {
                    Spacer()
                    Button("清除 A-B", role: .destructive) {
                        player.clearABLoop()
                    }
                    .accessibilityIdentifier("player.abLoopClear")
                }
            }
        }
    }

    private var audioSection: some View {
        Section("音轨") {
            ForEach(player.audioTracks) { track in
                Button {
                    player.selectAudio(track.id)
                } label: {
                    HStack {
                        Text(track.name)
                        Spacer()
                        if player.selectedAudioID == track.id {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
            if player.audioTracks.isEmpty {
                Text("这个视频没有可选音轨")
                    .foregroundStyle(.secondary)
            }

            Stepper(
                "音频延迟：\(player.audioDelay, specifier: "%.1f") 秒",
                value: Binding(
                    get: { player.audioDelay },
                    set: { player.setAudioDelay($0) }
                ),
                in: -10...10,
                step: 0.1
            )
            .accessibilityIdentifier("player.audioDelay")

            if abs(player.audioDelay) > 0.01 {
                Button("重置音频延迟") {
                    player.setAudioDelay(0)
                }
            }
        }
    }

    private var subtitleSection: some View {
        Section("字幕") {
            Button {
                player.selectSubtitle(nil)
            } label: {
                HStack {
                    Text("关闭字幕")
                    Spacer()
                    if player.selectedSubtitleID == nil {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityLabel("关闭字幕")

            ForEach(player.subtitleTracks) { track in
                Button {
                    player.selectSubtitle(track.id)
                } label: {
                    HStack {
                        Text(track.name)
                        Spacer()
                        if player.selectedSubtitleID == track.id {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }

            ForEach(subtitles) { subtitle in
                Button(AppStore.subtitleDisplayLabel(for: subtitle, video: item)) {
                    onSelectExternalSubtitle(subtitle)
                }
            }

            Button("选择外置字幕…") {
                onDismiss()
                onImportSubtitle()
            }

            Stepper(
                "字幕延迟：\(player.subtitleDelay, specifier: "%.1f") 秒",
                value: Binding(
                    get: { player.subtitleDelay },
                    set: { player.setSubtitleDelay($0) }
                ),
                in: -60...60,
                step: 0.1
            )
            .accessibilityIdentifier("player.subtitleDelay")

            if abs(player.subtitleDelay) > 0.01 {
                Button("重置字幕延迟") {
                    player.setSubtitleDelay(0)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("字幕大小")
                    Spacer()
                    Text("\(Int((player.subtitleScale * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)
                Slider(
                    value: Binding(
                        get: { Double(player.subtitleScale) },
                        set: { player.setSubtitleScale(Float($0)) }
                    ),
                    in: 0.5...2
                )
                .accessibilityLabel("字幕大小")
            }
        }
    }

    private var chaptersSection: some View {
        Section("章节") {
            HStack {
                Button("上一章节") { player.previousChapter() }
                Spacer()
                Button("下一章节") { player.nextChapter() }
            }
            ForEach(player.chapters) { chapter in
                Button {
                    player.selectChapter(chapter.id)
                    onDismiss()
                } label: {
                    HStack {
                        Text(chapter.name)
                        Spacer()
                        if player.currentChapterID == chapter.id {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                    }
                }
            }
        }
    }

    private var videoAndSoundSection: some View {
        Section("画面和声音") {
            Toggle("填满画面", isOn: Binding(
                get: { player.fillsScreen },
                set: { player.setVideoFill($0) }
            ))

            Picker("画面比例", selection: Binding(
                get: { player.aspectMode },
                set: { player.setAspectMode($0) }
            )) {
                ForEach(VideoAspectMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .accessibilityIdentifier("player.aspectMode")

            Picker("去隔行", selection: Binding(
                get: { player.deinterlaceMode },
                set: { player.setDeinterlaceMode($0) }
            )) {
                ForEach(DeinterlaceMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .accessibilityIdentifier("player.deinterlace")

            Toggle("静音", isOn: Binding(
                get: { player.isMuted },
                set: { player.setMuted($0) }
            ))
            .accessibilityIdentifier("player.mute")

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("音量")
                    Spacer()
                    Text("\(Int((player.volume * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)
                Slider(
                    value: Binding(
                        get: { Double(player.volume) },
                        set: { player.setVolume(Float($0)) }
                    ),
                    in: 0...1
                )
                .accessibilityLabel("音量")
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("音量增益")
                    Spacer()
                    Text("\(Int((player.volumeBoost * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)
                Slider(
                    value: Binding(
                        get: { Double(player.volumeBoost) },
                        set: { player.setVolumeBoost(Float($0)) }
                    ),
                    in: 1.0...2.0,
                    step: 0.1
                )
                .accessibilityLabel("音量增益")
                .accessibilityIdentifier("player.volumeBoost")
            }

            DisclosureGroup("画面调色") {
                adjustmentSlider("亮度", value: Binding(
                    get: { Double(player.videoAdjustments.brightness) },
                    set: {
                        var next = player.videoAdjustments
                        next.brightness = Float($0)
                        player.setVideoAdjustments(next)
                    }
                ), range: 0.2...2.0)

                adjustmentSlider("对比度", value: Binding(
                    get: { Double(player.videoAdjustments.contrast) },
                    set: {
                        var next = player.videoAdjustments
                        next.contrast = Float($0)
                        player.setVideoAdjustments(next)
                    }
                ), range: 0.2...2.0)

                adjustmentSlider("饱和度", value: Binding(
                    get: { Double(player.videoAdjustments.saturation) },
                    set: {
                        var next = player.videoAdjustments
                        next.saturation = Float($0)
                        player.setVideoAdjustments(next)
                    }
                ), range: 0.0...3.0)

                adjustmentSlider("伽马", value: Binding(
                    get: { Double(player.videoAdjustments.gamma) },
                    set: {
                        var next = player.videoAdjustments
                        next.gamma = Float($0)
                        player.setVideoAdjustments(next)
                    }
                ), range: 0.2...3.0)

                if !player.videoAdjustments.isDefault {
                    Button("重置画面调色") {
                        player.resetVideoAdjustments()
                    }
                    .accessibilityIdentifier("player.resetAdjustments")
                }
            }
            .accessibilityIdentifier("player.colorAdjustments")

            HStack {
                Button("上一帧") { player.stepBackwardFrame() }
                    .disabled(!(player.isSeekable && player.duration > 0))
                    .accessibilityIdentifier("player.stepBackward")
                Spacer()
                Button("下一帧") { player.stepForwardFrame() }
                    .disabled(!(player.isSeekable && player.duration > 0))
                    .accessibilityIdentifier("player.stepForward")
            }

            Toggle("显示播放统计信息", isOn: $showingStatsOverlay)
                .accessibilityIdentifier("player.toggleStats")
        }
    }

    private func adjustmentSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            Slider(value: value, in: range)
                .accessibilityLabel(title)
        }
    }

    private var defaultLanguageSection: some View {
        Section("默认语言") {
            Picker("音轨", selection: audioLanguageBinding) {
                ForEach(PlayerLanguageOption.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .accessibilityIdentifier("player.preferredAudioLanguage")

            Picker("字幕", selection: subtitleLanguageBinding) {
                ForEach(PlayerLanguageOption.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .accessibilityIdentifier("player.preferredSubtitleLanguage")

            Text("默认语言会同步用于下次打开视频及 NAS 外挂字幕自动匹配，当前视频可直接选择上面的轨道。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

private struct InspectorBackgroundModifier: ViewModifier {
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
        } else {
            content.presentationBackground(.ultraThinMaterial)
        }
    }
}
