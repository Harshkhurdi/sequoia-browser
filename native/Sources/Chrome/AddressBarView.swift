import AppKit
import SwiftUI

// MARK: - Selectable AppKit Address TextField (Clean ⌘L Full-URL Selection)

@MainActor
private struct SequoiaAddressTextField: NSViewRepresentable {
    let displayDomain: String
    let fullURLString: String
    let placeholder: String
    let isDark: Bool
    let focusRequestID: UUID
    @Binding var isFocused: Bool
    let onSubmit: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = AddressNSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.font = .systemFont(ofSize: 12, weight: .regular)
        field.setAccessibilityLabel("Address bar")
        field.setAccessibilityIdentifier("sequoia.addressBar.field")
        field.onBecameFirstResponder = { [weak coordinator = context.coordinator] in
            coordinator?.handleFocusGained(field: field)
        }
        applyStyling(to: field)
        context.coordinator.lastIsDark = isDark
        context.coordinator.lastPlaceholder = placeholder
        field.stringValue = displayDomain
        context.coordinator.lastFocusRequestID = focusRequestID
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if isDark != context.coordinator.lastIsDark || placeholder != context.coordinator.lastPlaceholder {
            applyStyling(to: nsView)
            context.coordinator.lastIsDark = isDark
            context.coordinator.lastPlaceholder = placeholder
        }

        if context.coordinator.lastFocusRequestID != focusRequestID {
            context.coordinator.lastFocusRequestID = focusRequestID
            if let window = nsView.window {
                nsView.stringValue = fullURLString
                window.makeFirstResponder(nsView)
                if let editor = nsView.currentEditor() {
                    editor.selectAll(nil)
                }
                if !isFocused {
                    isFocused = true
                }
            }
            return
        }

        if !isFocused && nsView.currentEditor() == nil {
            if nsView.stringValue != displayDomain {
                nsView.stringValue = displayDomain
            }
        }
    }

    private func applyStyling(to field: NSTextField) {
        let theme = SequoiaThemeTokens.tokens(isDark: isDark)
        let textColor = NSColor(hex: theme.textPrimaryHex)
        let placeholderColor = NSColor(hex: theme.textMutedHex)
        field.textColor = textColor
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: placeholderColor,
                .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            ]
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SequoiaAddressTextField
        var lastFocusRequestID: UUID = UUID()
        var lastIsDark: Bool?
        var lastPlaceholder: String?

        init(_ parent: SequoiaAddressTextField) {
            self.parent = parent
        }

        func handleFocusGained(field: NSTextField) {
            let full = parent.fullURLString
            if field.stringValue != full {
                field.stringValue = full
            }
            if !parent.isFocused {
                parent.isFocused = true
            }
            DispatchQueue.main.async {
                field.currentEditor()?.selectAll(nil)
            }
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if !parent.isFocused {
                parent.isFocused = true
            }
            if field.stringValue == parent.displayDomain && parent.displayDomain != parent.fullURLString {
                field.stringValue = parent.fullURLString
                field.currentEditor()?.selectAll(nil)
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.isFocused {
                parent.isFocused = false
            }
            field.stringValue = parent.displayDomain
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let submitted = control.stringValue
                parent.isFocused = false
                control.window?.makeFirstResponder(nil)
                parent.onSubmit(submitted)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.isFocused = false
                if let field = control as? NSTextField {
                    field.stringValue = parent.displayDomain
                }
                control.window?.makeFirstResponder(nil)
                return true
            }
            return false
        }
    }
}

@MainActor
private final class AddressNSTextField: NSTextField {
    var onBecameFirstResponder: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            onBecameFirstResponder?()
        }
        return became
    }
}

// MARK: - InlineAddressBar (Exact Parity with BrowserChrome.tsx)

@MainActor
public struct AddressBarView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let engine: BrowserEngine
    public let isDark: Bool
    public let compact: Bool
    public let focusRequestID: UUID
    public let onOpenCommandBar: () -> Void

    @State private var isFocused = false
    @State private var isHovered = false
    @State private var isCommandHovered = false

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        compact: Bool = false,
        focusRequestID: UUID,
        onOpenCommandBar: @escaping () -> Void
    ) {
        self.engine = engine
        self.isDark = isDark
        self.compact = compact
        self.focusRequestID = focusRequestID
        self.onOpenCommandBar = onOpenCommandBar
    }

    private var activeTab: BrowserTab { engine.activeTab }
    private var radius: CornerRadiusID { engine.settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { engine.settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }

    private var barHeight: CGFloat {
        compact ? 28 : 30
    }

    private var backgroundFill: Color {
        if isFocused {
            return theme.controlFocusedFill.color
        }
        if isHovered {
            return theme.controlHoverFill.color
        }
        return theme.controlFill.color
    }

    private var borderStroke: Color {
        isFocused ? theme.controlFocusedBorder.color : theme.controlBorder.color
    }

    public var body: some View {
        ZStack(alignment: .bottomLeading) {
            HStack(spacing: 6) {
                leadingStatusIcon

                SequoiaAddressTextField(
                    displayDomain: activeTab.url != nil ? engine.activeDisplayDomain : "",
                    fullURLString: activeTab.url?.absoluteString ?? "",
                    placeholder: "Search or enter URL",
                    isDark: isDark,
                    focusRequestID: focusRequestID,
                    isFocused: $isFocused,
                    onSubmit: { submitted in
                        engine.navigate(input: submitted)
                    }
                )
                .frame(maxWidth: .infinity)

                if !activeTab.isStartPage && !activeTab.isPrivate {
                    Button {
                        engine.toggleBookmarkForCurrentTab()
                    } label: {
                        Image(systemName: engine.isCurrentTabBookmarked ? "star.fill" : "star")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(
                                engine.isCurrentTabBookmarked
                                    ? palette.accent(isDark: isDark)
                                    : theme.textMuted
                            )
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help(engine.isCurrentTabBookmarked ? "Remove Bookmark (⌘D)" : "Bookmark Page (⌘D)")
                    .accessibilityLabel(engine.isCurrentTabBookmarked ? "Remove bookmark" : "Bookmark this page")
                    .accessibilityIdentifier("sequoia.addressBar.bookmark")
                }

                Button(action: onOpenCommandBar) {
                    Text("⌘K")
                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                        .foregroundStyle(
                            isCommandHovered
                                ? theme.textPrimary
                                : theme.textMuted
                        )
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(isCommandHovered ? theme.controlHoverFill.color : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .onHover { isCommandHovered = $0 }
                .help("Command Bar (⌘K)")
                .accessibilityLabel("Open Command Bar")
                .accessibilityIdentifier("sequoia.addressBar.commandTrigger")
            }
            .padding(.horizontal, 9)
            .frame(height: barHeight)

            // Subtle loading progress hairline along bottom edge while active tab loads.
            if activeTab.isLoading {
                GeometryReader { proxy in
                    let clamped = min(max(activeTab.estimatedProgress, 0.08), 1.0)
                    Rectangle()
                        .fill(palette.accent(isDark: isDark).opacity(0.85))
                        .frame(width: proxy.size.width * clamped, height: 1.5)
                        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: clamped)
                }
                .frame(height: 1.5)
                .allowsHitTesting(false)
            }
        }
        .background(
            radius.innerShape.fill(backgroundFill)
        )
        .overlay(
            radius.innerShape.strokeBorder(borderStroke, lineWidth: 1)
        )
        .clipShape(radius.innerShape)
        .shadow(
            color: isFocused ? Color.black.opacity(isDark ? 0.22 : 0.06) : Color.clear,
            radius: 2,
            y: 1
        )
        .onHover { isHovered = $0 }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isFocused)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sequoia.addressBar")
    }

    @ViewBuilder
    private var leadingStatusIcon: some View {
        if activeTab.isPrivate {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color(hex: isDark ? "#C084FC" : "#7E22CE"))
                .help("Private Browsing")
                .accessibilityLabel("Private Browsing")
        } else if activeTab.isInsecureHTTP {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color(hex: isDark ? "#FB923C" : "#EA580C"))
                .help("Not Secure (HTTP)")
                .accessibilityLabel("Insecure HTTP connection")
        } else if activeTab.url != nil {
            Image(systemName: "lock.fill")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.textMuted)
                .help("Secure HTTPS connection")
                .accessibilityLabel("Secure HTTPS connection")
        } else {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(theme.textMuted)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Shared Chrome Controls (Icon Button, Tab Glyph, Audio Equalizer, Space Switcher)

@MainActor
public struct ChromeIconButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let systemName: String
    public let size: CGFloat
    public let iconSize: CGFloat
    public let isDark: Bool
    public let isDisabled: Bool
    public let tintOverride: Color?
    public let helpText: String
    public let accessibilityLabelText: String
    public let accessibilityID: String?
    public let action: () -> Void

    @State private var isHovered = false

    public init(
        systemName: String,
        size: CGFloat = 24,
        iconSize: CGFloat = 12.5,
        isDark: Bool,
        isDisabled: Bool = false,
        tintOverride: Color? = nil,
        helpText: String,
        accessibilityLabelText: String,
        accessibilityID: String? = nil,
        action: @escaping () -> Void
    ) {
        self.systemName = systemName
        self.size = size
        self.iconSize = iconSize
        self.isDark = isDark
        self.isDisabled = isDisabled
        self.tintOverride = tintOverride
        self.helpText = helpText
        self.accessibilityLabelText = accessibilityLabelText
        self.accessibilityID = accessibilityID
        self.action = action
    }

    private var theme: SequoiaThemeTokens {
        SequoiaThemeTokens.tokens(isDark: isDark)
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(
                    tintOverride ?? (isHovered && !isDisabled ? theme.textPrimary : theme.textSecondary)
                )
                .frame(width: size, height: size)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isHovered && !isDisabled ? theme.controlHoverFill.color : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.30 : 1.0)
        .onHover { isHovered = $0 }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
        .help(helpText)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityIdentifier(accessibilityID ?? "sequoia.chrome.\(systemName)")
    }
}

@MainActor
public struct TabGlyphView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let tab: BrowserTab
    public let logoID: BrandLogoID
    public let paletteID: PaletteID
    public let isDark: Bool
    public let size: CGFloat

    public init(
        tab: BrowserTab,
        logoID: BrandLogoID,
        paletteID: PaletteID,
        isDark: Bool,
        size: CGFloat = 13.5
    ) {
        self.tab = tab
        self.logoID = logoID
        self.paletteID = paletteID
        self.isDark = isDark
        self.size = size
    }

    private var theme: SequoiaThemeTokens {
        SequoiaThemeTokens.tokens(isDark: isDark)
    }

    public var body: some View {
        Group {
            if tab.isLoading && !reduceMotion {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.65)
            } else if tab.isPrivate && tab.isStartPage {
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: size * 0.85, weight: .medium))
                    .foregroundStyle(Color(hex: isDark ? "#C084FC" : "#7E22CE"))
            } else if tab.isStartPage {
                BrandLogoView(
                    logoID: logoID,
                    paletteID: paletteID,
                    isDark: isDark,
                    variant: .mono,
                    size: size,
                    monoColor: theme.textSecondary
                )
                .opacity(0.85)
            } else if tab.isPrivate {
                Image(systemName: "eye.slash")
                    .font(.system(size: size * 0.85, weight: .medium))
                    .foregroundStyle(Color(hex: isDark ? "#C084FC" : "#7E22CE"))
            } else if tab.isInsecureHTTP {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: size * 0.85, weight: .medium))
                    .foregroundStyle(Color(hex: isDark ? "#FB923C" : "#EA580C"))
            } else {
                Image(systemName: "globe")
                    .font(.system(size: size * 0.85, weight: .medium))
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

@MainActor
public struct TabAudioIndicatorButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let isMuted: Bool
    public let tabTitle: String
    public let accentColor: Color
    public let isDark: Bool
    public let onToggleMute: () -> Void

    @State private var isHovered = false

    public init(
        isMuted: Bool,
        tabTitle: String,
        accentColor: Color,
        isDark: Bool,
        onToggleMute: @escaping () -> Void
    ) {
        self.isMuted = isMuted
        self.tabTitle = tabTitle
        self.accentColor = accentColor
        self.isDark = isDark
        self.onToggleMute = onToggleMute
    }

    public var body: some View {
        Button(action: onToggleMute) {
            Group {
                if isMuted {
                    Image(systemName: "speaker.slash.fill")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(SequoiaThemeTokens.tokens(isDark: isDark).textMuted)
                } else {
                    HStack(alignment: .bottom, spacing: 1.5) {
                        Capsule().fill(accentColor).frame(width: 2, height: 6)
                        Capsule().fill(accentColor).frame(width: 2, height: 10)
                        Capsule().fill(accentColor).frame(width: 2, height: 7.5)
                    }
                    .frame(height: 10, alignment: .bottom)
                }
            }
            .frame(width: 16, height: 16)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isHovered ? SequoiaThemeTokens.tokens(isDark: isDark).controlHoverFill.color : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
        .help(isMuted ? "Unmute tab audio" : "Mute tab audio")
        .accessibilityLabel(isMuted ? "Unmute \(tabTitle)" : "Mute \(tabTitle)")
    }
}

@MainActor
public struct SpaceSwitcherDotsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let spaces: [BrowserSpace]
    public let activeSpaceID: UUID
    public let isDark: Bool
    public let hitTargetSize: CGFloat
    public let spacing: CGFloat
    public let onSelectSpace: (UUID) -> Void

    @State private var hoveredSpaceID: UUID?

    public init(
        spaces: [BrowserSpace],
        activeSpaceID: UUID,
        isDark: Bool,
        hitTargetSize: CGFloat = 20,
        spacing: CGFloat = 4,
        onSelectSpace: @escaping (UUID) -> Void
    ) {
        self.spaces = spaces
        self.activeSpaceID = activeSpaceID
        self.isDark = isDark
        self.hitTargetSize = hitTargetSize
        self.spacing = spacing
        self.onSelectSpace = onSelectSpace
    }

    public var body: some View {
        HStack(spacing: spacing) {
            ForEach(spaces) { space in
                let isSelected = space.id == activeSpaceID
                let isHovered = hoveredSpaceID == space.id
                Button {
                    onSelectSpace(space.id)
                } label: {
                    ZStack {
                        Circle()
                            .fill(
                                isSelected
                                    ? (isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                                    : (isHovered
                                        ? (isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                                        : Color.clear)
                            )
                            .frame(width: hitTargetSize, height: hitTargetSize)

                        Circle()
                            .fill(space.dotColor(isDark: isDark))
                            .opacity(isSelected ? 1.0 : 0.45)
                            .frame(width: 8, height: 8)
                    }
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredSpaceID = hovering ? space.id : nil
                }
                .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isSelected)
                .help("\(space.name) Space")
                .accessibilityLabel("Switch to \(space.name) space")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("sequoia.space.\(space.name.lowercased())")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Browser Spaces")
    }
}

@MainActor
public struct PrivateModePillView: View {
    public let isDark: Bool

    public init(isDark: Bool) {
        self.isDark = isDark
    }

    public var body: some View {
        let purple = Color(hex: isDark ? "#C084FC" : "#7E22CE")
        HStack(spacing: 4) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 9, weight: .semibold))
            Text("Private")
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(purple)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule(style: .continuous).fill(purple.opacity(isDark ? 0.16 : 0.12)))
        .accessibilityLabel("Private Browsing active")
        .accessibilityIdentifier("sequoia.chrome.privatePill")
    }
}

@MainActor
public struct DownloadsTriggerButton: View {
    public let engine: BrowserEngine
    public let isDark: Bool
    public let size: CGFloat
    public let action: () -> Void

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        size: CGFloat = 24,
        action: @escaping () -> Void
    ) {
        self.engine = engine
        self.isDark = isDark
        self.size = size
        self.action = action
    }

    public var body: some View {
        if engine.hasActiveDownloads || !engine.downloads.isEmpty {
            let accent = engine.settings.paletteID.tokens.accent(isDark: isDark)
            ChromeIconButton(
                systemName: engine.hasActiveDownloads ? "arrow.down.circle.fill" : "arrow.down.circle",
                size: size,
                iconSize: 12.5,
                isDark: isDark,
                tintOverride: engine.hasActiveDownloads ? accent : nil,
                helpText: engine.hasActiveDownloads ? "Downloads (In Progress)" : "Downloads",
                accessibilityLabelText: engine.hasActiveDownloads ? "Downloads in progress" : "Open Downloads",
                accessibilityID: "sequoia.chrome.downloads",
                action: action
            )
        }
    }
}
