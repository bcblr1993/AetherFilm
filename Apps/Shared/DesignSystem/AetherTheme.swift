import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// AetherFilm 视觉主题与自适应 Liquid Glass 样式工具。
enum AetherTheme {
    /// AetherFilm 靛青-紫罗兰玻璃品牌强调色（亮/暗模式自适应，基色 `#3A5BD9`）。
    static var brandAccent: Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]) == .darkAqua
                || appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]) == .vibrantDark
            if isDark {
                return NSColor(red: 0x5B / 255.0, green: 0x7B / 255.0, blue: 0xF5 / 255.0, alpha: 1.0)
            }
            return NSColor(red: 0x3A / 255.0, green: 0x5B / 255.0, blue: 0xD9 / 255.0, alpha: 1.0)
        })
        #elseif canImport(UIKit)
        Color(uiColor: UIColor { traits in
            if traits.userInterfaceStyle == .dark {
                return UIColor(red: 0x5B / 255.0, green: 0x7B / 255.0, blue: 0xF5 / 255.0, alpha: 1.0)
            }
            return UIColor(red: 0x3A / 255.0, green: 0x5B / 255.0, blue: 0xD9 / 255.0, alpha: 1.0)
        })
        #else
        Color(red: 0x3A / 255.0, green: 0x5B / 255.0, blue: 0xD9 / 255.0)
        #endif
    }

    /// 语义化标签配色
    static let hdrGold = Color(red: 0.90, green: 0.62, blue: 0.14)
    static let resolutionIndigo = Color(red: 0x3A / 255.0, green: 0x5B / 255.0, blue: 0xD9 / 255.0)
    static let audioTeal = Color(red: 0.08, green: 0.64, blue: 0.72)

    /// 为影片卡片生成确定性的电影海报质感渐变色。
    static func posterGradient(for seed: String) -> LinearGradient {
        let palettes: [(Color, Color, Color)] = [
            (Color(red: 0.11, green: 0.16, blue: 0.36), Color(red: 0.22, green: 0.28, blue: 0.62), Color(red: 0.09, green: 0.11, blue: 0.22)),
            (Color(red: 0.17, green: 0.13, blue: 0.36), Color(red: 0.35, green: 0.22, blue: 0.64), Color(red: 0.10, green: 0.08, blue: 0.20)),
            (Color(red: 0.07, green: 0.22, blue: 0.30), Color(red: 0.12, green: 0.42, blue: 0.54), Color(red: 0.06, green: 0.13, blue: 0.20)),
            (Color(red: 0.24, green: 0.15, blue: 0.28), Color(red: 0.48, green: 0.24, blue: 0.38), Color(red: 0.13, green: 0.09, blue: 0.16)),
            (Color(red: 0.13, green: 0.20, blue: 0.28), Color(red: 0.24, green: 0.37, blue: 0.52), Color(red: 0.08, green: 0.12, blue: 0.18)),
            (Color(red: 0.22, green: 0.18, blue: 0.14), Color(red: 0.44, green: 0.31, blue: 0.18), Color(red: 0.12, green: 0.10, blue: 0.09))
        ]
        var hash: UInt64 = 14695981039346656037
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let palette = palettes[Int(hash % UInt64(palettes.count))]
        return LinearGradient(
            colors: [palette.0, palette.1, palette.2],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

/// 自适应 Liquid Glass 卡片修饰符：在开启「降低透明度」时自动切换为高对比度不透明材质与细边框。
private struct AdaptiveGlassCardModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(.regularMaterial, in: shape)
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
                )
        } else {
            content
                .glassEffect(in: .rect(cornerRadius: cornerRadius))
        }
    }
}

/// 自适应 Liquid Glass 胶囊修饰符：用于面包屑、常用目录与筛选芯片。
private struct AdaptiveGlassCapsuleModifier: ViewModifier {
    let isProminent: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(
                    isProminent ? AnyShapeStyle(AetherTheme.brandAccent.opacity(0.22)) : AnyShapeStyle(.regularMaterial),
                    in: Capsule()
                )
                .overlay(
                    Capsule().strokeBorder(
                        isProminent ? AetherTheme.brandAccent.opacity(0.65) : Color.primary.opacity(0.18),
                        lineWidth: 1
                    )
                )
        } else if isProminent {
            content
                .glassEffect(.regular.tint(AetherTheme.brandAccent.opacity(0.28)), in: .capsule)
        } else {
            content
                .glassEffect(in: .capsule)
        }
    }
}

extension View {
    func adaptiveGlassCard(cornerRadius: CGFloat = 14) -> some View {
        modifier(AdaptiveGlassCardModifier(cornerRadius: cornerRadius))
    }

    func adaptiveGlassCapsule(isProminent: Bool = false) -> some View {
        modifier(AdaptiveGlassCapsuleModifier(isProminent: isProminent))
    }
}
