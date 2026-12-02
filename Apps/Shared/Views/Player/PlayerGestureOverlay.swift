import SwiftUI

enum PlayerFeedbackHUD: Equatable, Sendable {
    case scrub(target: Double, delta: Double)
    case volume(Float, muted: Bool)
    case brightness(Double)
    case skip(seconds: Double)
    case message(icon: String, text: String)
}

struct PlayerGestureOverlay: View {
    let feedback: PlayerFeedbackHUD?
    var onToggleMute: () -> Void = {}
    var onAdjustVolume: (Float) -> Void = { _ in }
    var onStepRate: (Int) -> Void = { _ in }
    var onCycleSubtitle: () -> Void = {}
    var onToggleFullscreen: () -> Void = {}

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if let feedback {
                feedbackPill(feedback)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            #if os(macOS)
            proKeyboardShortcuts
            #endif
        }
        .animation(.easeOut(duration: 0.16), value: feedback)
    }

    @ViewBuilder
    private func feedbackPill(_ feedback: PlayerFeedbackHUD) -> some View {
        Group {
            switch feedback {
            case let .scrub(target, delta):
                HStack(spacing: 10) {
                    Image(systemName: delta >= 0 ? "forward.fill" : "backward.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppStore.playerAccentColor)
                    Text(AppStore.formatPlaybackTime(target))
                        .font(.title3.weight(.semibold).monospacedDigit())
                    Text(AppStore.formatSignedDelta(delta))
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

            case let .volume(level, muted):
                levelPill(
                    icon: volumeSymbol(level: level, muted: muted),
                    title: muted ? "静音" : "\(Int((max(0, min(1, level)) * 100).rounded()))%",
                    fraction: muted ? 0 : Double(max(0, min(1, level)))
                )

            case let .brightness(level):
                levelPill(
                    icon: level < 0.35 ? "sun.min.fill" : "sun.max.fill",
                    title: "\(Int((max(0, min(1, level)) * 100).rounded()))%",
                    fraction: max(0, min(1, level))
                )

            case let .skip(seconds):
                let step = Int(abs(seconds).rounded())
                let isForward = seconds >= 0
                HStack(spacing: 8) {
                    Image(systemName: skipSymbol(step: step, forward: isForward))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(AppStore.playerAccentColor)
                    Text("\(isForward ? "+" : "-")\(step)s")
                        .font(.headline.monospacedDigit())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)

            case let .message(icon, text):
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppStore.playerAccentColor)
                    Text(text)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .foregroundStyle(.white)
        .modifier(PlayerGlassSurface(cornerRadius: 20, reduceTransparency: reduceTransparency))
    }

    private func levelPill(icon: String, title: String, fraction: Double) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppStore.playerAccentColor)
                    .frame(width: 20)
                Text(title)
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .frame(minWidth: 42, alignment: .trailing)
            }
            GeometryReader { bar in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.22))
                    Capsule()
                        .fill(AppStore.playerAccentColor)
                        .frame(width: bar.size.width * max(0, min(1, fraction)))
                }
            }
            .frame(width: 112, height: 5)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func volumeSymbol(level: Float, muted: Bool) -> String {
        if muted || level <= 0.001 { return "speaker.slash.fill" }
        if level < 0.34 { return "speaker.wave.1.fill" }
        if level < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    private func skipSymbol(step: Int, forward: Bool) -> String {
        let prefix = forward ? "goforward" : "gobackward"
        switch step {
        case 5: return "\(prefix).5"
        case 10: return "\(prefix).10"
        case 15: return "\(prefix).15"
        case 30: return "\(prefix).30"
        default: return forward ? "goforward" : "gobackward"
        }
    }

    #if os(macOS)
    private var proKeyboardShortcuts: some View {
        Group {
            Button("静音") { onToggleMute() }
                .keyboardShortcut("m", modifiers: [])
            Button("增大音量") { onAdjustVolume(0.05) }
                .keyboardShortcut(.upArrow, modifiers: [])
            Button("减小音量") { onAdjustVolume(-0.05) }
                .keyboardShortcut(.downArrow, modifiers: [])
            Button("减速播放") { onStepRate(-1) }
                .keyboardShortcut("[", modifiers: [])
            Button("加速播放") { onStepRate(1) }
                .keyboardShortcut("]", modifiers: [])
            Button("切换字幕") { onCycleSubtitle() }
                .keyboardShortcut("s", modifiers: [])
            Button("切换全屏") { onToggleFullscreen() }
                .keyboardShortcut("f", modifiers: [])
        }
        .frame(width: 0, height: 0)
        .opacity(0.001)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    #endif
}

struct PlayerGlassSurface: ViewModifier {
    let cornerRadius: CGFloat
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    Color.black.opacity(0.82),
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                )
        } else {
            content
                .glassEffect(in: .rect(cornerRadius: cornerRadius))
        }
    }
}
