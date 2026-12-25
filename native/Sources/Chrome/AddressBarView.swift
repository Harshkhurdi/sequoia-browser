import AppKit
import SwiftUI

// MARK: - Transport Security Classification (A22 — Decoupled from Private Browsing)

public enum AddressBarTransportStatus: Sendable, Equatable {
    case startPage
    case failedHTTPSOrCertificateError
    case insecureHTTP
    case verifiedHTTPS
    case neutral

    public static func resolve(for tab: BrowserTab) -> AddressBarTransportStatus {
        if tab.isStartPage {
            return .startPage
        }
        if tab.hasFailedHTTPSOrCertificateError {
            return .failedHTTPSOrCertificateError
        }
        if tab.isInsecureHTTP {
            return .insecureHTTP
        }
        if tab.isVerifiedHTTPS {
            return .verifiedHTTPS
        }
        return .neutral
    }

    public var systemImageName: String {
        switch self {
        case .startPage:
            return "magnifyingglass"
        case .failedHTTPSOrCertificateError:
            return "lock.slash.fill"
        case .insecureHTTP:
            return "exclamationmark.triangle.fill"
        case .verifiedHTTPS:
            return "lock.fill"
        case .neutral:
            return "globe"
        }
    }

    public var helpText: String {
        switch self {
        case .startPage:
            return "Search or enter URL"
        case .failedHTTPSOrCertificateError:
            return "HTTPS or Certificate Error"
        case .insecureHTTP:
            return "Not Secure (HTTP)"
        case .verifiedHTTPS:
            return "Secure HTTPS connection"
        case .neutral:
            return "Web page"
        }
    }

    public var statusAccessibilityPhrase: String {
        switch self {
        case .startPage:
            return "Start Page"
        case .failedHTTPSOrCertificateError:
            return "HTTPS or certificate error"
        case .insecureHTTP:
            return "insecure HTTP connection"
        case .verifiedHTTPS:
            return "secure HTTPS connection"
        case .neutral:
            return "web page"
        }
    }

    public static func accessibilityDescription(for tab: BrowserTab) -> String {
        let status = resolve(for: tab)
        if tab.isPrivate {
            return "Private session, \(status.statusAccessibilityPhrase)"
        }
        let phrase = status.statusAccessibilityPhrase
        return phrase.prefix(1).uppercased() + phrase.dropFirst()
    }
}

// MARK: - Selectable AppKit Address TextField (Clean ⌘L Full-URL Selection, A16/A29/A64)

@MainActor
internal struct SequoiaAddressTextField: NSViewRepresentable {
    let activeTabID: UUID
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

    func makeNSView(context: Context) -> AddressNSTextField {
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
        // A29: Weakly capture both coordinator AND field so AddressNSTextField never retains itself.
        field.onBecameFirstResponder = { [weak coordinator = context.coordinator, weak field] in
            guard let field else { return }
            coordinator?.handleFocusGained(field: field)
        }
        applyStyling(to: field)
        context.coordinator.lastIsDark = isDark
        context.coordinator.lastPlaceholder = placeholder
        context.coordinator.lastActiveTabID = activeTabID
        field.stringValue = displayDomain
        context.coordinator.lastFocusRequestID = focusRequestID
        return field
    }

    func updateNSView(_ nsView: AddressNSTextField, context: Context) {
        context.coordinator.parent = self
        if isDark != context.coordinator.lastIsDark || placeholder != context.coordinator.lastPlaceholder {
            applyStyling(to: nsView)
            context.coordinator.lastIsDark = isDark
            context.coordinator.lastPlaceholder = placeholder
        }

        // A16 & A64: Reset editing draft and resign first responder cleanly on tab switch
        // so previous tab text can never bleed across tabs or browsing identities.
        if context.coordinator.lastActiveTabID != activeTabID {
            context.coordinator.lastActiveTabID = activeTabID
            context.coordinator.isEditing = false
            let expectedDomain = displayDomain
            if nsView.currentEditor() != nil {
                DispatchQueue.main.async { [weak nsView, weak coordinator = context.coordinator] in
                    guard let nsView else { return }
                    if nsView.currentEditor() != nil {
                        nsView.window?.makeFirstResponder(nil)
                    }
                    if nsView.stringValue != expectedDomain {
                        nsView.stringValue = expectedDomain
                    }
                    coordinator?.setFocusedDeferred(false)
                }
            } else {
                if nsView.stringValue != expectedDomain {
                    nsView.stringValue = expectedDomain
                }
                context.coordinator.setFocusedDeferred(false)
            }
        }

        if context.coordinator.lastFocusRequestID != focusRequestID {
            context.coordinator.lastFocusRequestID = focusRequestID
            let targetFullURL = fullURLString
            DispatchQueue.main.async { [weak nsView, weak coordinator = context.coordinator] in
                guard let nsView, let window = nsView.window else { return }
                nsView.stringValue = targetFullURL
                window.makeFirstResponder(nsView)
                nsView.currentEditor()?.selectAll(nil)
                coordinator?.isEditing = true
                coordinator?.setFocusedDeferred(true)
            }
            return
        }

        if !isFocused && !context.coordinator.isEditing && nsView.currentEditor() == nil {
            if nsView.stringValue != displayDomain {
                nsView.stringValue = displayDomain
            }
        }
    }

    static func dismantleNSView(_ nsView: AddressNSTextField, coordinator: Coordinator) {
        nsView.onBecameFirstResponder = nil
        nsView.delegate = nil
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
        var lastActiveTabID: UUID?
        var lastIsDark: Bool?
        var lastPlaceholder: String?
        var isEditing: Bool = false

        init(_ parent: SequoiaAddressTextField) {
            self.parent = parent
        }

        func setFocusedDeferred(_ focused: Bool) {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if self.parent.isFocused != focused {
                    self.parent.isFocused = focused
                }
            }
        }

        func handleFocusGained(field: NSTextField) {
            isEditing = true
            let full = parent.fullURLString
            if field.stringValue != full {
                field.stringValue = full
            }
            setFocusedDeferred(true)
            DispatchQueue.main.async { [weak field] in
                field?.currentEditor()?.selectAll(nil)
            }
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            isEditing = true
            setFocusedDeferred(true)
            if field.stringValue == parent.displayDomain && parent.displayDomain != parent.fullURLString {
                field.stringValue = parent.fullURLString
                field.currentEditor()?.selectAll(nil)
            }
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            isEditing = false
            setFocusedDeferred(false)
            field.stringValue = parent.displayDomain
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let submitted = control.stringValue
                isEditing = false
                setFocusedDeferred(false)
                control.window?.makeFirstResponder(nil)
                parent.onSubmit(submitted)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                isEditing = false
                setFocusedDeferred(false)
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
internal final class AddressNSTextField: NSTextField {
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
            HStack(spacing: compact ? 5 : 6) {
                leadingStatusIcon

                ShieldIndicatorButton(
                    engine: engine,
                    isDark: isDark,
                    compact: compact
                )

                SequoiaAddressTextField(
                    activeTabID: activeTab.id,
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
        .onChange(of: activeTab.id) { _, _ in
            if isFocused {
                isFocused = false
            }
        }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isFocused)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sequoia.addressBar")
    }

    @ViewBuilder
    private var leadingStatusIcon: some View {
        let status = AddressBarTransportStatus.resolve(for: activeTab)
        let accessibilitySummary = AddressBarTransportStatus.accessibilityDescription(for: activeTab)

        HStack(spacing: 4) {
            if activeTab.isPrivate {
                Image(systemName: "eye.slash.fill")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(hex: isDark ? "#C084FC" : "#7E22CE"))
                    .accessibilityHidden(true)
            }

            Image(systemName: status.systemImageName)
                .font(.system(size: status == .verifiedHTTPS ? 10 : 10.5, weight: .medium))
                .foregroundStyle(transportStatusColor(for: status))
                .accessibilityHidden(true)
        }
        .help(activeTab.isPrivate ? "Private Browsing — \(status.helpText)" : status.helpText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
        .accessibilityIdentifier("sequoia.addressBar.trustStatus")
    }

    private func transportStatusColor(for status: AddressBarTransportStatus) -> Color {
        switch status {
        case .failedHTTPSOrCertificateError:
            return Color(hex: isDark ? "#F87171" : "#DC2626")
        case .insecureHTTP:
            return Color(hex: isDark ? "#FB923C" : "#EA580C")
        case .startPage, .verifiedHTTPS, .neutral:
            return theme.textMuted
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
    public let isControlAvailable: Bool
    public let onToggleMute: () -> Void

    @State private var isHovered = false

    public init(
        isMuted: Bool,
        tabTitle: String,
        accentColor: Color,
        isDark: Bool,
        isControlAvailable: Bool = false,
        onToggleMute: @escaping () -> Void
    ) {
        self.isMuted = isMuted
        self.tabTitle = tabTitle
        self.accentColor = accentColor
        self.isDark = isDark
        self.isControlAvailable = isControlAvailable
        self.onToggleMute = onToggleMute
    }

    public var body: some View {
        if isControlAvailable {
            Button(action: onToggleMute) {
                indicatorGlyph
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
        } else {
            // A28: Do not present a fake clickable mute control before Phase 5 audio controls land.
            indicatorGlyph
                .frame(width: 16, height: 16)
                .opacity(0.75)
                .help("Audio controls arrive in Phase 5")
                .accessibilityLabel("\(tabTitle) audio indicator (controls available in Phase 5)")
        }
    }

    @ViewBuilder
    private var indicatorGlyph: some View {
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
}

@MainActor
public struct SpaceSwitcherDotsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let spaces: [BrowserSpace]
    public let activeSpaceID: UUID
    public let isDark: Bool
    public let hitTargetSize: CGFloat
    public let spacing: CGFloat
    public let canDeleteSpace: Bool
    public let onSelectSpace: (UUID) -> Void
    public let onManageSpaces: (() -> Void)?
    public let onRequestDeleteSpace: ((BrowserSpace) -> Void)?

    @State private var hoveredSpaceID: UUID?

    public init(
        spaces: [BrowserSpace],
        activeSpaceID: UUID,
        isDark: Bool,
        hitTargetSize: CGFloat = 20,
        spacing: CGFloat = 4,
        canDeleteSpace: Bool = false,
        onSelectSpace: @escaping (UUID) -> Void,
        onManageSpaces: (() -> Void)? = nil,
        onRequestDeleteSpace: ((BrowserSpace) -> Void)? = nil
    ) {
        self.spaces = spaces
        self.activeSpaceID = activeSpaceID
        self.isDark = isDark
        self.hitTargetSize = hitTargetSize
        self.spacing = spacing
        self.canDeleteSpace = canDeleteSpace
        self.onSelectSpace = onSelectSpace
        self.onManageSpaces = onManageSpaces
        self.onRequestDeleteSpace = onRequestDeleteSpace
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
                .contextMenu {
                    Button("Switch to \(space.name)") {
                        onSelectSpace(space.id)
                    }
                    if let onManageSpaces {
                        Button("Manage Spaces…") {
                            onManageSpaces()
                        }
                    }
                    if canDeleteSpace, let onRequestDeleteSpace {
                        Divider()
                        Button("Delete \"\(space.name)\"…", role: .destructive) {
                            onRequestDeleteSpace(space)
                        }
                    }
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
    public let onClosePrivateSession: (() -> Void)?

    public init(isDark: Bool, onClosePrivateSession: (() -> Void)? = nil) {
        self.isDark = isDark
        self.onClosePrivateSession = onClosePrivateSession
    }

    public var body: some View {
        let purple = Color(hex: isDark ? "#C084FC" : "#7E22CE")
        HStack(spacing: 4) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 9, weight: .semibold))
            Text("Private")
                .font(.system(size: 10, weight: .semibold))
            if let onClosePrivateSession {
                Button(action: onClosePrivateSession) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .padding(2)
                }
                .buttonStyle(.plain)
                .help("Close Private Session")
                .accessibilityLabel("Close Private Session")
                .accessibilityIdentifier("sequoia.chrome.closePrivateSession")
            }
        }
        .foregroundStyle(purple)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule(style: .continuous).fill(purple.opacity(isDark ? 0.16 : 0.12)))
        .contextMenu {
            if let onClosePrivateSession {
                Button("Close Private Session", role: .destructive) {
                    onClosePrivateSession()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Private Browsing active")
        .accessibilityIdentifier("sequoia.chrome.privatePill")
    }
}

/// Compact pill allowing one-click return to an open Private session when viewing a normal Space (A09).
@MainActor
public struct PrivateSessionReturnButton: View {
    public let engine: BrowserEngine
    public let isDark: Bool

    public init(engine: BrowserEngine, isDark: Bool) {
        self.engine = engine
        self.isDark = isDark
    }

    public var body: some View {
        if engine.hasActivePrivateSession && !engine.activeTab.isPrivate {
            let purple = Color(hex: isDark ? "#C084FC" : "#7E22CE")
            Button {
                engine.switchToActivePrivateSession()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text("\(engine.privateTabCount)")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                }
                .foregroundStyle(purple)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2.5)
                .background(Capsule(style: .continuous).fill(purple.opacity(isDark ? 0.16 : 0.12)))
                .overlay(Capsule(style: .continuous).strokeBorder(purple.opacity(0.28), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Switch to Private Session") {
                    engine.switchToActivePrivateSession()
                }
                Divider()
                Button("Close Private Session", role: .destructive) {
                    engine.closeActivePrivateSession()
                }
            }
            .help("Return to active Private Session (\(engine.privateTabCount) \(engine.privateTabCount == 1 ? "tab" : "tabs"))")
            .accessibilityLabel("Switch to active Private Session, \(engine.privateTabCount) tabs")
            .accessibilityIdentifier("sequoia.chrome.returnPrivateSession")
        }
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
            let isPrivate = engine.activeTab.isPrivate
            let helpLabel = engine.hasActiveDownloads
                ? (isPrivate ? "Private Downloads (In Progress)" : "Downloads (In Progress)")
                : (isPrivate ? "Private Downloads" : "Downloads")
            let a11yLabel = engine.hasActiveDownloads
                ? (isPrivate ? "Private downloads in progress" : "Downloads in progress")
                : (isPrivate ? "Open Private Downloads" : "Open Downloads")

            ChromeIconButton(
                systemName: engine.hasActiveDownloads ? "arrow.down.circle.fill" : "arrow.down.circle",
                size: size,
                iconSize: 12.5,
                isDark: isDark,
                tintOverride: engine.hasActiveDownloads ? accent : nil,
                helpText: helpLabel,
                accessibilityLabelText: a11yLabel,
                accessibilityID: "sequoia.chrome.downloads",
                action: action
            )
        }
    }
}
