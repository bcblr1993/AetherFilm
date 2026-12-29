import SwiftUI

struct PlaybackStatsOverlay: View {
    let stats: PlaybackStatistics
    let abLoop: ABLoopState
    let sleepRemainingText: String?
    let onClose: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("播放统计信息", systemImage: "chart.bar.xaxis")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭播放统计信息")
                .accessibilityIdentifier("player.stats.close")
            }

            Divider().overlay(Color.white.opacity(0.18))

            statRow("画面分辨率", stats.resolutionText)
            statRow("画面比例 / 去隔行", "\(stats.aspectMode.label) · \(stats.deinterlaceMode.label)")
            statRow("视频帧 (解码/显示/丢帧)", "\(stats.decodedVideoFrames) / \(stats.displayedVideoFrames) / \(stats.lostPictures)")
            statRow("音频帧 (解码/输出)", "\(stats.decodedAudioBuffers) / \(stats.playedAudioBuffers)")
            statRow("输入 / 解复用码率", String(format: "%.0f / %.0f kbps", stats.inputBitrateKbps, stats.demuxBitrateKbps))
            statRow("播放速度 / 音量增益", String(format: "%g× · %d%%", stats.rate, Int((stats.volumeBoost * 100).rounded())))

            if abLoop.isActive, let a = abLoop.pointA, let b = abLoop.pointB {
                statRow("A-B 复读区间", "\(AppStore.formatPlaybackTime(a)) → \(AppStore.formatPlaybackTime(b))")
            }
            if let sleepRemainingText {
                statRow("睡眠定时", sleepRemainingText)
            }
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
        .modifier(PlayerGlassSurface(cornerRadius: 16, reduceTransparency: reduceTransparency))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("player.statsOverlay")
    }

    private func statRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.72))
            Spacer(minLength: 4)
            Text(value)
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(.white)
        }
    }
}
