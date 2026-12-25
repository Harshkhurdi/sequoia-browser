import SwiftUI

/// Classic Top Tabs + Slim Navigation Toolbar (`74pt` total: `36pt` tab row + `38pt` navigation row).
/// Faithful native parity with `ClassicTopChrome` in `BrowserChrome.tsx`.
@MainActor
public struct ClassicTopChromeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let engine: BrowserEngine
    public let isDark: Bool
    public let focusRequestID: UUID
    public let availableWidth: CGFloat
    public let onNewTab: () -> Void
    public let onOpenCommandBar: () -> Void
    public let onOpenSettings: () -> Void
    public let onOpenDownloads: (() -> Void)?
    public let musicController: MusicController?
    public let onOpenMusic: (() -> Void)?

    @State private var hoveredTabID: UUID?
    @State private var isSpacePopoverPresented = false
    @State private var pendingSpaceDeletionSummary: SpaceDeletionSummary?
    @State private var isDeletingSpace = false
    @State private var lastSpaceDeletionResult: SpaceDeletionResult?

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        focusRequestID: UUID,
        availableWidth: CGFloat = 1180,
        onNewTab: @escaping () -> Void,
        onOpenCommandBar: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenDownloads: (() -> Void)? = nil,
        musicController: MusicController? = nil,
        onOpenMusic: (() -> Void)? = nil
    ) {
        self.engine = engine
        self.isDark = isDark
        self.focusRequestID = focusRequestID
        self.availableWidth = availableWidth
        self.onNewTab = onNewTab
        self.onOpenCommandBar = onOpenCommandBar
        self.onOpenSettings = onOpenSettings
        self.onOpenDownloads = onOpenDownloads
        self.musicController = musicController
        self.onOpenMusic = onOpenMusic
    }

    private var settings: BrowserSettings { engine.settings }
    private var activeTab: BrowserTab { engine.activeTab }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var accentColor: Color { palette.accent(isDark: isDark) }

    public var body: some View {
        VStack(spacing: 0) {
            // Row 1 (36pt): Traffic lights clearance + traditional horizontal tab strip + New Tab
            HStack(spacing: 8) {
                WindowDragAreaView()
                    .frame(width: SequoiaLayoutMetrics.trafficLightsTopBarLeadingInset, height: 26)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(engine.activeVisibleTabs) { tab in
                            classicTabItem(tab)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                ChromeIconButton(
                    systemName: "plus",
                    size: 24,
                    iconSize: 13,
                    isDark: isDark,
                    helpText: "New Tab (⌘T)",
                    accessibilityLabelText: "New Tab",
                    accessibilityID: "sequoia.classic.newTab",
                    action: onNewTab
                )
            }
            .padding(.trailing, 14)
            .frame(height: SequoiaLayoutMetrics.classicTopTabRowHeight)

            Rectangle()
                .fill(theme.subtleDivider.color)
                .frame(height: 1)

            // Row 2 (38pt): Mono Brand Logo + Back/Forward/Reload | Centered 460pt Address Bar | Pin + Spaces + Private + Settings
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    BrandLogoView(
                        logoID: settings.logoID,
                        paletteID: settings.paletteID,
                        isDark: isDark,
                        variant: .mono,
                        size: 15,
                        monoColor: theme.textSecondary
                    )
                    .padding(.trailing, 4)

                    ChromeIconButton(
                        systemName: "chevron.left",
                        size: 24,
                        iconSize: 12,
                        isDark: isDark,
                        isDisabled: !activeTab.effectiveCanGoBack,
                        helpText: "Back (⌘[)",
                        accessibilityLabelText: "Go back",
                        accessibilityID: "sequoia.classic.back"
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
                        accessibilityID: "sequoia.classic.forward"
                    ) {
                        engine.goForward()
                    }

                    if activeTab.isLoading {
                        ChromeIconButton(
                            systemName: "xmark",
                            size: 24,
                            iconSize: 11,
                            isDark: isDark,
                            helpText: "Stop Loading (⌘.)",
                            accessibilityLabelText: "Stop loading",
                            accessibilityID: "sequoia.classic.stop"
                        ) {
                            engine.stopLoading()
                        }
                    } else {
                        ChromeIconButton(
                            systemName: "arrow.clockwise",
                            size: 24,
                            iconSize: 11.5,
                            isDark: isDark,
                            isDisabled: activeTab.isStartPage,
                            helpText: "Reload Page (⌘R)",
                            accessibilityLabelText: "Reload page",
                            accessibilityID: "sequoia.classic.reload"
                        ) {
                            engine.reload()
                        }
                    }
                }

                Spacer(minLength: 8)

                AddressBarView(
                    engine: engine,
                    isDark: isDark,
                    compact: false,
                    focusRequestID: focusRequestID,
                    onOpenCommandBar: onOpenCommandBar
                )
                .frame(maxWidth: 460)

                Spacer(minLength: 8)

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
                            size: 24,
                            action: onOpenDownloads
                        )
                    }

                    ChromeIconButton(
                        systemName: activeTab.isPinned ? "pin.slash" : "pin",
                        size: 24,
                        iconSize: 12,
                        isDark: isDark,
                        isDisabled: activeTab.isPrivate,
                        helpText: activeTab.isPinned ? "Unpin active tab" : "Pin active tab",
                        accessibilityLabelText: activeTab.isPinned ? "Unpin active tab" : "Pin active tab",
                        accessibilityID: "sequoia.classic.togglePin"
                    ) {
                        engine.togglePin(tabID: activeTab.id)
                    }

                    if availableWidth >= 740 {
                        HStack(spacing: 2) {
                            SpaceSwitcherDotsView(
                                spaces: engine.spaces,
                                activeSpaceID: engine.activeSpaceID,
                                isDark: isDark,
                                canDeleteSpace: engine.canDeleteSpace,
                                onSelectSpace: { engine.selectSpace(id: $0) },
                                onManageSpaces: { isSpacePopoverPresented = true },
                                onRequestDeleteSpace: { space in
                                    requestSpaceDeletion(space)
                                }
                            )

                            Button {
                                isSpacePopoverPresented.toggle()
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(theme.textMuted)
                                    .frame(width: 16, height: 20)
                                    .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("Manage Spaces (\(engine.activeSpace.name))")
                            .accessibilityLabel("Manage Spaces, active Space \(engine.activeSpace.name)")
                            .accessibilityIdentifier("sequoia.classic.spaceTrigger")
                            .popover(isPresented: $isSpacePopoverPresented, arrowEdge: .bottom) {
                                SpaceManagementPopoverView(
                                    engine: engine,
                                    isDark: isDark,
                                    onDismiss: { isSpacePopoverPresented = false }
                                )
                            }
                        }
                    } else {
                        SpaceManagementTriggerButton(
                            engine: engine,
                            isDark: isDark,
                            showSpaceDotOnly: true,
                            arrowEdge: .bottom
                        )
                    }

                    ChromeIconButton(
                        systemName: "eye.slash",
                        size: 24,
                        iconSize: 11.5,
                        isDark: isDark,
                        tintOverride: activeTab.isPrivate ? Color(hex: isDark ? "#C084FC" : "#7E22CE") : nil,
                        helpText: "New Private Tab (⇧⌘N)",
                        accessibilityLabelText: "New Private Tab",
                        accessibilityID: "sequoia.classic.newPrivateTab"
                    ) {
                        engine.openNewPrivateTab()
                    }

                    if let musicController, let onOpenMusic {
                        ChromeIconButton(
                            systemName: "music.note",
                            size: 24,
                            iconSize: 12,
                            isDark: isDark,
                            tintOverride: musicController.isPlaying ? accentColor : nil,
                            helpText: "Music Player (⇧⌘M)",
                            accessibilityLabelText: musicController.isPlaying
                                ? "Music Player, playing \(musicController.displayTitle)"
                                : "Open Music Player",
                            accessibilityID: "sequoia.classic.music",
                            action: onOpenMusic
                        )
                    }

                    ChromeIconButton(
                        systemName: "gearshape",
                        size: 24,
                        iconSize: 12,
                        isDark: isDark,
                        helpText: "Settings (⌘,)",
                        accessibilityLabelText: "Open Settings",
                        accessibilityID: "sequoia.classic.settings",
                        action: onOpenSettings
                    )
                }
            }
            .padding(.horizontal, 14)
            .frame(height: SequoiaLayoutMetrics.classicTopNavRowHeight - 1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: SequoiaLayoutMetrics.classicTopTotalHeight)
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
        .spaceDeletionConfirmationAlert(
            engine: engine,
            pendingSummary: $pendingSpaceDeletionSummary,
            isDeleting: $isDeletingSpace,
            lastResult: $lastSpaceDeletionResult
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Classic top browser bar")
        .accessibilityIdentifier("sequoia.chrome.classicTop")
    }

    private func requestSpaceDeletion(_ space: BrowserSpace) {
        guard engine.canDeleteSpace, !isDeletingSpace else { return }
        Task { @MainActor in
            pendingSpaceDeletionSummary = await engine.deletionSummary(forSpace: space.id)
        }
    }

    private func classicTabItem(_ tab: BrowserTab) -> some View {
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

            if !tab.isPinned {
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
        .padding(.horizontal, tab.isPinned ? 0 : 10)
        .frame(width: tab.isPinned ? 34 : 162, height: 26)
        .background(
            radius.innerShape.fill(
                isActive
                    ? theme.classicActiveTabFill.color
                    : (isHovered ? theme.controlFill.color : Color.clear)
            )
        )
        .overlay(
            radius.innerShape.strokeBorder(
                isActive ? theme.controlActiveBorder.color : Color.clear,
                lineWidth: 1
            )
        )
        .shadow(
            color: isActive && !isDark ? Color.black.opacity(0.06) : Color.clear,
            radius: 1.5,
            y: 0.5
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
