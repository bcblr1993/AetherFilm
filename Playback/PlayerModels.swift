import Foundation

public struct PlayerTrack: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct PlayerChapter: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let time: Double?

    public init(id: Int, name: String, time: Double?) {
        self.id = id
        self.name = name
        self.time = time
    }
}

public enum VideoAspectMode: String, Codable, CaseIterable, Sendable {
    case fit
    case fill
    case stretch
    case ratio16x9
    case ratio4x3
    case ratio21x9

    public var label: String {
        switch self {
        case .fit: "适应屏幕"
        case .fill: "填充裁切"
        case .stretch: "拉伸铺满"
        case .ratio16x9: "16:9"
        case .ratio4x3: "4:3"
        case .ratio21x9: "21:9"
        }
    }

    public var vlcAspectRatio: String? {
        switch self {
        case .fit, .fill, .stretch: nil
        case .ratio16x9: "16:9"
        case .ratio4x3: "4:3"
        case .ratio21x9: "21:9"
        }
    }
}

public struct VideoAdjustments: Codable, Equatable, Hashable, Sendable {
    public var brightness: Float
    public var contrast: Float
    public var saturation: Float
    public var gamma: Float
    public var hue: Float

    public static let standard = VideoAdjustments()

    public init(
        brightness: Float = 1.0,
        contrast: Float = 1.0,
        saturation: Float = 1.0,
        gamma: Float = 1.0,
        hue: Float = 0.0
    ) {
        self.brightness = Self.clamp(brightness, in: 0...2, fallback: 1.0)
        self.contrast = Self.clamp(contrast, in: 0...2, fallback: 1.0)
        self.saturation = Self.clamp(saturation, in: 0...3, fallback: 1.0)
        self.gamma = Self.clamp(gamma, in: 0.1...5.0, fallback: 1.0)
        self.hue = Self.clamp(hue, in: -180...180, fallback: 0.0)
    }

    public var isDefault: Bool {
        abs(brightness - 1.0) < 0.005
            && abs(contrast - 1.0) < 0.005
            && abs(saturation - 1.0) < 0.005
            && abs(gamma - 1.0) < 0.005
            && abs(hue) < 0.5
    }

    private static func clamp(_ value: Float, in range: ClosedRange<Float>, fallback: Float) -> Float {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}

public enum DeinterlaceMode: String, Codable, CaseIterable, Sendable {
    case auto
    case off
    case on

    public var label: String {
        switch self {
        case .auto: "自动"
        case .off: "关闭"
        case .on: "开启 (Yadif)"
        }
    }
}

public struct ABLoopState: Equatable, Hashable, Sendable {
    public var pointA: Double?
    public var pointB: Double?

    public init(pointA: Double? = nil, pointB: Double? = nil) {
        self.pointA = pointA
        self.pointB = pointB
    }

    public var isActive: Bool {
        guard let a = pointA, let b = pointB else { return false }
        return a.isFinite && b.isFinite && b > a
    }
}

public enum SleepTimerPreset: Equatable, Hashable, CaseIterable, Identifiable, Sendable {
    case off
    case minutes15
    case minutes30
    case minutes45
    case minutes60
    case endOfVideo

    public var id: String { label }

    public var label: String {
        switch self {
        case .off: "关闭"
        case .minutes15: "15 分钟"
        case .minutes30: "30 分钟"
        case .minutes45: "45 分钟"
        case .minutes60: "60 分钟"
        case .endOfVideo: "播完当前视频"
        }
    }

    public var durationSeconds: TimeInterval? {
        switch self {
        case .off, .endOfVideo: nil
        case .minutes15: 15 * 60
        case .minutes30: 30 * 60
        case .minutes45: 45 * 60
        case .minutes60: 60 * 60
        }
    }
}

public struct PlaybackStatistics: Equatable, Sendable {
    public let videoWidth: Int
    public let videoHeight: Int
    public let decodedVideoFrames: UInt64
    public let displayedVideoFrames: UInt64
    public let lostPictures: UInt64
    public let decodedAudioBuffers: UInt64
    public let playedAudioBuffers: UInt64
    public let inputBitrateKbps: Double
    public let demuxBitrateKbps: Double
    public let rate: Float
    public let volumeBoost: Float
    public let aspectMode: VideoAspectMode
    public let deinterlaceMode: DeinterlaceMode

    public var resolutionText: String {
        videoWidth > 0 && videoHeight > 0 ? "\(videoWidth) × \(videoHeight)" : "—"
    }

    public init(
        videoWidth: Int,
        videoHeight: Int,
        decodedVideoFrames: UInt64,
        displayedVideoFrames: UInt64,
        lostPictures: UInt64,
        decodedAudioBuffers: UInt64,
        playedAudioBuffers: UInt64,
        inputBitrateKbps: Double,
        demuxBitrateKbps: Double,
        rate: Float,
        volumeBoost: Float,
        aspectMode: VideoAspectMode,
        deinterlaceMode: DeinterlaceMode
    ) {
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
        self.decodedVideoFrames = decodedVideoFrames
        self.displayedVideoFrames = displayedVideoFrames
        self.lostPictures = lostPictures
        self.decodedAudioBuffers = decodedAudioBuffers
        self.playedAudioBuffers = playedAudioBuffers
        self.inputBitrateKbps = inputBitrateKbps
        self.demuxBitrateKbps = demuxBitrateKbps
        self.rate = rate
        self.volumeBoost = volumeBoost
        self.aspectMode = aspectMode
        self.deinterlaceMode = deinterlaceMode
    }
}
