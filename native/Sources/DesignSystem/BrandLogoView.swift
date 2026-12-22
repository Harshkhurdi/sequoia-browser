import SwiftUI

public enum BrandLogoVariant: Sendable, Equatable {
    /// macOS continuous squircle with palette gradient, rim highlight, and glyph (App Icon & Start Page 52pt).
    case squircle
    /// Unboxed vector glyph rendered in the palette accent color.
    case mark
    /// Monochrome vector glyph inheriting foreground tint (toolbar / sidebar / menu bar 15–16pt).
    case mono
}

/// Exact vector geometry builders matching `src/components/BrandLogo.tsx` (`viewBox="0 0 100 100"`).
///
/// Preserves the documented intentional optical distinction between the Finder `AppIcon.icns`
/// (rendered from `design-assets/logo-prism-slash.png`) and the in-app `BrandLogo.tsx` coordinates.
public enum BrandLogoGeometry {
    public static func prismSlashPrimary(in size: CGSize) -> Path {
        let sx = size.width / 100.0
        let sy = size.height / 100.0
        var path = Path()
        // M44 24L77 24L56 76L23 76Z
        path.move(to: CGPoint(x: 44 * sx, y: 24 * sy))
        path.addLine(to: CGPoint(x: 77 * sx, y: 24 * sy))
        path.addLine(to: CGPoint(x: 56 * sx, y: 76 * sy))
        path.addLine(to: CGPoint(x: 23 * sx, y: 76 * sy))
        path.closeSubpath()
        return path
    }

    public static func prismSlashSecondary(in size: CGSize) -> Path {
        let sx = size.width / 100.0
        let sy = size.height / 100.0
        var path = Path()
        // M59 41L83 41L69 76L45 76Z
        path.move(to: CGPoint(x: 59 * sx, y: 41 * sy))
        path.addLine(to: CGPoint(x: 83 * sx, y: 41 * sy))
        path.addLine(to: CGPoint(x: 69 * sx, y: 76 * sy))
        path.addLine(to: CGPoint(x: 45 * sx, y: 76 * sy))
        path.closeSubpath()
        return path
    }

    public static func kineticArcRing(in size: CGSize) -> Path {
        let scale = min(size.width, size.height) / 100.0
        let ox = (size.width - 100.0 * scale) * 0.5
        let oy = (size.height - 100.0 * scale) * 0.5
        var path = Path()
        // SVG: M68.5 31.5 A26 26 0 1 0 76 50 (center 50,50, radius 26, 315° CCW in screen space).
        // In SwiftUI y-down coordinates, `clockwise: true` sweeps counter-clockwise from -45° through -90°, -180°, -270° to 0°.
        path.addArc(
            center: CGPoint(x: ox + 50.0 * scale, y: oy + 50.0 * scale),
            radius: 26.0 * scale,
            startAngle: .degrees(-45),
            endAngle: .degrees(0),
            clockwise: true
        )
        return path
    }

    public static func kineticArcNotch(in size: CGSize) -> Path {
        let sx = size.width / 100.0
        let sy = size.height / 100.0
        var path = Path()
        // M56 30L77 30L66.5 49Z
        path.move(to: CGPoint(x: 56 * sx, y: 30 * sy))
        path.addLine(to: CGPoint(x: 77 * sx, y: 30 * sy))
        path.addLine(to: CGPoint(x: 66.5 * sx, y: 49 * sy))
        path.closeSubpath()
        return path
    }

    public static func veloMonolithPrimary(in size: CGSize) -> Path {
        let sx = size.width / 100.0
        let sy = size.height / 100.0
        var path = Path()
        // M25 28L46 28L58 73L37 73Z
        path.move(to: CGPoint(x: 25 * sx, y: 28 * sy))
        path.addLine(to: CGPoint(x: 46 * sx, y: 28 * sy))
        path.addLine(to: CGPoint(x: 58 * sx, y: 73 * sy))
        path.addLine(to: CGPoint(x: 37 * sx, y: 73 * sy))
        path.closeSubpath()
        return path
    }

    public static func veloMonolithSecondary(in size: CGSize) -> Path {
        let sx = size.width / 100.0
        let sy = size.height / 100.0
        var path = Path()
        // M54 28L75 28L58 73L46 50Z
        path.move(to: CGPoint(x: 54 * sx, y: 28 * sy))
        path.addLine(to: CGPoint(x: 75 * sx, y: 28 * sy))
        path.addLine(to: CGPoint(x: 58 * sx, y: 73 * sy))
        path.addLine(to: CGPoint(x: 46 * sx, y: 50 * sy))
        path.closeSubpath()
        return path
    }

    public static func pureApertureOuterCircle(in size: CGSize) -> Path {
        let scale = min(size.width, size.height) / 100.0
        let ox = (size.width - 100.0 * scale) * 0.5
        let oy = (size.height - 100.0 * scale) * 0.5
        let r = 24.0 * scale
        return Path(ellipseIn: CGRect(x: ox + 50.0 * scale - r, y: oy + 50.0 * scale - r, width: r * 2, height: r * 2))
    }

    public static func pureApertureBlade(in size: CGSize) -> Path {
        let sx = size.width / 100.0
        let sy = size.height / 100.0
        var path = Path()
        // M50 26L61 44H39Z
        path.move(to: CGPoint(x: 50 * sx, y: 26 * sy))
        path.addLine(to: CGPoint(x: 61 * sx, y: 44 * sy))
        path.addLine(to: CGPoint(x: 39 * sx, y: 44 * sy))
        path.closeSubpath()
        return path
    }

    public static func pureApertureCenterDot(in size: CGSize) -> Path {
        let scale = min(size.width, size.height) / 100.0
        let ox = (size.width - 100.0 * scale) * 0.5
        let oy = (size.height - 100.0 * scale) * 0.5
        let r = 7.0 * scale
        return Path(ellipseIn: CGRect(x: ox + 50.0 * scale - r, y: oy + 50.0 * scale - r, width: r * 2, height: r * 2))
    }
}

/// Renders all 4 original Sequoia Browser vector brand marks in `.squircle`, `.mark`, or `.mono` variants.
@MainActor
public struct BrandLogoView: View {
    public let logoID: BrandLogoID
    public let paletteID: PaletteID
    public let isDark: Bool
    public let variant: BrandLogoVariant
    public let size: CGFloat
    public let monoColor: Color?

    public init(
        logoID: BrandLogoID,
        paletteID: PaletteID,
        isDark: Bool = true,
        variant: BrandLogoVariant,
        size: CGFloat = 44,
        monoColor: Color? = nil
    ) {
        self.logoID = logoID
        self.paletteID = paletteID
        self.isDark = isDark
        self.variant = variant
        self.size = size
        self.monoColor = monoColor
    }

    private var palette: SequoiaPaletteTokens {
        paletteID.tokens
    }

    public var body: some View {
        Canvas { context, canvasSize in
            let scale = min(canvasSize.width, canvasSize.height) / 100.0

            if variant == .squircle {
                drawSquircle(in: &context, canvasSize: canvasSize, scale: scale)
            }

            let glyphColor: Color
            switch variant {
            case .squircle:
                glyphColor = palette.squircleGlyphColor(isDark: isDark)
            case .mark:
                glyphColor = palette.accent(isDark: isDark)
            case .mono:
                glyphColor = monoColor ?? (isDark ? Color(hex: "#D4D4D8") : Color(hex: "#52525B"))
            }

            drawGlyph(in: &context, canvasSize: canvasSize, scale: scale, color: glyphColor)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func drawSquircle(in context: inout GraphicsContext, canvasSize: CGSize, scale: CGFloat) {
        let sx = canvasSize.width / 100.0
        let sy = canvasSize.height / 100.0

        // rect x="4" y="4" width="92" height="92" rx="22"
        let bgRect = CGRect(x: 4 * sx, y: 4 * sy, width: 92 * sx, height: 92 * sy)
        let bgPath = Path(roundedRect: bgRect, cornerRadius: 22 * scale, style: .continuous)
        let bgColors = palette.squircleBgColors(isDark: isDark)
        let bgGradient = Gradient(colors: bgColors)
        context.fill(
            bgPath,
            with: .linearGradient(
                bgGradient,
                startPoint: CGPoint(x: 16 * sx, y: 6 * sy),
                endPoint: CGPoint(x: 84 * sx, y: 94 * sy)
            )
        )

        // rect x="4.75" y="4.75" width="90.5" height="90.5" rx="21.25" strokeWidth="1.5"
        let rimRect = CGRect(x: 4.75 * sx, y: 4.75 * sy, width: 90.5 * sx, height: 90.5 * sy)
        let rimPath = Path(roundedRect: rimRect, cornerRadius: 21.25 * scale, style: .continuous)
        let rimGradient = Gradient(stops: [
            .init(color: Color.white.opacity(0.32), location: 0.0),
            .init(color: Color.white.opacity(0.06), location: 0.45),
            .init(color: Color.black.opacity(0.28), location: 1.0),
        ])
        context.stroke(
            rimPath,
            with: .linearGradient(
                rimGradient,
                startPoint: CGPoint(x: 50 * sx, y: 4 * sy),
                endPoint: CGPoint(x: 50 * sx, y: 96 * sy)
            ),
            lineWidth: max(0.75, 1.5 * scale)
        )
    }

    private func drawGlyph(in context: inout GraphicsContext, canvasSize: CGSize, scale: CGFloat, color: Color) {
        switch logoID {
        case .prismSlash:
            context.fill(
                BrandLogoGeometry.prismSlashPrimary(in: canvasSize),
                with: .color(color.opacity(0.96))
            )
            context.fill(
                BrandLogoGeometry.prismSlashSecondary(in: canvasSize),
                with: .color(color.opacity(0.38))
            )

        case .kineticArc:
            context.stroke(
                BrandLogoGeometry.kineticArcRing(in: canvasSize),
                with: .color(color),
                style: StrokeStyle(lineWidth: 9.5 * scale, lineCap: .round)
            )
            context.fill(
                BrandLogoGeometry.kineticArcNotch(in: canvasSize),
                with: .color(color.opacity(0.94))
            )

        case .veloMonolith:
            context.fill(
                BrandLogoGeometry.veloMonolithPrimary(in: canvasSize),
                with: .color(color.opacity(0.96))
            )
            context.fill(
                BrandLogoGeometry.veloMonolithSecondary(in: canvasSize),
                with: .color(color.opacity(0.44))
            )

        case .pureAperture:
            context.stroke(
                BrandLogoGeometry.pureApertureOuterCircle(in: canvasSize),
                with: .color(color),
                style: StrokeStyle(lineWidth: 8.5 * scale)
            )
            context.fill(
                BrandLogoGeometry.pureApertureBlade(in: canvasSize),
                with: .color(color.opacity(0.28))
            )
            context.fill(
                BrandLogoGeometry.pureApertureCenterDot(in: canvasSize),
                with: .color(color)
            )
        }
    }
}
