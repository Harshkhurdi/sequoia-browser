import SwiftUI

/// Auto-Slim Vertical Sidebar (`216pt` expanded, `40pt` slim top bar when collapsed via `⌘B`).
/// Faithful native parity with `VerticalSidebarChrome` in `BrowserChrome.tsx` and `ui-dark-vertical-sidebar.png`.
@MainActor
public struct VerticalSidebarChromeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let engine: BrowserEngine
    public let isDark: Bool
    public let focusRequestID: UUID
    public let onNewTab: () -> Void
    public let onOpenCommandBar: () -> Void
    public let onOpenSettings: () -> Void
    public let onOpenDownloads: (() -> Void)?
    public let musicController: MusicController?
    public let onOpenMusic: (() -> Void)?

    @State private var hoveredTabID: UUID?
    @State private var isNewTabHovered = false
    @State private var isSpaceLabelHovered = false
    @State private var isSpacePopoverPresented = false
    @State private var pendingSpaceDeletionSummary: SpaceDeletionSummary?
    @State private var isDeletingSpace = false
    @State private var lastSpaceDeletionResult: SpaceDeletionResult?

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        focusRequestID: UUID,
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
    private var accentSoft: Color { palette.accentSoft(isDark: isDark) }

    private var pinnedTabs: [BrowserTab] {
        engine.activeVisibleTabs.filter(\.isPinned)
    }

    private var unpinnedTabs: [BrowserTab] {
        engine.activeVisibleTabs.filter { !$0.isPinned }
    }

    public var body: some View {
        if settings.sidebarCollapsed {
            collapsedTopBar
        } else {
            expandedSidebar
        }
    }

    // MARK: - Collapsed Slim 40pt Top Bar

    private var collapsedTopBar: some View {
        HStack(spacing: 10) {
            // Leading clearance for real macOS traffic lights + drag area
            WindowDragAreaView()
                .frame(width: SequoiaLayoutMetrics.trafficLightsTopBarLeadingInset, height: 28)

            ChromeIconButton(
                systemName: "sidebar.left",
                size: 28,
                iconSize: 13.5,
                isDark: isDark,
                helpText: "Show Sidebar (⌘B)",
                accessibilityLabelText: "Expand sidebar",
                accessibilityID: "sequoia.sidebar.expand"
            ) {
                engine.toggleSidebarCollapsed()
            }

            BrandLogoView(
                logoID: settings.logoID,
                paletteID: settings.paletteID,
                isDark: isDark,
                variant: .mono,
                size: 15,
                monoColor: theme.textSecondary
            )

            Spacer(minLength: 8)

            AddressBarView(
                engine: engine,
                isDark: isDark,
                compact: false,
                focusRequestID: focusRequestID,
                onOpenCommandBar: onOpenCommandBar
            )
            .frame(maxWidth: 380)

            Spacer(minLength: 8)

            HStack(spacing: 3) {
                if activeTab.isPrivate {
                    PrivateModePillView(
                        isDark: isDark,
                        onClosePrivateSession: { engine.closeActivePrivateSession() }
                    )
                    .padding(.trailing, 2)
                } else {
                    PrivateSessionReturnButton(engine: engine, isDark: isDark)
                        .padding(.trailing, 2)
                }

                if let onOpenDownloads {
                    DownloadsTriggerButton(
                        engine: engine,
                        isDark: isDark,
                        size: 28,
                        action: onOpenDownloads
                    )
                }

                SpaceManagementTriggerButton(
                    engine: engine,
                    isDark: isDark,
                    showSpaceDotOnly: true,
                    arrowEdge: .bottom
                )

                ChromeIconButton(
                    systemName: "plus",
                    size: 28,
                    iconSize: 13.5,
                    isDark: isDark,
                    helpText: "New Tab (⌘T)",
                    accessibilityLabelText: "New Tab",
                    accessibilityID: "sequoia.collapsed.newTab",
                    action: onNewTab
                )

                ChromeIconButton(
                    systemName: "eye.slash",
                    size: 28,
                    iconSize: 12.5,
                    isDark: isDark,
                    tintOverride: activeTab.isPrivate ? Color(hex: isDark ? "#C084FC" : "#7E22CE") : nil,
                    helpText: "New Private Tab (⇧⌘N)",
                    accessibilityLabelText: "New Private Tab",
                    accessibilityID: "sequoia.collapsed.newPrivateTab"
                ) {
                    engine.openNewPrivateTab()
                }

                if let musicController, let onOpenMusic {
                    ChromeIconButton(
                        systemName: "music.note",
                        size: 28,
                        iconSize: 13,
                        isDark: isDark,
                        tintOverride: musicController.isPlaying ? accentColor : nil,
                        helpText: "Music Player (⇧⌘M)",
                        accessibilityLabelText: musicController.isPlaying
                            ? "Music Player, playing \(musicController.displayTitle)"
                            : "Open Music Player",
                        accessibilityID: "sequoia.collapsed.music",
                        action: onOpenMusic
                    )
                }

                ChromeIconButton(
                    systemName: "gearshape",
                    size: 28,
                    iconSize: 13,
                    isDark: isDark,
                    helpText: "Settings (⌘,)",
                    accessibilityLabelText: "Open Settings",
                    accessibilityID: "sequoia.collapsed.settings",
                    action: onOpenSettings
                )
            }
        }
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity)
        .frame(height: SequoiaLayoutMetrics.sidebarCollapsedBarHeight)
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
        .accessibilityLabel("Collapsed browser bar")
        .accessibilityIdentifier("sequoia.chrome.sidebarCollapsed")
    }

    // MARK: - Expanded 216pt Vertical Sidebar

    private var expandedSidebar: some View {
        VStack(spacing: 0) {
            // Top Bar: Native Traffic Lights clearance + Back / Forward / Reload / Collapse
            HStack(spacing: 2) {
                WindowDragAreaView()
                    .frame(minWidth: SequoiaLayoutMetrics.trafficLightsSidebarLeadingInset, maxWidth: .infinity)
                    .frame(height: 24)

                HStack(spacing: 2) {
                    ChromeIconButton(
                        systemName: "chevron.left",
                        size: 24,
                        iconSize: 12,
                        isDark: isDark,
                        isDisabled: !activeTab.effectiveCanGoBack,
                        helpText: "Back (⌘[)",
                        accessibilityLabelText: "Go back",
                        accessibilityID: "sequoia.sidebar.back"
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
                        accessibilityID: "sequoia.sidebar.forward"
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
                            accessibilityID: "sequoia.sidebar.stop"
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
                            accessibilityID: "sequoia.sidebar.reload"
                        ) {
                            engine.reload()
                        }
                    }

                    ChromeIconButton(
                        systemName: "sidebar.left",
                        size: 24,
                        iconSize: 12.5,
                        isDark: isDark,
                        helpText: "Collapse Sidebar (⌘B)",
                        accessibilityLabelText: "Collapse sidebar",
                        accessibilityID: "sequoia.sidebar.collapse"
                    ) {
                        engine.toggleSidebarCollapsed()
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 10)

            // Inline Editable Address Bar (30pt)
            AddressBarView(
                engine: engine,
                isDark: isDark,
                compact: false,
                focusRequestID: focusRequestID,
                onOpenCommandBar: onOpenCommandBar
            )
            .padding(.top, 12)

            // Adaptive Pinned Tabs Grid (1-col, 2-col, or 3-col)
            if !pinnedTabs.isEmpty {
                let columnCount = min(pinnedTabs.count, 3)
                let columns = Array(
                    repeating: GridItem(.flexible(), spacing: 6),
                    count: columnCount
                )
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(pinnedTabs) { tab in
                        pinnedTabTile(tab)
                    }
                }
                .padding(.top, 12)
            }

            // Hairline divider (my-2.5)
            Rectangle()
                .fill(theme.subtleDivider.color)
                .frame(height: 1)
                .padding(.vertical, 10)

            // Scrollable Open Tabs List + New Tab row
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    ForEach(unpinnedTabs) { tab in
                        openTabRow(tab)
                    }

                    HStack(spacing: 4) {
                        Button(action: onNewTab) {
                            HStack(spacing: 8) {
                                Image(systemName: "plus")
                                    .font(.system(size: 12, weight: .medium))
                                Text("New Tab")
                                    .font(.system(size: 12, weight: .medium))
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(isNewTabHovered ? theme.textPrimary : theme.textSecondary)
                            .padding(.leading, 8)
                            .padding(.trailing, 4)
                            .frame(height: 30)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("New Tab (⌘T)")
                        .accessibilityLabel("New Tab")
                        .accessibilityIdentifier("sequoia.sidebar.newTab")

                        if !activeTab.isPrivate {
                            PrivateSessionReturnButton(engine: engine, isDark: isDark)
                        }

                        if let onOpenDownloads {
                            DownloadsTriggerButton(
                                engine: engine,
                                isDark: isDark,
                                size: 22,
                                action: onOpenDownloads
                            )
                        }

                        ChromeIconButton(
                            systemName: "eye.slash",
                            size: 22,
                            iconSize: 11,
                            isDark: isDark,
                            tintOverride: activeTab.isPrivate ? Color(hex: isDark ? "#C084FC" : "#7E22CE") : nil,
                            helpText: "New Private Tab (⇧⌘N)",
                            accessibilityLabelText: "New Private Tab",
                            accessibilityID: "sequoia.sidebar.newPrivateTab"
                        ) {
                            engine.openNewPrivateTab()
                        }
                        .opacity(isNewTabHovered || activeTab.isPrivate ? 0.9 : 0.55)
                        .padding(.trailing, 4)
                    }
                    .frame(height: 30)
                    .background(
                        radius.innerShape
                            .fill(isNewTabHovered ? theme.controlFill.color : Color.clear)
                    )
                    .padding(.top, 4)
                    .onHover { isNewTabHovered = $0 }
                    .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isNewTabHovered)
                }
            }
            .frame(maxHeight: .infinity)

            // Frosted Mini Music Player directly above the Space/Settings footer hairline (ui-dark-vertical-sidebar.png)
            if let musicController, let onOpenMusic {
                SidebarMiniPlayerView(
                    music: musicController,
                    settings: settings,
                    isDark: isDark,
                    onOpenPlayer: onOpenMusic
                )
                .padding(.top, 8)
            }

            // Clean bottom bar matching ui-dark-vertical-sidebar.png: 15pt mono brand mark + active Space name | 3 Space dots + Settings
            Rectangle()
                .fill(theme.subtleDivider.color)
                .frame(height: 1)
                .padding(.top, 8)

            HStack(spacing: 4) {
                Button {
                    isSpacePopoverPresented.toggle()
                } label: {
                    HStack(spacing: 6) {
                        BrandLogoView(
                            logoID: settings.logoID,
                            paletteID: settings.paletteID,
                            isDark: isDark,
                            variant: .mono,
                            size: 15,
                            monoColor: theme.textSecondary
                        )
                        Text(activeTab.isPrivate ? "Private" : engine.activeSpace.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(
                                activeTab.isPrivate
                                    ? Color(hex: isDark ? "#C084FC" : "#7E22CE")
                                    : (isSpaceLabelHovered || isSpacePopoverPresented ? theme.textPrimary : theme.textSecondary)
                            )
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(isSpaceLabelHovered || isSpacePopoverPresented ? theme.controlFill.color : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isSpaceLabelHovered = $0 }
                .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isSpaceLabelHovered)
                .help(activeTab.isPrivate ? "Private Session — Manage Spaces" : "\(engine.activeSpace.name) Space — Manage Spaces")
                .accessibilityLabel(activeTab.isPrivate ? "Private Session, Manage Spaces" : "\(engine.activeSpace.name) Space, Manage Spaces")
                .accessibilityIdentifier("sequoia.sidebar.spaceTrigger")
                .popover(isPresented: $isSpacePopoverPresented, arrowEdge: .top) {
                    SpaceManagementPopoverView(
                        engine: engine,
                        isDark: isDark,
                        onDismiss: { isSpacePopoverPresented = false }
                    )
                }
                .layoutPriority(1)
                .contextMenu {
                    Button("Manage Spaces…") {
                        isSpacePopoverPresented = true
                    }
                    if activeTab.isPrivate || engine.hasActivePrivateSession {
                        Divider()
                        Button("Close Private Session", role: .destructive) {
                            engine.closeActivePrivateSession()
                        }
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Group {
                        if engine.spaces.count > 4 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                sidebarSpaceDots
                            }
                            .frame(maxWidth: 78)
                        } else {
                            sidebarSpaceDots
                        }
                    }

                    ChromeIconButton(
                        systemName: "gearshape",
                        size: 22,
                        iconSize: 12,
                        isDark: isDark,
                        helpText: "Settings (⌘,)",
                        accessibilityLabelText: "Open Settings",
                        accessibilityID: "sequoia.sidebar.settings",
                        action: onOpenSettings
                    )
                }
            }
            .padding(.horizontal, 2)
            .padding(.top, 10)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .frame(width: SequoiaLayoutMetrics.sidebarExpandedWidth)
        .frame(maxHeight: .infinity)
        .background(
            VibrancyBackdropView(
                vibrancyID: settings.vibrancyID,
                role: .chrome,
                isDark: isDark
            )
        )
        .overlay(alignment: .trailing) {
            Rectangle()
                .fill(theme.hairlineBorder.color)
                .frame(width: 1)
        }
        .spaceDeletionConfirmationAlert(
            engine: engine,
            pendingSummary: $pendingSpaceDeletionSummary,
            isDeleting: $isDeletingSpace,
            lastResult: $lastSpaceDeletionResult
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Browser sidebar")
        .accessibilityIdentifier("sequoia.chrome.sidebarExpanded")
    }

    private var sidebarSpaceDots: some View {
        SpaceSwitcherDotsView(
            spaces: engine.spaces,
            activeSpaceID: engine.activeSpaceID,
            isDark: isDark,
            hitTargetSize: 18,
            spacing: 2,
            canDeleteSpace: engine.canDeleteSpace,
            onSelectSpace: { engine.selectSpace(id: $0) },
            onManageSpaces: { isSpacePopoverPresented = true },
            onRequestDeleteSpace: { space in
                requestSpaceDeletion(space)
            }
        )
    }

    private func requestSpaceDeletion(_ space: BrowserSpace) {
        guard engine.canDeleteSpace, !isDeletingSpace else { return }
        Task { @MainActor in
            pendingSpaceDeletionSummary = await engine.deletionSummary(forSpace: space.id)
        }
    }

    // MARK: - Pinned Tab Tile (36pt tall)

    private func pinnedTabTile(_ tab: BrowserTab) -> some View {
        let isActive = tab.id == engine.activeTabID
        let isHovered = hoveredTabID == tab.id

        return ZStack(alignment: .topTrailing) {
            Button {
                engine.selectTab(id: tab.id)
            } label: {
                TabGlyphView(
                    tab: tab,
                    logoID: settings.logoID,
                    paletteID: settings.paletteID,
                    isDark: isDark,
                    size: 15
                )
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .background(
                    radius.innerShape.fill(
                        isActive
                            ? accentSoft
                            : (isHovered ? theme.controlHoverFill.color : theme.cardFill.color)
                    )
                )
                .overlay(
                    radius.innerShape.strokeBorder(
                        isActive ? theme.controlActiveBorder.color : theme.cardBorder.color,
                        lineWidth: 1
                    )
                )
                .contentShape(radius.innerShape)
            }
            .buttonStyle(.plain)
            .help(
                tab.isSharedPin
                    ? "\(tab.title) (Shared Pin across Spaces)"
                    : "\(tab.title) (Pinned in \(engine.activeSpace.name))"
            )
            .accessibilityLabel(tab.isSharedPin ? "Shared pinned tab: \(tab.title)" : "Pinned tab: \(tab.title)")
            .accessibilityAddTraits(isActive ? [.isSelected] : [])

            if tab.isSharedPin && !isHovered {
                Circle()
                    .fill(accentColor.opacity(0.75))
                    .frame(width: 4, height: 4)
                    .padding(5)
                    .allowsHitTesting(false)
            }

            if isHovered {
                Button {
                    engine.togglePin(tabID: tab.id)
                } label: {
                    Image(systemName: "pin.slash.fill")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 15, height: 15)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(isDark ? Color(hex: "#18181B").opacity(0.92) : Color.white.opacity(0.9))
                        )
                }
                .buttonStyle(.plain)
                .padding(2)
                .help("Unpin tab")
                .accessibilityLabel("Unpin \(tab.title)")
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
            tabContextMenu(for: tab)
        }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isActive)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
    }

    // MARK: - Open Tab Row (32pt tall)

    private func openTabRow(_ tab: BrowserTab) -> some View {
        let isActive = tab.id == engine.activeTabID
        let isHovered = hoveredTabID == tab.id

        return HStack(spacing: 7) {
            Button {
                engine.selectTab(id: tab.id)
            } label: {
                HStack(spacing: 8) {
                    TabGlyphView(
                        tab: tab,
                        logoID: settings.logoID,
                        paletteID: settings.paletteID,
                        isDark: isDark,
                        size: 13.5
                    )

                    Text(tab.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(
                            isActive || isHovered ? theme.textPrimary : theme.textSecondary
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tab.title)
            .accessibilityAddTraits(isActive ? [.isSelected] : [])

            if tab.isPlayingAudio {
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

            if isHovered {
                HStack(spacing: 2) {
                    if !tab.isPrivate {
                        Button {
                            engine.togglePin(tabID: tab.id)
                        } label: {
                            Image(systemName: "pin")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(theme.textMuted)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .help("Pin tab")
                        .accessibilityLabel("Pin \(tab.title)")
                    }

                    Button {
                        engine.closeTab(id: tab.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(theme.textMuted)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("Close tab")
                    .accessibilityLabel("Close \(tab.title)")
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .background(
            radius.innerShape.fill(
                isActive
                    ? accentSoft
                    : (isHovered ? theme.controlFill.color : Color.clear)
            )
        )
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
            tabContextMenu(for: tab)
        }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isActive)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
    }

    @ViewBuilder
    private func tabContextMenu(for tab: BrowserTab) -> some View {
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
}
