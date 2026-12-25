import AppKit
import SwiftUI
import WebKit

// MARK: - Canonical Floating Video Accessibility Identifiers

public enum FloatingVideoAccessibilityID {
    public static let container = "sequoia.floatingVideo.container"
    public static let returnToTab = "sequoia.floatingVideo.returnToTab"
    public static let systemPiP = "sequoia.floatingVideo.systemPiP"
    public static let fullscreen = "sequoia.floatingVideo.fullscreen"
    public static let close = "sequoia.floatingVideo.close"
    public static let seekBack = "sequoia.floatingVideo.seekBack"
    public static let playPause = "sequoia.floatingVideo.playPause"
    public static let seekForward = "sequoia.floatingVideo.seekForward"
    public static let mute = "sequoia.floatingVideo.mute"
    public static let volume = "sequoia.floatingVideo.volume"
    public static let scrubber = "sequoia.floatingVideo.scrubber"
    public static let liveBadge = "sequoia.floatingVideo.liveBadge"
    public static let resizeHandle = "sequoia.floatingVideo.resizeHandle"
}

// MARK: - Pure Testable Floating Video Control Descriptor

public struct FloatingVideoControlDescriptor: Sendable, Equatable {
    public let title: String
    public let isPlaying: Bool
    public let isMuted: Bool
    public let isLive: Bool
    public let canSeek: Bool
    public let showsLiveBadge: Bool
    public let showsScrubber: Bool
    public let elapsedLabel: String
    public let remainingLabel: String
    public let progressFraction: Double
    public let playPauseSymbol: String
    public let muteSymbol: String

    public static func resolve(session: FloatingVideoSession) -> FloatingVideoControlDescriptor {
        let trimmedTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedTitle.isEmpty ? "Playing Video" : trimmedTitle
        let canSeek = session.canSeek
        let duration = session.duration ?? 0
        let fraction: Double
        if canSeek, duration > 0 {
            let clamped = MusicTimeFormatter.clampProgress(session.currentTime, duration: duration)
            fraction = max(0, min(1, clamped / duration))
        } else {
            fraction = 0
        }

        let effectiveMuted = session.isMuted || session.volume <= 0.001

        return FloatingVideoControlDescriptor(
            title: title,
            isPlaying: session.isPlaying,
            isMuted: effectiveMuted,
            isLive: session.isLive,
            canSeek: canSeek,
            showsLiveBadge: session.isLive,
            showsScrubber: canSeek,
            elapsedLabel: MusicTimeFormatter.formatDuration(session.currentTime),
            remainingLabel: MusicTimeFormatter.formatRemaining(
                current: session.currentTime,
                duration: session.duration,
                isLive: session.isLive
            ),
            progressFraction: fraction,
            playPauseSymbol: session.isPlaying ? "pause.fill" : "play.fill",
            muteSymbol: effectiveMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        )
    }
}

// MARK: - Native Sequoia Floating Video Player Overlay

/// Native Arc-inspired floating video player docked inside the active browser content viewport.
/// Preserves the live `WKWebView` with zero focus theft (`preserveFocusOnAttach: false`),
/// supports smooth drag + 4-corner snapping, aspect-preserving corner resizing, and auto-hiding
/// frosted Sequoia controls.
@MainActor
public struct FloatingVideoOverlayView: View {
    public struct FloatingControlClearance: Equatable, Sendable {
        public let topLeading: CGFloat
        public let topTrailing: CGFloat
        public let bottomLeading: CGFloat
        public let bottomTrailing: CGFloat

        public init(
            topLeading: CGFloat,
            topTrailing: CGFloat,
            bottomLeading: CGFloat,
            bottomTrailing: CGFloat
        ) {
            self.topLeading = topLeading
            self.topTrailing = topTrailing
            self.bottomLeading = bottomLeading
            self.bottomTrailing = bottomTrailing
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public let engine: BrowserEngine
    public let session: FloatingVideoSession
    public let webView: WKWebView
    public let isDark: Bool

    @State private var localCorner: FloatingVideoCorner
    @State private var localWidthPt: Double
    @State private var dragStartOrigin: CGPoint?
    @State private var dragTranslation: CGSize = .zero
    @State private var resizeStartWidth: Double?
    @State private var resizePreviewWidth: Double?

    @State private var isHovered = false
    @State private var isInteractingWithControls = false
    @State private var controlsVisible: Bool
    @State private var scrubPreviewFraction: Double?
    @State private var volumeDraft: Double?
    @State private var autoHideTask: Task<Void, Never>?

    @FocusState private var isControlsFocused: Bool

    public init(
        engine: BrowserEngine,
        session: FloatingVideoSession,
        webView: WKWebView,
        isDark: Bool,
        initialControlsVisible: Bool = false
    ) {
        self.engine = engine
        self.session = session
        self.webView = webView
        self.isDark = isDark
        let videoSettings = engine.settings.floatingVideo
        let initialCorner = videoSettings.rememberSizeAndPosition
            ? videoSettings.preferredCorner
            : .bottomRight
        let initialWidth = videoSettings.rememberSizeAndPosition
            ? videoSettings.preferredWidthPt
            : FloatingVideoSettings.defaultWidthPt
        self._localCorner = State(initialValue: initialCorner)
        self._localWidthPt = State(initialValue: initialWidth)
        self._controlsVisible = State(initialValue: initialControlsVisible)
    }

    private var isHighContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var settings: BrowserSettings { engine.settings }
    private var videoSettings: FloatingVideoSettings { settings.floatingVideo }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var accentColor: Color { palette.accent(isDark: isDark) }
    private var descriptor: FloatingVideoControlDescriptor {
        FloatingVideoControlDescriptor.resolve(session: session)
    }

    private var playerCornerRadius: CGFloat {
        max(radius.outerCGFloat + 2, 12)
    }

    private var isDragging: Bool {
        dragStartOrigin != nil
    }

    private var isResizing: Bool {
        resizeStartWidth != nil
    }

    private var shouldShowControls: Bool {
        controlsVisible || isInteractingWithControls || isControlsFocused || isDragging || isResizing
    }

    /// Places the subtle resize grip on the inner corner pointing toward the viewport center.
    public static func resizeHandleAlignment(for corner: FloatingVideoCorner) -> Alignment {
        switch corner {
        case .bottomRight: return .topLeading
        case .bottomLeft: return .topTrailing
        case .topRight: return .bottomLeading
        case .topLeft: return .bottomTrailing
        }
    }

    /// Reserves 26pt of clearance on the exact corner occupied by the inner resize grip so it never
    /// overlaps the title pill, Close button, Seek Back button, or Volume/Mute controls (A91).
    public static func controlBarClearance(for corner: FloatingVideoCorner) -> FloatingControlClearance {
        switch corner {
        case .bottomRight:
            return FloatingControlClearance(topLeading: 26, topTrailing: 0, bottomLeading: 0, bottomTrailing: 0)
        case .bottomLeft:
            return FloatingControlClearance(topLeading: 0, topTrailing: 26, bottomLeading: 0, bottomTrailing: 0)
        case .topRight:
            return FloatingControlClearance(topLeading: 0, topTrailing: 0, bottomLeading: 26, bottomTrailing: 0)
        case .topLeft:
            return FloatingControlClearance(topLeading: 0, topTrailing: 0, bottomLeading: 0, bottomTrailing: 26)
        }
    }

    public var body: some View {
        GeometryReader { proxy in
            let viewportSize = proxy.size
            let effectiveWidth = resizePreviewWidth ?? localWidthPt
            let playerSize = FloatingVideoGeometry.resolvedSize(
                preferredWidth: effectiveWidth,
                aspectRatio: session.aspectRatio,
                viewportSize: viewportSize
            )
            let dockedOrigin = FloatingVideoGeometry.origin(
                for: localCorner,
                playerSize: playerSize,
                viewportSize: viewportSize
            )
            let currentOrigin: CGPoint = {
                if let start = dragStartOrigin {
                    let proposed = CGPoint(
                        x: start.x + dragTranslation.width,
                        y: start.y + dragTranslation.height
                    )
                    return FloatingVideoGeometry.clampedOrigin(
                        proposed,
                        playerSize: playerSize,
                        viewportSize: viewportSize
                    )
                }
                return FloatingVideoGeometry.clampedOrigin(
                    dockedOrigin,
                    playerSize: playerSize,
                    viewportSize: viewportSize
                )
            }()

            ZStack(alignment: .topLeading) {
                Color.clear
                    .allowsHitTesting(false)

                playerContainer(
                    playerSize: playerSize,
                    viewportSize: viewportSize,
                    dockedOrigin: dockedOrigin
                )
                .frame(width: playerSize.width, height: playerSize.height)
                .offset(x: currentOrigin.x, y: currentOrigin.y)
                .animation(
                    (isDragging || isResizing) ? nil : SequoiaMotion.snappy(reduceMotion: reduceMotion),
                    value: localCorner
                )
                .animation(
                    isResizing ? nil : SequoiaMotion.snappy(reduceMotion: reduceMotion),
                    value: playerSize
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onChange(of: videoSettings.preferredCorner) { _, newCorner in
            if localCorner != newCorner {
                localCorner = newCorner
            }
        }
        .onChange(of: videoSettings.preferredWidthPt) { _, newWidth in
            if abs(localWidthPt - newWidth) > 0.5 {
                localWidthPt = newWidth
            }
        }
        .onDisappear {
            autoHideTask?.cancel()
            autoHideTask = nil
        }
    }

    // MARK: - Player Container

    private func playerContainer(
        playerSize: CGSize,
        viewportSize: CGSize,
        dockedOrigin: CGPoint
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: playerCornerRadius, style: .continuous)
        let resizeAlignment = Self.resizeHandleAlignment(for: localCorner)

        return ZStack {
            // Opaque video surface backdrop (zero stacked vibrancy behind live video)
            Color.black

            // Live WebView presented with zero focus theft
            WebViewHostView(webView: webView, preserveFocusOnAttach: false)
                .allowsHitTesting(false)

            // Interactive drag & double-click surface
            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    dragGesture(
                        dockedOrigin: dockedOrigin,
                        playerSize: playerSize,
                        viewportSize: viewportSize
                    )
                )
                .highPriorityGesture(
                    TapGesture(count: 2)
                        .onEnded {
                            engine.returnToFloatingVideoSourceTab()
                        }
                )
                .onTapGesture {
                    revealControlsTemporarily()
                }

            // Frosted hover/focus controls overlay
            controlsOverlay(playerSize: playerSize)
                .opacity(shouldShowControls ? 1 : 0)
                .allowsHitTesting(shouldShowControls)
                .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: shouldShowControls)

            // Subtle aspect-preserving inner-corner resize grip
            resizeGripView(
                corner: localCorner,
                playerSize: playerSize,
                viewportSize: viewportSize
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: resizeAlignment)
            .opacity(shouldShowControls ? 1 : 0)
            .allowsHitTesting(shouldShowControls)
            .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: shouldShowControls)
        }
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                isControlsFocused
                    ? accentColor.opacity(isHighContrast ? 0.95 : 0.78)
                    : (isHighContrast
                        ? (isDark ? Color.white.opacity(0.62) : Color.black.opacity(0.55))
                        : (isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.18))),
                lineWidth: (isHighContrast || isControlsFocused) ? 1.5 : 1
            )
        )
        .shadow(
            color: Color.black.opacity(isDark ? 0.56 : 0.28),
            radius: 22,
            y: 10
        )
        .onHover { hovering in
            isHovered = hovering
            if hovering {
                revealControlsTemporarily()
            } else {
                autoHideTask?.cancel()
                if !isInteractingWithControls && !isDragging && !isResizing && !isControlsFocused {
                    controlsVisible = false
                }
            }
        }
        .focusable()
        .focused($isControlsFocused)
        .onKeyPress(.space) {
            guard isControlsFocused else { return .ignored }
            revealControlsTemporarily()
            engine.toggleFloatingVideoPlayPause()
            return .handled
        }
        .onKeyPress(.escape) {
            guard isControlsFocused else { return .ignored }
            autoHideTask?.cancel()
            isControlsFocused = false
            controlsVisible = false
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Floating Video Player, \(descriptor.title)")
        .accessibilityIdentifier(FloatingVideoAccessibilityID.container)
    }

    // MARK: - Controls Overlay

    private func controlsOverlay(playerSize: CGSize) -> some View {
        let isCompactWidth = playerSize.width < 265
        let clearance = Self.controlBarClearance(for: localCorner)

        return VStack(spacing: 0) {
            // Top bar: optional title pill + Return / PiP / Fullscreen / Close
            HStack(spacing: 4) {
                if !isCompactWidth {
                    Text(descriptor.title)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(isHighContrast ? 1.0 : 0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(controlPillBackground)
                }

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    floatingControlButton(
                        systemName: "arrow.up.left.and.arrow.down.right",
                        size: 26,
                        iconSize: 10.5,
                        helpText: "Return to Tab",
                        accessibilityLabel: "Return to source tab",
                        accessibilityID: FloatingVideoAccessibilityID.returnToTab
                    ) {
                        engine.returnToFloatingVideoSourceTab()
                    }

                    floatingControlButton(
                        systemName: "pip.enter",
                        size: 26,
                        iconSize: 10.5,
                        helpText: "System Picture in Picture",
                        accessibilityLabel: "Enter System Picture in Picture",
                        accessibilityID: FloatingVideoAccessibilityID.systemPiP
                    ) {
                        engine.requestFloatingVideoSystemPiP()
                    }

                    floatingControlButton(
                        systemName: "arrow.down.left.and.arrow.up.right",
                        size: 26,
                        iconSize: 10.5,
                        helpText: "Fullscreen",
                        accessibilityLabel: "Enter Fullscreen",
                        accessibilityID: FloatingVideoAccessibilityID.fullscreen
                    ) {
                        engine.requestFloatingVideoFullscreen()
                    }

                    floatingControlButton(
                        systemName: "xmark",
                        size: 26,
                        iconSize: 10.5,
                        helpText: "Close Floating Video",
                        accessibilityLabel: "Close Floating Video",
                        accessibilityID: FloatingVideoAccessibilityID.close
                    ) {
                        engine.closeFloatingVideoPlayer()
                    }
                }
            }
            .padding(.leading, 8 + clearance.topLeading)
            .padding(.trailing, 8 + clearance.topTrailing)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .background(
                LinearGradient(
                    colors: [
                        Color.black.opacity((reduceTransparency || isHighContrast) ? 0.86 : 0.62),
                        Color.black.opacity(0.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            Spacer(minLength: 0)

            // Bottom bar: Live pill or Scrubber + Transport & Volume
            VStack(spacing: 6) {
                if descriptor.showsLiveBadge {
                    HStack {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(Color(hex: "#EF4444"))
                                .frame(width: 6, height: 6)
                            Text("LIVE")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color.white)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(controlPillBackground)
                        .accessibilityLabel("Live broadcast")
                        .accessibilityIdentifier(FloatingVideoAccessibilityID.liveBadge)

                        Spacer(minLength: 0)
                    }
                } else if descriptor.showsScrubber {
                    VStack(spacing: 3) {
                        scrubberBar

                        HStack {
                            Text(descriptor.elapsedLabel)
                            Spacer(minLength: 0)
                            Text(descriptor.remainingLabel)
                        }
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.82))
                    }
                }

                // Transport + Volume Row
                HStack(spacing: 4) {
                    floatingControlButton(
                        systemName: "gobackward.10",
                        size: 26,
                        iconSize: 11,
                        isDisabled: !descriptor.canSeek,
                        helpText: "Seek Back 10 Seconds",
                        accessibilityLabel: "Seek back 10 seconds",
                        accessibilityID: FloatingVideoAccessibilityID.seekBack
                    ) {
                        engine.seekFloatingVideo(by: -10)
                    }

                    floatingControlButton(
                        systemName: descriptor.playPauseSymbol,
                        size: 28,
                        iconSize: 12,
                        isProminent: true,
                        helpText: descriptor.isPlaying ? "Pause" : "Play",
                        accessibilityLabel: descriptor.isPlaying ? "Pause video" : "Play video",
                        accessibilityID: FloatingVideoAccessibilityID.playPause
                    ) {
                        engine.toggleFloatingVideoPlayPause()
                    }

                    floatingControlButton(
                        systemName: "goforward.10",
                        size: 26,
                        iconSize: 11,
                        isDisabled: !descriptor.canSeek,
                        helpText: "Seek Forward 10 Seconds",
                        accessibilityLabel: "Seek forward 10 seconds",
                        accessibilityID: FloatingVideoAccessibilityID.seekForward
                    ) {
                        engine.seekFloatingVideo(by: 10)
                    }

                    Spacer(minLength: 4)

                    floatingControlButton(
                        systemName: descriptor.muteSymbol,
                        size: 26,
                        iconSize: 11,
                        helpText: descriptor.isMuted ? "Unmute" : "Mute",
                        accessibilityLabel: descriptor.isMuted ? "Unmute video" : "Mute video",
                        accessibilityID: FloatingVideoAccessibilityID.mute
                    ) {
                        engine.toggleFloatingVideoMute()
                    }

                    if !isCompactWidth {
                        compactVolumeSlider
                    }
                }
                .padding(.leading, clearance.bottomLeading)
                .padding(.trailing, clearance.bottomTrailing)
            }
            .padding(.horizontal, 9)
            .padding(.top, 14)
            .padding(.bottom, 8)
            .background(
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.0),
                        Color.black.opacity((reduceTransparency || isHighContrast) ? 0.90 : 0.72),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

    // MARK: - Scrubber & Volume Controls

    private var scrubberBar: some View {
        let fraction = scrubPreviewFraction ?? descriptor.progressFraction

        return GeometryReader { geo in
            let trackWidth = max(1, geo.size.width)
            let filledWidth = trackWidth * max(0, min(1, fraction))

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.26))
                    .frame(height: 3.5)

                Capsule(style: .continuous)
                    .fill(accentColor)
                    .frame(width: filledWidth, height: 3.5)

                Circle()
                    .fill(Color.white)
                    .frame(width: 9, height: 9)
                    .shadow(color: Color.black.opacity(0.45), radius: 2, y: 1)
                    .offset(x: max(0, min(trackWidth - 9, filledWidth - 4.5)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isInteractingWithControls = true
                        revealControlsTemporarily()
                        let nextFraction = max(0, min(1, Double(value.location.x / trackWidth)))
                        scrubPreviewFraction = nextFraction
                    }
                    .onEnded { value in
                        let finalFraction = max(0, min(1, Double(value.location.x / trackWidth)))
                        scrubPreviewFraction = nil
                        isInteractingWithControls = false
                        if let duration = session.duration, duration.isFinite, duration > 0 {
                            engine.seekFloatingVideo(to: duration * finalFraction)
                        }
                        revealControlsTemporarily()
                    }
            )
        }
        .frame(height: 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(descriptor.elapsedLabel) of \(MusicTimeFormatter.formatOptionalDuration(session.duration, isLive: session.isLive))")
        .accessibilityIdentifier(FloatingVideoAccessibilityID.scrubber)
    }

    private var compactVolumeSlider: some View {
        let currentVolume = volumeDraft ?? (descriptor.isMuted ? 0 : session.volume)

        return GeometryReader { geo in
            let trackWidth = max(1, geo.size.width)
            let clamped = max(0, min(1, currentVolume))
            let filledWidth = trackWidth * clamped

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.24))
                    .frame(height: 3)

                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.92))
                    .frame(width: filledWidth, height: 3)

                Circle()
                    .fill(Color.white)
                    .frame(width: 8, height: 8)
                    .offset(x: max(0, min(trackWidth - 8, filledWidth - 4)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isInteractingWithControls = true
                        revealControlsTemporarily()
                        let next = max(0, min(1, Double(value.location.x / trackWidth)))
                        volumeDraft = next
                        engine.setFloatingVideoVolume(next)
                    }
                    .onEnded { value in
                        let next = max(0, min(1, Double(value.location.x / trackWidth)))
                        volumeDraft = nil
                        isInteractingWithControls = false
                        engine.setFloatingVideoVolume(next)
                        revealControlsTemporarily()
                    }
            )
        }
        .frame(width: 54, height: 18)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Video volume")
        .accessibilityValue("\(Int(round(max(0, min(1, currentVolume)) * 100))) percent")
        .accessibilityIdentifier(FloatingVideoAccessibilityID.volume)
    }

    // MARK: - Subtle Aspect-Preserving Resize Handle

    private func resizeGripView(
        corner: FloatingVideoCorner,
        playerSize: CGSize,
        viewportSize: CGSize
    ) -> some View {
        // Horizontal sign: pulling toward viewport center increases width.
        let horizontalSign: Double = (corner == .bottomRight || corner == .topRight) ? -1.0 : 1.0
        let verticalSign: Double = (corner == .bottomRight || corner == .bottomLeft) ? -1.0 : 1.0
        let maxViewportWidth = min(
            FloatingVideoSettings.maxWidthPt,
            max(FloatingVideoSettings.minWidthPt, Double(viewportSize.width) * FloatingVideoSettings.maxViewportWidthFraction)
        )

        return Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 8, weight: .semibold))
            .foregroundStyle(Color.white.opacity(isHighContrast ? 0.98 : 0.8))
            .frame(width: 20, height: 20)
            .background(
                Circle()
                    .fill(Color.black.opacity((reduceTransparency || isHighContrast) ? 0.84 : 0.45))
            )
            .overlay(
                Circle()
                    .strokeBorder(
                        Color.white.opacity(isHighContrast ? 0.55 : 0.14),
                        lineWidth: isHighContrast ? 1.0 : 0.75
                    )
            )
            .padding(4)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if resizeStartWidth == nil {
                            resizeStartWidth = Double(playerSize.width)
                        }
                        revealControlsTemporarily()
                        let startW = resizeStartWidth ?? Double(playerSize.width)
                        let dx = Double(value.translation.width) * horizontalSign
                        let dyProjected = Double(value.translation.height) * verticalSign * session.aspectRatio
                        let delta = abs(dx) >= abs(dyProjected) ? dx : dyProjected
                        let clamped = max(
                            FloatingVideoSettings.minWidthPt,
                            min(maxViewportWidth, startW + delta)
                        )
                        resizePreviewWidth = clamped
                    }
                    .onEnded { _ in
                        let finalWidth = FloatingVideoSettings.clampedPreferredWidth(
                            resizePreviewWidth ?? localWidthPt
                        )
                        localWidthPt = finalWidth
                        resizeStartWidth = nil
                        resizePreviewWidth = nil
                        if videoSettings.rememberSizeAndPosition {
                            engine.updateFloatingVideoSettings { $0.preferredWidthPt = finalWidth }
                        }
                        revealControlsTemporarily()
                    }
            )
            .help("Drag to resize floating video")
            .accessibilityLabel("Resize floating video player")
            .accessibilityIdentifier(FloatingVideoAccessibilityID.resizeHandle)
    }

    // MARK: - Drag & 4-Corner Snap Gesture

    private func dragGesture(
        dockedOrigin: CGPoint,
        playerSize: CGSize,
        viewportSize: CGSize
    ) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                if dragStartOrigin == nil {
                    dragStartOrigin = dockedOrigin
                }
                dragTranslation = value.translation
                revealControlsTemporarily()
            }
            .onEnded { value in
                let start = dragStartOrigin ?? dockedOrigin
                let finalOrigin = FloatingVideoGeometry.clampedOrigin(
                    CGPoint(
                        x: start.x + value.translation.width,
                        y: start.y + value.translation.height
                    ),
                    playerSize: playerSize,
                    viewportSize: viewportSize
                )
                let snappedCorner = FloatingVideoGeometry.nearestCorner(
                    for: finalOrigin,
                    playerSize: playerSize,
                    viewportSize: viewportSize
                )
                dragStartOrigin = nil
                dragTranslation = .zero
                localCorner = snappedCorner
                if videoSettings.rememberSizeAndPosition {
                    engine.updateFloatingVideoSettings { $0.preferredCorner = snappedCorner }
                }
                revealControlsTemporarily()
            }
    }

    // MARK: - Helpers & Button Styling

    private var controlPillBackground: some View {
        Capsule(style: .continuous)
            .fill(
                (reduceTransparency || isHighContrast)
                    ? Color.black.opacity(0.88)
                    : Color.black.opacity(0.46)
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        Color.white.opacity(isHighContrast ? 0.55 : 0.14),
                        lineWidth: isHighContrast ? 1.25 : 0.75
                    )
            )
    }

    private func floatingControlButton(
        systemName: String,
        size: CGFloat,
        iconSize: CGFloat,
        isDisabled: Bool = false,
        isProminent: Bool = false,
        helpText: String,
        accessibilityLabel: String,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            revealControlsTemporarily()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(
                    isProminent
                        ? palette.accentForeground(isDark: isDark)
                        : Color.white.opacity(isDisabled ? 0.35 : (isHighContrast ? 1.0 : 0.94))
                )
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(
                            isProminent
                                ? accentColor
                                : Color.black.opacity((reduceTransparency || isHighContrast) ? 0.86 : 0.44)
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            isProminent
                                ? (isHighContrast ? Color.white.opacity(0.7) : Color.clear)
                                : Color.white.opacity(isHighContrast ? 0.55 : 0.14),
                            lineWidth: isHighContrast ? 1.25 : 0.75
                        )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(accessibilityID)
    }

    private func revealControlsTemporarily() {
        controlsVisible = true
        autoHideTask?.cancel()
        autoHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            if !isInteractingWithControls && !isDragging && !isResizing && !isControlsFocused {
                controlsVisible = false
            }
        }
    }
}
