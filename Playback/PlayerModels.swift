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
