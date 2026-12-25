import AppKit
import SwiftUI

// MARK: - Native Sequoia Music Artwork (Zero External / AI Cover Assets)

public enum SequoiaMusicArtworkContent: Equatable {
    case ambient(AmbientPreset)
    case local(LocalAudioTrack)
    case webMedia(WebMediaSnapshot)
}

/// Renders native Sequoia optical-glass gradient artwork for ambient synth presets and web media,
/// or user-provided embedded local-file cover art via `NSImage(data:)`.
/// Strictly adheres to `ARTWORK.md` and `PRIVACY.md` (zero remote artwork requests, zero AI cover assets).
@MainActor
public struct SequoiaMusicArtworkView: View {
    public let content: SequoiaMusicArtworkContent
    public let size: CGFloat
    public let cornerRadius: CGFloat
    public let isDark: Bool

    public init(
        content: SequoiaMusicArtworkContent,
        size: CGFloat,
        cornerRadius: CGFloat,
        isDark: Bool
    ) {
        self.content = content
        self.size = size
        self.cornerRadius = cornerRadius
        self.isDark = isDark
    }

    public init(
        controller: MusicController,
        size: CGFloat,
        cornerRadius: CGFloat,
        isDark: Bool
    ) {
        let resolved: SequoiaMusicArtworkContent
        switch controller.activeSource {
        case .ambient:
            resolved = .ambient(controller.activeAmbientPreset)
        case .localFile:
            if let track = controller.activeLocalTrack {
                resolved = .local(track)
            } else {
                resolved = .ambient(controller.activeAmbientPreset)
            }
        case .webMedia:
            if let web = controller.activeWebMedia {
                resolved = .webMedia(web)
            } else {
                resolved = .ambient(controller.activeAmbientPreset)
            }
        }
        self.content = resolved
        self.size = size
        self.cornerRadius = cornerRadius
        self.isDark = isDark
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    public var body: some View {
        ZStack {
            artworkLayer
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.08),
                lineWidth: 1
            )
        )
        .shadow(color: Color.black.opacity(isDark ? 0.28 : 0.10), radius: size >= 64 ? 8 : 2, y: 1)
    }

    @ViewBuilder
    private var artworkLayer: some View {
        switch content {
        case .ambient(let preset):
            ambientGradientArt(
                topHex: preset.gradientTopHex,
                bottomHex: preset.gradientBottomHex,
                symbolName: "opticaldisc"
            )

        case .local(let track):
            if let data = track.artworkJPEGData, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
            } else {
                ambientGradientArt(
                    topHex: "#25293A",
                    bottomHex: "#11141E",
                    symbolName: "opticaldisc"
                )
            }

        case .webMedia(let media):
            if media.isPrivate {
                ambientGradientArt(
                    topHex: "#31204A",
                    bottomHex: "#141020",
                    symbolName: "eye.slash"
                )
            } else {
                ambientGradientArt(
                    topHex: "#1B2838",
                    bottomHex: "#0D131D",
                    symbolName: media.hasVideo ? "play.rectangle.fill" : "waveform"
                )
            }
        }
    }

    private func ambientGradientArt(
        topHex: String,
        bottomHex: String,
        symbolName: String
    ) -> some View {
        let topLum = SequoiaContrast.relativeLuminance(hex: topHex)
        let isLightSurface = topLum > 0.45
        let glyphColor = isLightSurface
            ? Color(hex: "#1B1E26", opacity: 0.72)
            : Color.white.opacity(0.76)

        return ZStack {
            LinearGradient(
                colors: [Color(hex: topHex), Color(hex: bottomHex)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Subtle diagonal optical glass prism sheen
            LinearGradient(
                colors: [
                    Color.white.opacity(isLightSurface ? 0.34 : 0.16),
                    Color.white.opacity(0.02),
                    Color.clear,
                    Color.white.opacity(isLightSurface ? 0.14 : 0.06),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Soft radial optical highlight in upper-left quadrant
            RadialGradient(
                colors: [
                    Color.white.opacity(isLightSurface ? 0.28 : 0.15),
                    Color.clear,
                ],
                center: UnitPoint(x: 0.25, y: 0.22),
                startRadius: 1,
                endRadius: size * 0.78
            )

            Image(systemName: symbolName)
                .font(.system(size: max(11, round(size * 0.42)), weight: .light))
                .foregroundStyle(glyphColor)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Live Animated 3-Bar Equalizer

/// Subtle 3-bar accent equalizer displayed in the Now Playing header when actively playing & unmuted.
/// Honors `accessibilityReduceMotion` by rendering calm static bars when Reduce Motion is enabled.
@MainActor
public struct MusicEqualizerBarsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let accentColor: Color
    public let isAnimating: Bool

    @State private var phaseToggle: Bool = false

    public init(accentColor: Color, isAnimating: Bool) {
        self.accentColor = accentColor
        self.isAnimating = isAnimating
    }

    public var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            bar(height: barHeight(index: 0))
            bar(height: barHeight(index: 1))
            bar(height: barHeight(index: 2))
        }
        .frame(height: 10, alignment: .bottom)
        .onAppear {
            if isAnimating && !reduceMotion {
                withAnimation(.easeInOut(duration: 0.48).repeatForever(autoreverses: true)) {
                    phaseToggle = true
                }
            }
        }
        .onChange(of: isAnimating) { _, active in
            if active && !reduceMotion {
                withAnimation(.easeInOut(duration: 0.48).repeatForever(autoreverses: true)) {
                    phaseToggle.toggle()
                }
            } else {
                phaseToggle = false
            }
        }
        .accessibilityHidden(true)
    }

    private func bar(height: CGFloat) -> some View {
        Capsule(style: .continuous)
            .fill(accentColor)
            .frame(width: 2, height: height)
    }

    private func barHeight(index: Int) -> CGFloat {
        guard isAnimating else { return 3 }
        if reduceMotion {
            switch index {
            case 0: return 6
            case 1: return 10
            default: return 7
            }
        }
        switch index {
        case 0: return phaseToggle ? 9.5 : 4.0
        case 1: return phaseToggle ? 4.5 : 10.0
        default: return phaseToggle ? 8.0 : 3.5
        }
    }
}

// MARK: - Sidebar Mini Music Player Card

/// Compact frosted music card pinned right above the vertical sidebar footer.
/// Exact parity with `SidebarMiniPlayer` in `src/components/MusicPlayerPopover.tsx` & `ui-dark-vertical-sidebar.png`.
@MainActor
public struct SidebarMiniPlayerView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let controller: MusicController
    public let settings: BrowserSettings
    public let isDark: Bool
    public let onOpenPlayer: () -> Void

    @State private var isCardHovered: Bool = false
    @State private var isPlayButtonHovered: Bool = false

    public init(
        controller: MusicController,
        settings: BrowserSettings,
        isDark: Bool,
        onOpenPlayer: @escaping () -> Void
    ) {
        self.controller = controller
        self.settings = settings
        self.isDark = isDark
        self.onOpenPlayer = onOpenPlayer
    }

    public init(
        music: MusicController,
        settings: BrowserSettings,
        isDark: Bool,
        onOpenPlayer: @escaping () -> Void
    ) {
        self.init(
            controller: music,
            settings: settings,
            isDark: isDark,
            onOpenPlayer: onOpenPlayer
        )
    }

    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var accentColor: Color { palette.accent(isDark: isDark) }

    private var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius.innerCGFloat + 1, style: .continuous)
    }

    private var cardFill: Color {
        if isDark {
            return Color.white.opacity(isCardHovered ? 0.065 : 0.04)
        } else {
            return Color.black.opacity(isCardHovered ? 0.055 : 0.03)
        }
    }

    private var cardBorder: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.07)
    }

    private var playButtonFill: Color {
        if isDark {
            return Color.white.opacity(isPlayButtonHovered ? 0.18 : 0.10)
        } else {
            return Color.black.opacity(isPlayButtonHovered ? 0.12 : 0.06)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onOpenPlayer) {
                    HStack(spacing: 8) {
                        SequoiaMusicArtworkView(
                            controller: controller,
                            size: 28,
                            cornerRadius: max(radius.innerCGFloat - 1, 4),
                            isDark: isDark
                        )

                        VStack(alignment: .leading, spacing: 1) {
                            Text(controller.displayTitle)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Text(controller.displayArtist)
                                .font(.system(size: 10, weight: .regular))
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Music Player — \(controller.displayTitle) by \(controller.displayArtist)")
                .accessibilityIdentifier("sequoia.music.miniPlayer")

                Button {
                    controller.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(playButtonFill)
                            .frame(width: 24, height: 24)

                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .offset(x: controller.isPlaying ? 0 : 0.75)
                    }
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    isPlayButtonHovered = hovering
                }
                .help(controller.isPlaying ? "Pause music" : "Play music")
                .accessibilityLabel(controller.isPlaying ? "Pause music" : "Play music")
                .accessibilityIdentifier("sequoia.music.miniPlayer.playPause")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)

            // Ultra-slim 2pt live progress hairline
            progressHairline
        }
        .background(cardShape.fill(cardFill))
        .clipShape(cardShape)
        .overlay(
            cardShape.strokeBorder(cardBorder, lineWidth: 1)
        )
        .onHover { hovering in
            isCardHovered = hovering
        }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isCardHovered)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isPlayButtonHovered)
    }

    private var progressHairline: some View {
        GeometryReader { proxy in
            let trackColor = isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05)
            let fillFraction: CGFloat = {
                if controller.isIndefiniteStream {
                    return controller.isPlaying ? 1.0 : 0.0
                }
                return CGFloat(controller.activeProgressFraction)
            }()

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(trackColor)

                Rectangle()
                    .fill(accentColor.opacity(controller.isIndefiniteStream ? 0.65 : 1.0))
                    .frame(width: max(0, proxy.size.width * fillFraction))
            }
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}
