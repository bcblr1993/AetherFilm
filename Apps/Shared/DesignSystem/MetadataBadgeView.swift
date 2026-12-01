import FilmDomain
import SwiftUI

/// 语义化媒体规格标签（DoVi/HDR、4K/1080p、Atmos/TrueHD、HEVC/AV1、SxxExx 等）。
struct MetadataBadgeView: View {
    enum Kind: Hashable, Sendable {
        case episode
        case hdr
        case resolution
        case audio
        case codec
        case format
        case neutral

        static func classify(_ text: String) -> Kind {
            let upper = text.uppercased()
            if upper.hasPrefix("S") && upper.contains("E") && upper.count <= 8 {
                return .episode
            }
            if upper.hasPrefix("E") && upper.dropFirst().allSatisfy(\.isNumber) && !upper.dropFirst().isEmpty {
                return .episode
            }
            if ["DOVI", "HDR10+", "HDR", "HLG", "HDR10"].contains(upper) {
                return .hdr
            }
            if ["4K", "2160P", "1080P", "720P", "480P", "UHD"].contains(upper) {
                return .resolution
            }
            if ["ATMOS", "TRUEHD", "DTS-HD", "DTS", "DD+", "AC3", "FLAC", "AAC"].contains(upper) {
                return .audio
            }
            if ["HEVC", "AV1", "H.264", "VP9"].contains(upper) {
                return .codec
            }
            return .neutral
        }
    }

    let text: String
    let kind: Kind
    var compact = false

    init(_ text: String, kind: Kind? = nil, compact: Bool = false) {
        self.text = text
        self.kind = kind ?? Kind.classify(text)
        self.compact = compact
    }

    var body: some View {
        Text(text)
            .font(compact ? .caption2.weight(.semibold) : .caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, compact ? 5 : 6)
            .padding(.vertical, compact ? 1.5 : 2)
            .background(backgroundColor, in: pillShape)
            .overlay(
                pillShape.strokeBorder(borderColor, lineWidth: kind == .episode ? 0 : 0.5)
            )
    }

    private var pillShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: kind == .episode ? 6 : 5, style: .continuous)
    }

    private var foregroundColor: Color {
        switch kind {
        case .episode:
            return .white
        case .hdr:
            return AetherTheme.hdrGold
        case .resolution:
            return AetherTheme.brandAccent
        case .audio:
            return AetherTheme.audioTeal
        case .codec, .neutral:
            return .secondary
        case .format:
            return .primary
        }
    }

    private var backgroundColor: Color {
        switch kind {
        case .episode:
            return AetherTheme.brandAccent
        case .hdr:
            return AetherTheme.hdrGold.opacity(0.16)
        case .resolution:
            return AetherTheme.brandAccent.opacity(0.14)
        case .audio:
            return AetherTheme.audioTeal.opacity(0.15)
        case .codec, .neutral:
            return Color.primary.opacity(0.07)
        case .format:
            return Color.primary.opacity(0.10)
        }
    }

    private var borderColor: Color {
        switch kind {
        case .episode:
            return .clear
        case .hdr:
            return AetherTheme.hdrGold.opacity(0.36)
        case .resolution:
            return AetherTheme.brandAccent.opacity(0.32)
        case .audio:
            return AetherTheme.audioTeal.opacity(0.34)
        case .codec, .neutral, .format:
            return Color.primary.opacity(0.10)
        }
    }
}

/// 自适应换行的流式标签容器：在 620×440 窄窗口或 `.accessibility3` 动态字体下自动换行，避免裁切。
struct BadgeFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let itemProposal = maxWidth.isFinite ? ProposedViewSize(width: maxWidth, height: nil) : .unspecified
            let size = subview.sizeThatFits(itemProposal)
            if currentX > 0 && currentX + size.width > maxWidth {
                maxRowWidth = max(maxRowWidth, currentX - horizontalSpacing)
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        maxRowWidth = max(maxRowWidth, max(0, currentX - horizontalSpacing))
        let totalHeight = currentY + rowHeight
        return CGSize(width: maxWidth.isFinite ? min(maxWidth, maxRowWidth) : maxRowWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let itemProposal = ProposedViewSize(width: maxWidth, height: nil)
            let size = subview.sizeThatFits(itemProposal)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX + 0.5 {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: min(size.width, maxWidth), height: size.height)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// 组合展示格式与解析后的媒体规格标签。
struct MetadataBadgeStrip: View {
    let formatText: String
    let metadata: MediaMetadata
    var includeEpisode = true
    var maxTechBadges = 4
    var compact = false

    private var techBadges: [(text: String, kind: MetadataBadgeView.Kind)] {
        var result: [(String, MetadataBadgeView.Kind)] = []
        if includeEpisode, let episode = metadata.episodeCode {
            result.append((episode, .episode))
        }
        if let hdr = metadata.hdrFormat {
            result.append((hdr, .hdr))
        }
        if let resolution = metadata.resolution {
            result.append((resolution, .resolution))
        }
        if let audio = metadata.audioCodec {
            result.append((audio, .audio))
        }
        if let codec = metadata.videoCodec {
            result.append((codec, .codec))
        }
        if let source = metadata.source {
            result.append((source, .neutral))
        }
        return Array(result.prefix(maxTechBadges))
    }

    var body: some View {
        BadgeFlowLayout(horizontalSpacing: compact ? 4 : 5, verticalSpacing: compact ? 3 : 4) {
            MetadataBadgeView(formatText, kind: .format, compact: compact)
            ForEach(Array(techBadges.enumerated()), id: \.offset) { _, badge in
                MetadataBadgeView(badge.text, kind: badge.kind, compact: compact)
                    .accessibilityHidden(true)
            }
        }
    }
}
