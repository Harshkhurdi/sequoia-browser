import SwiftUI

/// Unified Compact Top Bar (`42pt` single row).
/// Faithful native parity with `CompactTopChrome` in `BrowserChrome.tsx`, `ui-dark-compact-top-bar.png`, and `ui-light-mode.png`.
@MainActor
public struct CompactTopChromeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let engine: BrowserEngine
    public let isDark: Bool
    public let focusRequestID: UUID
    public let availableWidth: CGFloat
    public let onNewTab: () -> Void
    public let onOpenCommandBar: () -> Void
    public let onOpenSettings: () -> Void
    public let onOpenDownloads: (() -> Void)?

    @State private var hoveredTabID: UUID?

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        focusRequestID: UUID,
        availableWidth: CGFloat = 1180,
        onNewTab: @escaping () -> Void,
        onOpenCommandBar: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenDownloads: (() -> Void)? = nil
    ) {
        self.engine = engine
        self.isDark = isDark
        self.focusRequestID = focusRequestID
        self.availableWidth = availableWidth
        self.onNewTab = onNewTab
        self.onOpenCommandBar = onOpenCommandBar
        self.onOpenSettings = onOpenSettings
        self.onOpenDownloads = onOpenDownloads
    }

    private var settings: BrowserSettings { engine.settings }
    private var activeTab: BrowserTab { engine.activeTab }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var accentColor: Color { palette.accent(isDark: isDark) }
    private var accentSoft: Color { palette.accentSoft(isDark: isDark) }

    /// Mirrors prototype `w-[220px] lg:w-[270px]` while adapting gracefully on narrow windows (`680pt`).
    private var addressBarWidth: CGFloat {
        if availableWidth < 760 {
            return 165
        } else if availableWidth >= 1024 {
            return 270
        }
        return 220
    }

    public var body: some View {
        HStack(spacing: 8) {
            // Native traffic lights clearance + drag handle
            WindowDragAreaView()
                .frame(width: SequoiaLayoutMetrics.trafficLightsTopBarLeadingInset, height: 28)

            BrandLogoView(
                logoID: settings.logoID,
                paletteID: settings.paletteID,
                isDark: isDark,
                variant: .mono,
                size: 15,
                monoColor: theme.textSecondary
            )

            HStack(spacing: 2) {
                ChromeIconButton(
                    systemName: "chevron.left",
                    size: 24,
                    iconSize: 12,
                    isDark: isDark,
                    isDisabled: !activeTab.effectiveCanGoBack,
                    helpText: "Back (⌘[)",
                    accessibilityLabelText: "Go back",
                    accessibilityID: "sequoia.compact.back"
                ) {
                    engine.goBack()
                }

                ChromeIconButton(
                    systemName: "chevron.right",
                    size: 24,
                    iconSize: 12,
                    isDark: isDark,
                    isDisabled: !activeTab.effectiveCanGoForward,
                    helpText: "Forward (⌘])",
                    accessibilityLabelText: "Go forward",
                    accessibilityID: "sequoia.compact.forward"
                ) {
                    engine.goForward()
                }
            }

            // Compact inline URL bar
            AddressBarView(
                engine: engine,
                isDark: isDark,
                compact: true,
                focusRequestID: focusRequestID,
                onOpenCommandBar: onOpenCommandBar
            )
            .frame(width: addressBarWidth)

            // Unified Horizontal Tabs Strip with clean trailing fade mask (A35)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(engine.activeVisibleTabs) { tab in
                        compactTabItem(tab)
                    }
                }
                .padding(.vertical, 2)
                .padding(.trailing, 10)
            }
            .mask(
                HStack(spacing: 0) {
                    Rectangle().fill(Color.black)
                    LinearGradient(
                        colors: [Color.black, Color.black.opacity(0.0)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 14)
                }
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right utility actions: Private indicator + Downloads (if any) + Space dots + New Tab + Private + Settings
            HStack(spacing: 4) {
                if activeTab.isPrivate {
                    PrivateModePillView(
                        isDark: isDark,
                        onClosePrivateSession: { engine.closeActivePrivateSession() }
                    )
                } else {
                    PrivateSessionReturnButton(engine: engine, isDark: isDark)
                }

                if let onOpenDownloads {
                    DownloadsTriggerButton(
                        engine: engine,
                        isDark: isDark,
                        size: 26,
                        action: onOpenDownloads
                    )
                }

                if availableWidth >= 780 {
                    SpaceSwitcherDotsView(
                        spaces: engine.spaces,
                        activeSpaceID: engine.activeSpaceID,
                        isDark: isDark,
                        onSelectSpace: { engine.selectSpace(id: $0) }
                    )
                    .padding(.trailing, 2)
                }

                ChromeIconButton(
                    systemName: "plus",
                    size: 26,
                    iconSize: 13.5,
                    isDark: isDark,
                    helpText: "New Tab (⌘T)",
                    accessibilityLabelText: "New Tab",
                    accessibilityID: "sequoia.compact.newTab",
                    action: onNewTab
                )

                ChromeIconButton(
                    systemName: "eye.slash",
                    size: 26,
                    iconSize: 12,
                    isDark: isDark,
                    tintOverride: activeTab.isPrivate ? Color(hex: isDark ? "#C084FC" : "#7E22CE") : nil,
                    helpText: "New Private Tab (⇧⌘N)",
                    accessibilityLabelText: "New Private Tab",
                    accessibilityID: "sequoia.compact.newPrivateTab"
                ) {
                    engine.openNewPrivateTab()
                }

                ChromeIconButton(
                    systemName: "gearshape",
                    size: 26,
                    iconSize: 12.5,
                    isDark: isDark,
                    helpText: "Settings (⌘,)",
                    accessibilityLabelText: "Open Settings",
                    accessibilityID: "sequoia.compact.settings",
                    action: onOpenSettings
                )
            }
        }
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity)
        .frame(height: SequoiaLayoutMetrics.compactTopBarHeight)
        .background(
            VibrancyBackdropView(
                vibrancyID: settings.vibrancyID,
                role: .chrome,
                isDark: isDark
            )
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(theme.hairlineBorder.color)
                .frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Compact top browser bar")
        .accessibilityIdentifier("sequoia.chrome.compactTop")
    }

    private func compactTabItem(_ tab: BrowserTab) -> some View {
        let isActive = tab.id == engine.activeTabID
        let isHovered = hoveredTabID == tab.id

        return HStack(spacing: 6) {
            Button {
                engine.selectTab(id: tab.id)
            } label: {
                HStack(spacing: 6) {
                    TabGlyphView(
                        tab: tab,
                        logoID: settings.logoID,
                        paletteID: settings.paletteID,
                        isDark: isDark,
                        size: 13
                    )

                    if !tab.isPinned {
                        Text(tab.title)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(isActive || isHovered ? theme.textPrimary : theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: tab.isPinned ? .center : .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(
                tab.isSharedPin
                    ? "\(tab.title) (Shared Pin across Spaces)"
                    : (tab.isPinned ? "\(tab.title) (Pinned in \(engine.activeSpace.name))" : tab.title)
            )
            .accessibilityLabel(
                tab.isSharedPin
                    ? "Shared pinned tab: \(tab.title)"
                    : (tab.isPinned ? "Pinned tab: \(tab.title)" : tab.title)
            )
            .accessibilityAddTraits(isActive ? [.isSelected] : [])

            if !tab.isPinned && tab.isPlayingAudio {
                TabAudioIndicatorButton(
                    isMuted: tab.isMuted,
                    tabTitle: tab.title,
                    accentColor: accentColor,
                    isDark: isDark,
                    isControlAvailable: engine.isTabAudioControlAvailable
                ) {
                    engine.toggleMute(tabID: tab.id)
                }
            }

            if !tab.isPinned && (isHovered || isActive) {
                Button {
                    engine.closeTab(id: tab.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(theme.textMuted)
                        .frame(width: 15, height: 15)
                }
                .buttonStyle(.plain)
                .opacity(isHovered ? 1.0 : 0.0)
                .help("Close tab")
                .accessibilityLabel("Close \(tab.title)")
            }
        }
        .padding(.horizontal, tab.isPinned ? 0 : 8)
        .frame(width: tab.isPinned ? 34 : nil, height: 28)
        .frame(maxWidth: tab.isPinned ? 34 : 156)
        .background(
            radius.innerShape.fill(
                isActive
                    ? accentSoft
                    : (isHovered ? theme.controlFill.color : Color.clear)
            )
        )
        .overlay(
            radius.innerShape.strokeBorder(
                isActive ? theme.controlActiveBorder.color : Color.clear,
                lineWidth: 1
            )
        )
        .overlay(alignment: .topTrailing) {
            if tab.isSharedPin {
                Circle()
                    .fill(accentColor.opacity(0.75))
                    .frame(width: 4, height: 4)
                    .padding(3)
                    .allowsHitTesting(false)
            }
        }
        .onHover { hovering in
            hoveredTabID = hovering ? tab.id : nil
        }
        .draggable(tab.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let sourceString = items.first, let sourceID = UUID(uuidString: sourceString) else {
                return false
            }
            engine.reorderTabs(sourceID: sourceID, targetID: tab.id)
            return true
        }
        .contextMenu {
            if !tab.isPrivate {
                Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") {
                    engine.togglePin(tabID: tab.id)
                }
                if tab.isSharedPin, let pinID = tab.pinID {
                    Button("Unshare Pin Across Spaces") {
                        engine.unshareGlobalPin(pinID: pinID)
                    }
                } else if engine.canSharePinAcrossSpaces(tabID: tab.id) {
                    Button("Share Pin Across Spaces…") {
                        engine.requestSharePinAcrossSpaces(tabID: tab.id)
                    }
                }
            }
            Button("Duplicate Tab") {
                engine.duplicateTab(id: tab.id)
            }
            if tab.isPlayingAudio && engine.isTabAudioControlAvailable {
                Button(tab.isMuted ? "Unmute Tab" : "Mute Tab") {
                    engine.toggleMute(tabID: tab.id)
                }
            }
            Button("Open in Safari") {
                if engine.activeTabID != tab.id {
                    engine.selectTab(id: tab.id)
                }
                _ = engine.openActivePageInExternalBrowser(preferSafari: true)
            }
            .disabled(!PrivacyBoundary.isSafeForExternalBrowserHandoff(url: tab.url))
            Divider()
            Button("Close Tab") {
                engine.closeTab(id: tab.id)
            }
        }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isActive)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
    }
}
