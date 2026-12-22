import AppKit
import SwiftUI

public enum VibrancySurfaceRole: Sendable, Equatable {
    /// Sidebar, compact top bar, classic top bar, and collapsed top bar.
    case chrome
    /// Native Start Page viewport backdrop. Never applied over live opaque `WKWebView` pages.
    case startPage
}

/// Native AppKit `NSVisualEffectView` wrapper mapping Sequoia's 3 vibrancy presets
/// (`ultra-thin` -> `.hudWindow`, `thin` -> `.sidebar`, `solid-minimal` -> `.windowBackground`).
@MainActor
private struct VisualEffectMaterialRepresentable: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    let state: NSVisualEffectView.State
    let isDark: Bool

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        if nsView.material != material {
            nsView.material = material
        }
        if nsView.blendingMode != blendingMode {
            nsView.blendingMode = blendingMode
        }
        if nsView.state != state {
            nsView.state = state
        }
        let targetAppearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        if nsView.appearance?.name != targetAppearance?.name {
            nsView.appearance = targetAppearance
        }
    }
}

/// Vibrancy backdrop honoring `VibrancyID`, Light/Dark theme tint, and macOS Reduce Transparency.
///
/// Compositing rule: apply ONLY to browser chrome and Start Page — never stack over live `WKWebView`.
@MainActor
public struct VibrancyBackdropView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let vibrancyID: VibrancyID
    public let role: VibrancySurfaceRole
    public let isDark: Bool

    public init(vibrancyID: VibrancyID, role: VibrancySurfaceRole, isDark: Bool) {
        self.vibrancyID = vibrancyID
        self.role = role
        self.isDark = isDark
    }

    private var vibrancy: SequoiaVibrancyTokens {
        vibrancyID.tokens
    }

    private var theme: SequoiaThemeTokens {
        SequoiaThemeTokens.tokens(isDark: isDark)
    }

    private var tintColor: Color {
        switch role {
        case .chrome:
            return vibrancy.chromeTint(isDark: isDark)
        case .startPage:
            return vibrancy.surfaceTint(isDark: isDark)
        }
    }

    private var opaqueFallbackColor: Color {
        switch role {
        case .chrome:
            return theme.windowBackground
        case .startPage:
            return theme.viewportSurface
        }
    }

    public var body: some View {
        ZStack {
            if reduceTransparency {
                opaqueFallbackColor
            } else {
                VisualEffectMaterialRepresentable(
                    material: vibrancy.nsVisualEffectMaterial,
                    blendingMode: .behindWindow,
                    state: .active,
                    isDark: isDark
                )
                tintColor
            }
        }
        .ignoresSafeArea()
    }
}

/// Configures the hosting `NSWindow` with public AppKit APIs for full-size transparent titlebar chrome
/// while keeping native macOS outer corners and real traffic light buttons intact.
@MainActor
public struct WindowChromeConfigurator: NSViewRepresentable {
    public let themePreference: ThemePreference

    public init(themePreference: ThemePreference) {
        self.themePreference = themePreference
    }

    public func makeNSView(context: Context) -> WindowConfiguratorAnchorView {
        let view = WindowConfiguratorAnchorView()
        view.themePreference = themePreference
        return view
    }

    public func updateNSView(_ nsView: WindowConfiguratorAnchorView, context: Context) {
        nsView.themePreference = themePreference
        nsView.applyWindowConfiguration()
    }
}

@MainActor
public final class WindowConfiguratorAnchorView: NSView {
    public var themePreference: ThemePreference = .dark

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyWindowConfiguration()
    }

    public func applyWindowConfiguration() {
        guard let window else { return }

        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        if !window.titlebarAppearsTransparent {
            window.titlebarAppearsTransparent = true
        }
        if window.titleVisibility != .hidden {
            window.titleVisibility = .hidden
        }
        if window.isMovableByWindowBackground {
            window.isMovableByWindowBackground = false
        }
        if window.isOpaque {
            window.isOpaque = false
        }
        if window.backgroundColor != .clear {
            window.backgroundColor = .clear
        }

        let targetAppearanceName: NSAppearance.Name?
        switch themePreference {
        case .dark:
            targetAppearanceName = .darkAqua
        case .light:
            targetAppearanceName = .aqua
        case .system:
            targetAppearanceName = nil
        }

        if window.appearance?.name != targetAppearanceName {
            window.appearance = targetAppearanceName.flatMap(NSAppearance.init(named:))
        }
    }
}

/// Interactive window drag region for empty chrome titlebar/sidebar header space.
@MainActor
public struct WindowDragAreaView: NSViewRepresentable {
    public init() {}

    public func makeNSView(context: Context) -> WindowDragNSView {
        WindowDragNSView()
    }

    public func updateNSView(_ nsView: WindowDragNSView, context: Context) {}
}

@MainActor
public final class WindowDragNSView: NSView {
    public override var mouseDownCanMoveWindow: Bool { true }

    public override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}
