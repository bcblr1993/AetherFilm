import SwiftUI
import FilmDomain

enum PlayerLanguageOption: String, CaseIterable, Identifiable, Sendable {
    case auto = ""
    case chinese = "zh-Hans"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: "自动"
        case .chinese: "中文"
        case .english: "英语"
        case .japanese: "日语"
        case .korean: "韩语"
        }
    }

    /// Normalizes stored or legacy VLC language codes into a canonical picker option.
    static func normalized(from stored: String) -> PlayerLanguageOption {
        let lower = stored.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty || lower == "auto" || lower == "default" || lower == "none" || lower == "off" {
            return .auto
        }
        if lower.hasPrefix("zh") || lower.contains("zho") || lower.contains("chi") || lower == "chs" || lower == "cht" {
            return .chinese
        }
        if lower.hasPrefix("en") || lower.contains("eng") {
            return .english
        }
        if lower.hasPrefix("ja") || lower.contains("jpn") {
            return .japanese
        }
        if lower.hasPrefix("ko") || lower.contains("kor") {
            return .korean
        }
        return .auto
    }
}

extension AppStore {
    /// AetherFilm cinema player indigo-violet accent.
    static let playerAccentColor = Color(red: 0.39, green: 0.40, blue: 0.95)

    static let supportedPlaybackRates: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0]

    func shouldShowSkipIntro(position: Double, duration: Double, isSeekable: Bool) -> Bool {
        isSeekable && duration > 300 && position.isFinite && position >= 0 && position < 120
    }

    func nextUpBannerItem(for item: MediaItem, position: Double, duration: Double) -> MediaItem? {
        guard duration > 0, position.isFinite, position / duration >= 0.92 else { return nil }
        return nextUpItem(after: item)
    }

    static func formatPlaybackTime(_ seconds: Double) -> String {
        let value = Int(seconds.isFinite ? max(0, seconds) : 0)
        return value >= 3600
            ? String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
            : String(format: "%d:%02d", value / 60, value % 60)
    }

    static func formatSignedDelta(_ delta: Double) -> String {
        let sign = delta >= 0 ? "+" : "-"
        let absSeconds = Int(delta.isFinite ? abs(delta).rounded() : 0)
        if absSeconds >= 3600 {
            return String(format: "%@%d:%02d:%02d", sign, absSeconds / 3600, absSeconds / 60 % 60, absSeconds % 60)
        }
        return String(format: "%@%02d:%02d", sign, absSeconds / 60, absSeconds % 60)
    }

    static func steppedPlaybackRate(from current: Float, direction: Int) -> Double {
        let rates = supportedPlaybackRates
        let currentValue = Double(current)
        let nearestIndex = rates.enumerated().min {
            abs($0.element - currentValue) < abs($1.element - currentValue)
        }?.offset ?? 2
        let targetIndex = max(0, min(rates.count - 1, nearestIndex + direction))
        return rates[targetIndex]
    }

    /// Cycles through embedded subtitle tracks (nil -> track 0 -> ... -> nil) and returns a HUD label.
    @MainActor
    static func cycleSubtitleTrack(on player: FilmPlayer) -> String {
        let tracks = player.subtitleTracks
        guard !tracks.isEmpty else {
            player.selectSubtitle(nil)
            return "无可选字幕"
        }
        if let selected = player.selectedSubtitleID,
           let index = tracks.firstIndex(where: { $0.id == selected }) {
            let nextIndex = index + 1
            if nextIndex < tracks.count {
                let nextTrack = tracks[nextIndex]
                player.selectSubtitle(nextTrack.id)
                return "字幕：\(nextTrack.name)"
            } else {
                player.selectSubtitle(nil)
                return "字幕：已关闭"
            }
        } else {
            let first = tracks[0]
            player.selectSubtitle(first.id)
            return "字幕：\(first.name)"
        }
    }

    static func subtitleDisplayLabel(for subtitle: MediaItem, video: MediaItem) -> String {
        if let tag = MediaFormats.subtitleLanguageTag(for: subtitle, video: video) {
            return "\(subtitle.name) (\(tag))"
        }
        return subtitle.name
    }
}
