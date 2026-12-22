import AppKit
import SwiftUI

// MARK: - Hex & RGBA Color Utilities

public struct SequoiaRGBA: Sendable, Equatable, Hashable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init(r255: Int, g255: Int, b255: Int, alpha: Double) {
        self.red = Double(r255) / 255.0
        self.green = Double(g255) / 255.0
        self.blue = Double(b255) / 255.0
        self.alpha = alpha
    }

    public var color: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    public var nsColor: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }
}

public extension Color {
    /// Parses `#RRGGBB`, `RRGGBB`, or `#RRGGBBAA` into an sRGB SwiftUI `Color`.
    init(hex: String, opacity: Double = 1.0) {
        let components = Self.parseHexComponents(hex)
        self.init(
            .sRGB,
            red: components.red,
            green: components.green,
            blue: components.blue,
            opacity: components.alpha * opacity
        )
    }

    static func parseHexComponents(_ hex: String) -> (red: Double, green: Double, blue: Double, alpha: Double) {
        let cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)

        switch cleaned.count {
        case 6:
            let r = Double((value & 0xFF0000) >> 16) / 255.0
            let g = Double((value & 0x00FF00) >> 8) / 255.0
            let b = Double(value & 0x0000FF) / 255.0
            return (r, g, b, 1.0)
        case 8:
            let r = Double((value & 0xFF000000) >> 24) / 255.0
            let g = Double((value & 0x00FF0000) >> 16) / 255.0
            let b = Double((value & 0x0000FF00) >> 8) / 255.0
            let a = Double(value & 0x000000FF) / 255.0
            return (r, g, b, a)
        default:
            return (0.5, 0.5, 0.5, 1.0)
        }
    }
}

public extension NSColor {
    /// Parses `#RRGGBB` or `#RRGGBBAA` into an sRGB `NSColor`.
    convenience init(hex: String, alpha: CGFloat = 1.0) {
        let components = Color.parseHexComponents(hex)
        self.init(
            srgbRed: components.red,
            green: components.green,
            blue: components.blue,
            alpha: components.alpha * Double(alpha)
        )
    }
}

// MARK: - Palette Tokens (Exact Parity with src/lib/designSpec.ts)

public struct SequoiaPaletteTokens: Sendable, Equatable {
    public let id: PaletteID
    public let name: String
    public let swatchHex: String
    public let accentDarkHex: String
    public let accentLightHex: String
    public let accentSoftDark: SequoiaRGBA
    public let accentSoftLight: SequoiaRGBA
    public let squircleBgDarkStartHex: String
    public let squircleBgDarkEndHex: String
    public let squircleBgLightStartHex: String
    public let squircleBgLightEndHex: String
    public let squircleGlyphDarkHex: String
    public let squircleGlyphLightHex: String
    /// High-contrast foreground color rendered on top of `accentDark` / `accentLight` fills.
    public let accentForegroundDarkHex: String
    public let accentForegroundLightHex: String

    public var swatchColor: Color { Color(hex: swatchHex) }

    public func accent(isDark: Bool) -> Color {
        Color(hex: isDark ? accentDarkHex : accentLightHex)
    }

    public func accentHex(isDark: Bool) -> String {
        isDark ? accentDarkHex : accentLightHex
    }

    public func accentSoft(isDark: Bool) -> Color {
        (isDark ? accentSoftDark : accentSoftLight).color
    }

    public func accentForeground(isDark: Bool) -> Color {
        Color(hex: isDark ? accentForegroundDarkHex : accentForegroundLightHex)
    }

    public func accentForegroundHex(isDark: Bool) -> String {
        isDark ? accentForegroundDarkHex : accentForegroundLightHex
    }

    public func squircleBgHexPair(isDark: Bool) -> (String, String) {
        isDark
            ? (squircleBgDarkStartHex, squircleBgDarkEndHex)
            : (squircleBgLightStartHex, squircleBgLightEndHex)
    }

    public func squircleBgColors(isDark: Bool) -> [Color] {
        let pair = squircleBgHexPair(isDark: isDark)
        return [Color(hex: pair.0), Color(hex: pair.1)]
    }

    public func squircleGlyphHex(isDark: Bool) -> String {
        isDark ? squircleGlyphDarkHex : squircleGlyphLightHex
    }

    public func squircleGlyphColor(isDark: Bool) -> Color {
        Color(hex: squircleGlyphHex(isDark: isDark))
    }

    public static func tokens(for id: PaletteID) -> SequoiaPaletteTokens {
        switch id {
        case .monochrome:
            return SequoiaPaletteTokens(
                id: .monochrome,
                name: "Pure Monochrome",
                swatchHex: "#71717A",
                accentDarkHex: "#E4E4E7",
                accentLightHex: "#18181B",
                accentSoftDark: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.12),
                accentSoftLight: SequoiaRGBA(r255: 24, g255: 24, b255: 27, alpha: 0.08),
                squircleBgDarkStartHex: "#27272A",
                squircleBgDarkEndHex: "#111113",
                squircleBgLightStartHex: "#27272A",
                squircleBgLightEndHex: "#141416",
                squircleGlyphDarkHex: "#FAFAFA",
                squircleGlyphLightHex: "#FAFAFA",
                accentForegroundDarkHex: "#09090B",
                accentForegroundLightHex: "#FFFFFF"
            )
        case .macosBlue:
            return SequoiaPaletteTokens(
                id: .macosBlue,
                name: "macOS Blue",
                swatchHex: "#007AFF",
                accentDarkHex: "#0A84FF",
                accentLightHex: "#007AFF",
                accentSoftDark: SequoiaRGBA(r255: 10, g255: 132, b255: 255, alpha: 0.18),
                accentSoftLight: SequoiaRGBA(r255: 0, g255: 122, b255: 255, alpha: 0.12),
                squircleBgDarkStartHex: "#1D6FF2",
                squircleBgDarkEndHex: "#0A47B5",
                squircleBgLightStartHex: "#257CFF",
                squircleBgLightEndHex: "#0A54CC",
                squircleGlyphDarkHex: "#FFFFFF",
                squircleGlyphLightHex: "#FFFFFF",
                accentForegroundDarkHex: "#FFFFFF",
                accentForegroundLightHex: "#FFFFFF"
            )
        case .obsidianCyan:
            return SequoiaPaletteTokens(
                id: .obsidianCyan,
                name: "Obsidian Cyan",
                swatchHex: "#06B6D4",
                accentDarkHex: "#22D3EE",
                accentLightHex: "#0891B2",
                accentSoftDark: SequoiaRGBA(r255: 34, g255: 211, b255: 238, alpha: 0.16),
                accentSoftLight: SequoiaRGBA(r255: 8, g255: 145, b255: 178, alpha: 0.12),
                squircleBgDarkStartHex: "#111827",
                squircleBgDarkEndHex: "#090D16",
                squircleBgLightStartHex: "#131C2B",
                squircleBgLightEndHex: "#0B111E",
                squircleGlyphDarkHex: "#38BDF8",
                squircleGlyphLightHex: "#38BDF8",
                accentForegroundDarkHex: "#09090B",
                accentForegroundLightHex: "#FFFFFF"
            )
        case .warmTitanium:
            return SequoiaPaletteTokens(
                id: .warmTitanium,
                name: "Warm Titanium",
                swatchHex: "#A69586",
                accentDarkHex: "#D6C7B8",
                accentLightHex: "#736254",
                accentSoftDark: SequoiaRGBA(r255: 214, g255: 199, b255: 184, alpha: 0.16),
                accentSoftLight: SequoiaRGBA(r255: 115, g255: 98, b255: 84, alpha: 0.12),
                squircleBgDarkStartHex: "#5C5248",
                squircleBgDarkEndHex: "#332D27",
                squircleBgLightStartHex: "#6C6054",
                squircleBgLightEndHex: "#3F3831",
                squircleGlyphDarkHex: "#F7F3EE",
                squircleGlyphLightHex: "#F7F3EE",
                accentForegroundDarkHex: "#09090B",
                accentForegroundLightHex: "#FFFFFF"
            )
        case .emerald:
            return SequoiaPaletteTokens(
                id: .emerald,
                name: "Forest Emerald",
                swatchHex: "#10B981",
                accentDarkHex: "#34D399",
                accentLightHex: "#059669",
                accentSoftDark: SequoiaRGBA(r255: 52, g255: 211, b255: 153, alpha: 0.16),
                accentSoftLight: SequoiaRGBA(r255: 5, g255: 150, b255: 105, alpha: 0.12),
                squircleBgDarkStartHex: "#106B52",
                squircleBgDarkEndHex: "#083D2E",
                squircleBgLightStartHex: "#127A5E",
                squircleBgLightEndHex: "#0A4937",
                squircleGlyphDarkHex: "#ECFDF5",
                squircleGlyphLightHex: "#ECFDF5",
                accentForegroundDarkHex: "#09090B",
                accentForegroundLightHex: "#FFFFFF"
            )
        }
    }
}

public extension PaletteID {
    var tokens: SequoiaPaletteTokens {
        SequoiaPaletteTokens.tokens(for: self)
    }
}

// MARK: - Vibrancy Tokens (Exact Parity with src/lib/designSpec.ts)

public struct SequoiaVibrancyTokens: Sendable, Equatable {
    public let id: VibrancyID
    public let label: String
    public let swiftUIMaterialName: String
    public let blurRadiusPt: CGFloat
    public let darkSurfaceTint: SequoiaRGBA
    public let lightSurfaceTint: SequoiaRGBA
    public let darkChromeTint: SequoiaRGBA
    public let lightChromeTint: SequoiaRGBA

    public var nsVisualEffectMaterial: NSVisualEffectView.Material {
        switch id {
        case .ultraThin: return .hudWindow
        case .thin: return .sidebar
        case .solidMinimal: return .windowBackground
        }
    }

    public func chromeTint(isDark: Bool) -> Color {
        (isDark ? darkChromeTint : lightChromeTint).color
    }

    public func surfaceTint(isDark: Bool) -> Color {
        (isDark ? darkSurfaceTint : lightSurfaceTint).color
    }

    public static func tokens(for id: VibrancyID) -> SequoiaVibrancyTokens {
        switch id {
        case .ultraThin:
            return SequoiaVibrancyTokens(
                id: .ultraThin,
                label: "Ultra Thin",
                swiftUIMaterialName: ".ultraThinMaterial",
                blurRadiusPt: 28,
                darkSurfaceTint: SequoiaRGBA(r255: 20, g255: 21, b255: 26, alpha: 0.56),
                lightSurfaceTint: SequoiaRGBA(r255: 248, g255: 249, b255: 251, alpha: 0.64),
                darkChromeTint: SequoiaRGBA(r255: 18, g255: 19, b255: 24, alpha: 0.48),
                lightChromeTint: SequoiaRGBA(r255: 246, g255: 247, b255: 250, alpha: 0.56)
            )
        case .thin:
            return SequoiaVibrancyTokens(
                id: .thin,
                label: "Thin",
                swiftUIMaterialName: ".thinMaterial",
                blurRadiusPt: 22,
                darkSurfaceTint: SequoiaRGBA(r255: 22, g255: 23, b255: 28, alpha: 0.74),
                lightSurfaceTint: SequoiaRGBA(r255: 246, g255: 247, b255: 249, alpha: 0.78),
                darkChromeTint: SequoiaRGBA(r255: 20, g255: 21, b255: 26, alpha: 0.68),
                lightChromeTint: SequoiaRGBA(r255: 242, g255: 244, b255: 247, alpha: 0.74)
            )
        case .solidMinimal:
            return SequoiaVibrancyTokens(
                id: .solidMinimal,
                label: "Solid Minimal",
                swiftUIMaterialName: ".regularMaterial",
                blurRadiusPt: 10,
                darkSurfaceTint: SequoiaRGBA(r255: 23, g255: 24, b255: 28, alpha: 0.94),
                lightSurfaceTint: SequoiaRGBA(r255: 247, g255: 248, b255: 250, alpha: 0.96),
                darkChromeTint: SequoiaRGBA(r255: 20, g255: 21, b255: 25, alpha: 0.92),
                lightChromeTint: SequoiaRGBA(r255: 242, g255: 243, b255: 246, alpha: 0.94)
            )
        }
    }
}

public extension VibrancyID {
    var tokens: SequoiaVibrancyTokens {
        SequoiaVibrancyTokens.tokens(for: self)
    }
}

// MARK: - Theme Surface & Hairline Tokens (Exact Parity with src/lib/designSpec.ts)

public struct SequoiaThemeTokens: Sendable, Equatable {
    public let isDark: Bool
    public let windowBackgroundHex: String
    public let viewportSurfaceHex: String
    public let hairlineBorder: SequoiaRGBA
    public let subtleDivider: SequoiaRGBA
    public let windowBorder: SequoiaRGBA
    public let textPrimaryHex: String
    public let textSecondaryHex: String
    public let textMutedHex: String
    public let controlFill: SequoiaRGBA
    public let controlHoverFill: SequoiaRGBA
    public let controlFocusedFill: SequoiaRGBA
    public let controlBorder: SequoiaRGBA
    public let controlActiveBorder: SequoiaRGBA
    public let controlFocusedBorder: SequoiaRGBA
    public let cardFill: SequoiaRGBA
    public let cardHoverFill: SequoiaRGBA
    public let cardBorder: SequoiaRGBA
    public let cardHoverBorder: SequoiaRGBA
    public let dialogBackdrop: SequoiaRGBA
    public let dialogSurface: SequoiaRGBA
    public let commandSurface: SequoiaRGBA
    public let dialogBorder: SequoiaRGBA
    public let segmentedTrackFill: SequoiaRGBA
    public let segmentedSelectedFill: SequoiaRGBA
    public let switchOffTrackFill: SequoiaRGBA
    public let switchOffThumbHex: String
    public let classicActiveTabFill: SequoiaRGBA

    public var windowBackground: Color { Color(hex: windowBackgroundHex) }
    public var viewportSurface: Color { Color(hex: viewportSurfaceHex) }
    public var textPrimary: Color { Color(hex: textPrimaryHex) }
    public var textSecondary: Color { Color(hex: textSecondaryHex) }
    public var textMuted: Color { Color(hex: textMutedHex) }
    public var switchOffThumb: Color { Color(hex: switchOffThumbHex) }

    public static let dark = SequoiaThemeTokens(
        isDark: true,
        windowBackgroundHex: "#141519",
        viewportSurfaceHex: "#111216",
        hairlineBorder: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.09),
        subtleDivider: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.07),
        windowBorder: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.13),
        textPrimaryHex: "#F4F4F6",
        textSecondaryHex: "#A1A1AA",
        textMutedHex: "#71717A",
        controlFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.055),
        controlHoverFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.085),
        controlFocusedFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.11),
        controlBorder: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.08),
        controlActiveBorder: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.15),
        controlFocusedBorder: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.25),
        cardFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.035),
        cardHoverFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.075),
        cardBorder: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.07),
        cardHoverBorder: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.16),
        dialogBackdrop: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.45),
        dialogSurface: SequoiaRGBA(r255: 24, g255: 25, b255: 32, alpha: 0.94),
        commandSurface: SequoiaRGBA(r255: 25, g255: 26, b255: 32, alpha: 0.90),
        dialogBorder: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.13),
        segmentedTrackFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.07),
        segmentedSelectedFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.16),
        switchOffTrackFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.18),
        switchOffThumbHex: "#09090B",
        classicActiveTabFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.10)
    )

    public static let light = SequoiaThemeTokens(
        isDark: false,
        windowBackgroundHex: "#F7F8FA",
        viewportSurfaceHex: "#FFFFFF",
        hairlineBorder: SequoiaRGBA(r255: 15, g255: 23, b255: 42, alpha: 0.09),
        subtleDivider: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.06),
        windowBorder: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.14),
        textPrimaryHex: "#111318",
        textSecondaryHex: "#525866",
        textMutedHex: "#6B7280",
        controlFill: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.04),
        controlHoverFill: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.065),
        controlFocusedFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.95),
        controlBorder: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.07),
        controlActiveBorder: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.12),
        controlFocusedBorder: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.20),
        cardFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.55),
        cardHoverFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.90),
        cardBorder: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.06),
        cardHoverBorder: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.13),
        dialogBackdrop: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.25),
        dialogSurface: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.92),
        commandSurface: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.88),
        dialogBorder: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.12),
        segmentedTrackFill: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.05),
        segmentedSelectedFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 1.0),
        switchOffTrackFill: SequoiaRGBA(r255: 0, g255: 0, b255: 0, alpha: 0.15),
        switchOffThumbHex: "#FFFFFF",
        classicActiveTabFill: SequoiaRGBA(r255: 255, g255: 255, b255: 255, alpha: 0.85)
    )

    public static func tokens(isDark: Bool) -> SequoiaThemeTokens {
        isDark ? .dark : .light
    }
}

// MARK: - Corner Precision Continuous Geometry

public extension CornerRadiusID {
    var outerCGFloat: CGFloat { CGFloat(outerRadiusPt) }
    var innerCGFloat: CGFloat { CGFloat(innerRadiusPt) }

    var outerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: outerCGFloat, style: .continuous)
    }

    var innerShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: innerCGFloat, style: .continuous)
    }

    var dialogCornerRadius: CGFloat {
        max(outerCGFloat + 4, 14)
    }

    var commandCornerRadius: CGFloat {
        max(outerCGFloat + 2, 12)
    }

    var startInputCornerRadius: CGFloat {
        max(outerCGFloat + 2, 10)
    }
}

// MARK: - Motion Curves (135ms cubic-bezier(0.16, 1, 0.3, 1))

public enum SequoiaMotion {
    public static let snappyDuration: Double = 0.135
    public static let commandPresentDuration: Double = 0.140

    public static func snappy(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return .timingCurve(0.16, 1.0, 0.3, 1.0, duration: snappyDuration)
    }

    public static func commandPresent(reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return .timingCurve(0.16, 1.0, 0.3, 1.0, duration: commandPresentDuration)
    }
}

// MARK: - Layout Constants & Helpers

public enum SequoiaLayoutMetrics {
    public static let sidebarExpandedWidth: CGFloat = 216
    public static let sidebarCollapsedBarHeight: CGFloat = 40
    public static let compactTopBarHeight: CGFloat = 42
    public static let classicTopTabRowHeight: CGFloat = 36
    public static let classicTopNavRowHeight: CGFloat = 38
    public static let classicTopTotalHeight: CGFloat = 74
    /// Horizontal leading clearance for native macOS traffic lights under `.fullSizeContentView`.
    public static let trafficLightsSidebarLeadingInset: CGFloat = 68
    public static let trafficLightsTopBarLeadingInset: CGFloat = 74
    public static let windowCornerRadius: CGFloat = 12
}

public extension BrowserSpace {
    func dotColor(isDark: Bool) -> Color {
        Color(hex: isDark ? dotColorHexDark : dotColorHexLight)
    }
}

public extension ThemePreference {
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    func resolvedIsDark(systemColorScheme: ColorScheme) -> Bool {
        switch self {
        case .dark: return true
        case .light: return false
        case .system: return systemColorScheme == .dark
        }
    }
}

// MARK: - WCAG Contrast Verification Helper

public enum SequoiaContrast {
    /// Computes WCAG 2.1 relative luminance for an sRGB `#RRGGBB` hex string.
    public static func relativeLuminance(hex: String) -> Double {
        let (r, g, b, _) = Color.parseHexComponents(hex)
        func linearize(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    /// Computes WCAG 2.1 contrast ratio (`1.0` to `21.0`) between two `#RRGGBB` hex colors.
    public static func contrastRatio(hexA: String, hexB: String) -> Double {
        let l1 = relativeLuminance(hex: hexA)
        let l2 = relativeLuminance(hex: hexB)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }
}
