import SwiftUI

/// Root native Sequoia Browser shell coordinating all 3 tab architectures
/// (Vertical Sidebar, Compact Top Bar, Classic Top Tabs), Start Page, Command Bar, and Settings Sheet.
///
/// **Zero-Reload Structural Invariant (Contract A):**
/// `WebViewHostView` lives inside ONE single unmoved viewport child of the root `ZStack`—never
/// inside a conditional branch on `tabArchitecture` or `sidebarCollapsed`. Switching between
/// Side Bar, Collapsed Bar, Compact Top, and Classic Top only updates the viewport's leading/top
/// padding insets, keeping the live `WKWebView` attached with zero reloads and intact DOM/scroll/form state.
///
/// **Compositing Invariant (§2.1):**
/// Vibrancy (`NSVisualEffectView`) is applied ONLY to browser chrome and the Start Page.
/// When a live web page is displayed, the viewport uses an opaque surface (`#111216` Dark / `#FFFFFF` Light)
/// behind `WKWebView` with zero stacked blur.
@MainActor
public struct BrowserShellView<ExtraOverlay: View>: View {
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let engine: BrowserEngine
    @Binding public var isCommandPalettePresented: Bool
    @Binding public var commandPaletteOpensInNewTab: Bool
    @Binding public var isSettingsPresented: Bool
    @Binding public var isDownloadsPresented: Bool
    @Binding public var isBookmarksPresented: Bool
    public let musicController: MusicController?
    @Binding public var isMusicPresented: Bool
    public let onToggleMusic: (() -> Void)?
    public let addressFocusRequestID: UUID
    /// Optional frozen date used by deterministic visual snapshot tests.
    public let fixedClockDate: Date?
    public let onBookmarkCurrentTab: (() -> Void)?
    private let extraOverlay: () -> ExtraOverlay

    @State private var dismissedRecoveryBackupURL: URL?
    @State private var dismissedPersistenceError: String?
    @State private var isRetryingStorage = false

    public init(
        engine: BrowserEngine,
        isCommandPalettePresented: Binding<Bool>,
        commandPaletteOpensInNewTab: Binding<Bool>,
        isSettingsPresented: Binding<Bool>,
        isDownloadsPresented: Binding<Bool> = .constant(false),
        isBookmarksPresented: Binding<Bool> = .constant(false),
        musicController: MusicController? = nil,
        isMusicPresented: Binding<Bool> = .constant(false),
        onToggleMusic: (() -> Void)? = nil,
        addressFocusRequestID: UUID,
        fixedClockDate: Date? = nil,
        onBookmarkCurrentTab: (() -> Void)? = nil,
        @ViewBuilder extraOverlay: @escaping () -> ExtraOverlay
    ) {
        self.engine = engine
        self._isCommandPalettePresented = isCommandPalettePresented
        self._commandPaletteOpensInNewTab = commandPaletteOpensInNewTab
        self._isSettingsPresented = isSettingsPresented
        self._isDownloadsPresented = isDownloadsPresented
        self._isBookmarksPresented = isBookmarksPresented
        self.musicController = musicController
        self._isMusicPresented = isMusicPresented
        self.onToggleMusic = onToggleMusic
        self.addressFocusRequestID = addressFocusRequestID
        self.fixedClockDate = fixedClockDate
        self.onBookmarkCurrentTab = onBookmarkCurrentTab
        self.extraOverlay = extraOverlay
    }

    private var settings: BrowserSettings { engine.settings }

    private var isDark: Bool {
        settings.theme.resolvedIsDark(systemColorScheme: systemColorScheme)
    }

    private var theme: SequoiaThemeTokens {
        SequoiaThemeTokens.tokens(isDark: isDark)
    }

    private var viewportLeadingInset: CGFloat {
        switch settings.tabArchitecture {
        case .verticalSidebar:
            return settings.sidebarCollapsed ? 0 : SequoiaLayoutMetrics.sidebarExpandedWidth
        case .compactTop, .classicTop:
            return 0
        }
    }

    private var viewportTopInset: CGFloat {
        switch settings.tabArchitecture {
        case .verticalSidebar:
            return settings.sidebarCollapsed ? SequoiaLayoutMetrics.sidebarCollapsedBarHeight : 0
        case .compactTop:
            return SequoiaLayoutMetrics.compactTopBarHeight
        case .classicTop:
            return SequoiaLayoutMetrics.classicTopTotalHeight
        }
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                // 1. SINGLE UNMOVED VIEWPORT SLOT (NEVER branched on tabArchitecture)
                viewportContainer(
                    viewportWidth: max(0, proxy.size.width - viewportLeadingInset)
                )
                .padding(.leading, viewportLeadingInset)
                .padding(.top, viewportTopInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // 2. ACTIVE CHROME BAR / SIDEBAR OVERLAY
                activeChromeOverlay(availableWidth: proxy.size.width)

                // 3. OPTIONAL EXTENSIBLE OVERLAY SLOT (Phase 3 Find bar / Downloads popover)
                extraOverlay()
                    .padding(.leading, viewportLeadingInset)
                    .padding(.top, viewportTopInset)

                // 3.5. DOWNLOADS & BOOKMARKS FROSTED POPOVERS (Phase 3)
                if isDownloadsPresented {
                    DownloadsPopoverView(
                        engine: engine,
                        isDark: isDark,
                        onDismiss: {
                            isDownloadsPresented = false
                        }
                    )
                    .transition(.opacity)
                    .zIndex(35)
                }

                if isBookmarksPresented {
                    BookmarksPopoverView(
                        engine: engine,
                        isDark: isDark,
                        onDismiss: {
                            isBookmarksPresented = false
                        }
                    )
                    .transition(.opacity)
                    .zIndex(36)
                }

                // 4. SPOTLIGHT COMMAND BAR (⌘K)
                if isCommandPalettePresented {
                    CommandPaletteView(
                        engine: engine,
                        isDark: isDark,
                        openInNewTab: commandPaletteOpensInNewTab,
                        onDismiss: {
                            isCommandPalettePresented = false
                            commandPaletteOpensInNewTab = false
                        },
                        onOpenSettings: {
                            isCommandPalettePresented = false
                            isSettingsPresented = true
                        },
                        onNewTab: {
                            engine.openNewTab()
                        },
                        onBookmarkCurrentTab: onBookmarkCurrentTab ?? {
                            engine.toggleBookmarkForCurrentTab()
                        },
                        onToggleMusic: commandOpenMusicAction
                    )
                    .transition(.opacity)
                    .zIndex(40)
                }

                // 4.5. FROSTED MUSIC PLAYER POPOVER (⇧⌘M)
                if isMusicPresented, let musicController {
                    MusicPlayerPopoverView(
                        music: musicController,
                        settings: settings,
                        isDark: isDark,
                        onDismiss: {
                            isMusicPresented = false
                        }
                    )
                    .transition(.opacity)
                    .zIndex(45)
                }

                // 5. SETTINGS SHEET (⌘,)
                if isSettingsPresented {
                    BrowserSettingsSheetView(
                        engine: engine,
                        isDark: isDark,
                        onDismiss: {
                            isSettingsPresented = false
                        }
                    )
                    .transition(.opacity)
                    .zIndex(50)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(WindowChromeConfigurator(themePreference: settings.theme))
        .preferredColorScheme(settings.theme.preferredColorScheme)
        .frame(minWidth: 640, minHeight: 460)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: settings.tabArchitecture)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: settings.sidebarCollapsed)
        .animation(SequoiaMotion.commandPresent(reduceMotion: reduceMotion), value: isCommandPalettePresented)
        .animation(SequoiaMotion.commandPresent(reduceMotion: reduceMotion), value: isSettingsPresented)
        .animation(SequoiaMotion.commandPresent(reduceMotion: reduceMotion), value: isDownloadsPresented)
        .animation(SequoiaMotion.commandPresent(reduceMotion: reduceMotion), value: isBookmarksPresented)
        .animation(SequoiaMotion.commandPresent(reduceMotion: reduceMotion), value: isMusicPresented)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: engine.findState.isPresented)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: engine.floatingVideoSession?.sourceTabID)
        .alert(
            "Share Pin Across Spaces?",
            isPresented: Binding(
                get: { engine.pendingSharePinConfirmationTabID != nil },
                set: { presented in
                    if !presented {
                        engine.cancelPendingSharePinAcrossSpaces()
                    }
                }
            )
        ) {
            Button("Cancel", role: .cancel) {
                engine.cancelPendingSharePinAcrossSpaces()
            }
            Button("Share Across Spaces") {
                engine.confirmPendingSharePinAcrossSpaces()
            }
        } message: {
            let spaceNames = engine.spaces.map(\.name).joined(separator: ", ")
            Text("Sharing this pin adds an independent shortcut across \(spaceNames.isEmpty ? "all normal Spaces" : "\(spaceNames) Spaces"). Each Space keeps its own isolated cookies and sessions.")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sequoia.browserShell")
    }

    // MARK: - Single Unmoved Viewport Container

    internal static func shouldShowUnloadedTabCard(
        for tab: BrowserTab,
        hasActiveWebView: Bool
    ) -> Bool {
        !tab.isStartPage && tab.isPendingLazyLoad && !hasActiveWebView
    }

    internal static func shouldShowProtectionDecisionCard(
        for shieldState: ActiveTabShieldState
    ) -> Bool {
        shieldState.isAwaitingInitialProtectionDecision
    }

    private func viewportContainer(viewportWidth: CGFloat) -> some View {
        let shieldState = engine.activeTabShieldState()
        let showProtectionDecisionCard = Self.shouldShowProtectionDecisionCard(for: shieldState)
        let showUnloadedCard = !showProtectionDecisionCard && Self.shouldShowUnloadedTabCard(
            for: engine.activeTab,
            hasActiveWebView: engine.activeWebView != nil
        )

        return ZStack(alignment: .top) {
            // Strictly opaque surface when rendering a live web page (zero double-stacked vibrancy).
            if !engine.activeTab.isStartPage {
                theme.viewportSurface
                    .ignoresSafeArea()
            }

            // Permanently mounted WebView host: never recreated when layout changes.
            WebViewHostView(webView: engine.activeWebView)
                .opacity((engine.activeTab.isStartPage || showUnloadedCard || showProtectionDecisionCard) ? 0 : 1)
                .allowsHitTesting(!engine.activeTab.isStartPage && !showUnloadedCard && !showProtectionDecisionCard)
                .accessibilityIdentifier("sequoia.viewport.webViewHost")

            if engine.activeTab.isStartPage {
                StartPageView(
                    engine: engine,
                    isDark: isDark,
                    availableWidth: viewportWidth,
                    fixedClockDate: fixedClockDate,
                    isOverlayPresented: isCommandPalettePresented
                        || isSettingsPresented
                        || isDownloadsPresented
                        || isBookmarksPresented
                        || isMusicPresented
                        || engine.findState.isPresented
                        || showProtectionDecisionCard,
                    onOpenCommandBar: {
                        commandPaletteOpensInNewTab = false
                        isCommandPalettePresented = true
                    }
                )
            } else if showUnloadedCard {
                unloadedTabCardView
            }

            if showProtectionDecisionCard {
                protectionDecisionCardView(state: shieldState)
                    .zIndex(15)
            }

            // Status / Recovery Banners (Database recovery, URL rejection, popup blocked, process termination, navigation error)
            statusBannersOverlay

            // Floating Find-in-Page bar positioned at top-right of viewport (never overlaps chrome)
            if engine.findState.isPresented {
                HStack {
                    Spacer(minLength: 0)
                    FindBarView(engine: engine, isDark: isDark)
                }
                .padding(.top, 10)
                .padding(.trailing, 14)
                .transition(.opacity)
                .zIndex(20)
            }

            // Automatic Floating Video Player Overlay (Phase 5.1 — strictly inside content viewport)
            if let floatingSession = engine.floatingVideoSession,
               let floatingWebView = engine.floatingVideoWebView
            {
                FloatingVideoOverlayView(
                    engine: engine,
                    session: floatingSession,
                    webView: floatingWebView,
                    isDark: isDark
                )
                .transition(.opacity)
                .zIndex(25)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Non-intrusive Sequoia protection notice card shown when content blocker compilation failed
    /// before initial navigation so the user explicitly chooses to retry or continue unprotected.
    private func protectionDecisionCardView(state: ActiveTabShieldState) -> some View {
        let radius = settings.cornerRadiusID
        let palette = settings.paletteID.tokens
        let warningColor = Color(hex: isDark ? "#F87171" : "#DC2626")

        return ZStack {
            theme.viewportSurface.opacity(0.92)
                .ignoresSafeArea()

            VStack {
                Spacer(minLength: 24)

                VStack(spacing: 14) {
                    ZStack {
                        radius.innerShape
                            .fill(warningColor.opacity(isDark ? 0.16 : 0.10))
                            .frame(width: 42, height: 42)

                        Image(systemName: "exclamationmark.shield")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(warningColor)
                            .accessibilityHidden(true)
                    }

                    VStack(spacing: 5) {
                        Text("Content Protection Unavailable")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(theme.textPrimary)
                            .multilineTextAlignment(.center)

                        if let host = state.host {
                            Text(host)
                                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                .foregroundStyle(theme.textMuted)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Text("\(state.blockerStatus.summaryLabel). Sequoia paused this navigation instead of silently loading without protection.")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        Button {
                            engine.retryPendingProtectedNavigation()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("Retry Protection")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(palette.accentForeground(isDark: isDark))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(radius.innerShape.fill(palette.accent(isDark: isDark)))
                            .contentShape(radius.innerShape)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Retry Protection")
                        .accessibilityIdentifier("sequoia.viewport.protectionDecision.retry")

                        Button {
                            engine.proceedUnprotectedForPendingBlockedNavigation()
                        } label: {
                            Text("Continue Without Protection")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.textPrimary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(radius.innerShape.fill(theme.controlFill.color))
                                .overlay(radius.innerShape.strokeBorder(theme.controlBorder.color, lineWidth: 1))
                                .contentShape(radius.innerShape)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Continue Without Protection")
                        .accessibilityIdentifier("sequoia.viewport.protectionDecision.continue")
                    }
                    .padding(.top, 2)
                }
                .padding(24)
                .frame(maxWidth: 420)
                .background(radius.outerShape.fill(theme.dialogSurface.color))
                .overlay(radius.outerShape.strokeBorder(theme.dialogBorder.color, lineWidth: 1))
                .shadow(color: Color.black.opacity(isDark ? 0.38 : 0.14), radius: 18, y: 8)
                .padding(.horizontal, 24)

                Spacer(minLength: 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Content protection decision required")
        .accessibilityIdentifier("sequoia.viewport.protectionDecision")
    }

    /// Minimalist Sequoia card shown when a tab is preserved after site-data clearing without auto-reconnecting (A81).
    private var unloadedTabCardView: some View {
        let radius = settings.cornerRadiusID
        let palette = settings.paletteID.tokens
        let domain = engine.activeDisplayDomain

        return VStack {
            Spacer(minLength: 24)

            VStack(spacing: 14) {
                ZStack {
                    radius.innerShape
                        .fill(palette.accentSoft(isDark: isDark))
                        .frame(width: 40, height: 40)

                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(palette.accent(isDark: isDark))
                        .accessibilityHidden(true)
                }

                VStack(spacing: 4) {
                    Text(engine.activeTab.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    if !domain.isEmpty {
                        Text(domain)
                            .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(theme.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Text("This tab was unloaded to keep your site data cleared without automatically reconnecting.")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button {
                        engine.reload()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Reload Page")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(palette.accentForeground(isDark: isDark))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(radius.innerShape.fill(palette.accent(isDark: isDark)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reload Page")
                    .accessibilityIdentifier("sequoia.viewport.unloadedTab.reload")

                    Button {
                        engine.navigate(input: "")
                    } label: {
                        Text("Start Page")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(radius.innerShape.fill(theme.controlFill.color))
                            .overlay(radius.innerShape.strokeBorder(theme.controlBorder.color, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Start Page")
                    .accessibilityIdentifier("sequoia.viewport.unloadedTab.startPage")
                }
                .padding(.top, 2)
            }
            .padding(24)
            .frame(maxWidth: 380)
            .background(radius.outerShape.fill(theme.cardFill.color))
            .overlay(radius.outerShape.strokeBorder(theme.cardBorder.color, lineWidth: 1))
            .padding(.horizontal, 24)

            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Unloaded tab")
        .accessibilityIdentifier("sequoia.viewport.unloadedTab")
    }

    // MARK: - Active Chrome Switcher

    private var chromeOpenMusicAction: (() -> Void)? {
        guard musicController != nil else { return nil }
        return { toggleMusicPlayer() }
    }

    private var commandOpenMusicAction: (() -> Void)? {
        if musicController != nil {
            return { toggleMusicPlayer() }
        }
        return onToggleMusic
    }

    @ViewBuilder
    private func activeChromeOverlay(availableWidth: CGFloat) -> some View {
        switch settings.tabArchitecture {
        case .verticalSidebar:
            VerticalSidebarChromeView(
                engine: engine,
                isDark: isDark,
                focusRequestID: addressFocusRequestID,
                onNewTab: handleNewTabAction,
                onOpenCommandBar: openCommandPaletteInPlace,
                onOpenSettings: openSettingsSheet,
                onOpenDownloads: openDownloadsPopover,
                musicController: musicController,
                onOpenMusic: chromeOpenMusicAction
            )

        case .compactTop:
            CompactTopChromeView(
                engine: engine,
                isDark: isDark,
                focusRequestID: addressFocusRequestID,
                availableWidth: availableWidth,
                onNewTab: handleNewTabAction,
                onOpenCommandBar: openCommandPaletteInPlace,
                onOpenSettings: openSettingsSheet,
                onOpenDownloads: openDownloadsPopover,
                musicController: musicController,
                onOpenMusic: chromeOpenMusicAction
            )

        case .classicTop:
            ClassicTopChromeView(
                engine: engine,
                isDark: isDark,
                focusRequestID: addressFocusRequestID,
                availableWidth: availableWidth,
                onNewTab: handleNewTabAction,
                onOpenCommandBar: openCommandPaletteInPlace,
                onOpenSettings: openSettingsSheet,
                onOpenDownloads: openDownloadsPopover,
                musicController: musicController,
                onOpenMusic: chromeOpenMusicAction
            )
        }
    }

    // MARK: - Status & Recovery Banners

    @ViewBuilder
    private var statusBannersOverlay: some View {
        VStack(spacing: 6) {
            switch engine.storageAvailabilityState {
            case .degradedTemporary(let kind, let reason, let canRetry):
                let restoreProtectionNote: String = {
                    if case .failed = engine.sessionRestoreStatus {
                        return " Your previously saved session on disk is protected and will not be overwritten."
                    }
                    return ""
                }()
                statusBanner(
                    icon: "externaldrive.badge.exclamationmark",
                    iconColor: Color(hex: isDark ? "#F87171" : "#DC2626"),
                    message: "Temporary Session Mode (\(storageFailureLabel(kind))): bookmarks, history, favorites, and open tabs are not being saved to disk.\(restoreProtectionNote) \(reason)",
                    actionTitle: canRetry ? (isRetryingStorage ? "Retrying…" : "Retry Storage") : "OK",
                    isProminent: canRetry
                ) {
                    guard canRetry, !isRetryingStorage else { return }
                    isRetryingStorage = true
                    Task { @MainActor in
                        await engine.retryStorageInitialization()
                        isRetryingStorage = false
                    }
                }
                .accessibilityIdentifier("sequoia.banner.storageDegraded")

            case .recovered(let recovery):
                if dismissedRecoveryBackupURL != recovery.corruptBackupURL {
                    statusBanner(
                        icon: "externaldrive.badge.exclamationmark",
                        iconColor: Color(hex: isDark ? "#FB923C" : "#EA580C"),
                        message: "Database recovery active: previous file preserved at \(recovery.corruptBackupURL.lastPathComponent).",
                        actionTitle: "Dismiss",
                        isProminent: false
                    ) {
                        dismissedRecoveryBackupURL = recovery.corruptBackupURL
                    }
                    .accessibilityIdentifier("sequoia.banner.databaseRecovery")
                }

            case .initializing, .ready:
                if let recovery = engine.databaseRecoveryNotice,
                   dismissedRecoveryBackupURL != recovery.corruptBackupURL
                {
                    statusBanner(
                        icon: "externaldrive.badge.exclamationmark",
                        iconColor: Color(hex: isDark ? "#FB923C" : "#EA580C"),
                        message: "Database recovery active: previous file preserved at \(recovery.corruptBackupURL.lastPathComponent).",
                        actionTitle: "Dismiss",
                        isProminent: false
                    ) {
                        dismissedRecoveryBackupURL = recovery.corruptBackupURL
                    }
                    .accessibilityIdentifier("sequoia.banner.databaseRecovery")
                }
            }

            // A69/A70: Surface session restore failure whenever not already covered by degradedTemporary.
            if case .failed = engine.sessionRestoreStatus,
               case .degradedTemporary = engine.storageAvailabilityState
            {
                // Already communicated cleanly in the degraded storage banner above.
            } else if case .failed(_, let restoreReason) = engine.sessionRestoreStatus {
                statusBanner(
                    icon: "exclamationmark.arrow.trianglehead.counterclockwise",
                    iconColor: Color(hex: isDark ? "#F87171" : "#DC2626"),
                    message: "Previous session restore failed (\(restoreReason)). Your saved session on disk is protected from being overwritten.",
                    actionTitle: isRetryingStorage ? "Retrying…" : "Retry Restore",
                    isProminent: true
                ) {
                    guard !isRetryingStorage else { return }
                    isRetryingStorage = true
                    Task { @MainActor in
                        await engine.retryStorageInitialization()
                        isRetryingStorage = false
                    }
                }
                .accessibilityIdentifier("sequoia.banner.sessionRestoreFailed")
            }

            if let persistenceError = engine.lastPersistenceError,
               dismissedPersistenceError != persistenceError
            {
                statusBanner(
                    icon: "exclamationmark.triangle.fill",
                    iconColor: Color(hex: isDark ? "#FB923C" : "#EA580C"),
                    message: "Local save issue: \(persistenceError)",
                    actionTitle: "Dismiss",
                    isProminent: false
                ) {
                    dismissedPersistenceError = persistenceError
                }
                .accessibilityIdentifier("sequoia.banner.persistenceError")
            }

            if let rejection = engine.lastRejectionNotice {
                statusBanner(
                    icon: "hand.raised.fill",
                    iconColor: Color(hex: isDark ? "#FB923C" : "#EA580C"),
                    message: rejection.userMessage,
                    actionTitle: "Dismiss",
                    isProminent: false
                ) {
                    engine.lastRejectionNotice = nil
                }
                .accessibilityIdentifier("sequoia.banner.rejection")
            }

            if let popupNotice = engine.lastPopupBlockedNotice {
                statusBanner(
                    icon: "rectangle.badge.xmark",
                    iconColor: Color(hex: isDark ? "#FB923C" : "#EA580C"),
                    message: popupNotice,
                    actionTitle: "Dismiss",
                    isProminent: false
                ) {
                    engine.lastPopupBlockedNotice = nil
                }
                .accessibilityIdentifier("sequoia.banner.popupBlocked")
            }

            if engine.activeTab.isWebContentTerminated {
                statusBanner(
                    icon: "exclamationmark.triangle.fill",
                    iconColor: Color(hex: isDark ? "#F87171" : "#DC2626"),
                    message: "Web content process terminated. Reload manually to recover (forms are not resubmitted automatically).",
                    actionTitle: "Reload Page",
                    isProminent: true
                ) {
                    engine.reload()
                }
                .accessibilityIdentifier("sequoia.banner.terminated")
            } else if let error = engine.activeTab.lastError {
                statusBanner(
                    icon: error.isCertificateError ? "lock.slash.fill" : "wifi.exclamationmark",
                    iconColor: Color(hex: isDark ? "#F87171" : "#DC2626"),
                    message: error.message,
                    actionTitle: "Retry",
                    isProminent: false
                ) {
                    engine.retryFailedNavigation()
                }
                .accessibilityIdentifier("sequoia.banner.navigationError")
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
    }

    private func statusBanner(
        icon: String,
        iconColor: Color,
        message: String,
        actionTitle: String,
        isProminent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let radius = settings.cornerRadiusID
        let palette = settings.paletteID.tokens

        return HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(iconColor)

            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(2)

            Spacer(minLength: 8)

            Button(actionTitle, action: action)
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(
                    isProminent ? palette.accentForeground(isDark: isDark) : theme.textPrimary
                )
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    radius.innerShape.fill(
                        isProminent ? palette.accent(isDark: isDark) : theme.controlHoverFill.color
                    )
                )
                .overlay(
                    radius.innerShape.strokeBorder(
                        isProminent ? Color.clear : theme.controlBorder.color,
                        lineWidth: 1
                    )
                )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            radius.outerShape.fill(theme.dialogSurface.color)
        )
        .overlay(
            radius.outerShape.strokeBorder(theme.dialogBorder.color, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.12), radius: 10, y: 4)
    }

    private func storageFailureLabel(_ kind: DatabaseFailureKind) -> String {
        switch kind {
        case .confirmedCorruption: return "Database Corrupted"
        case .busyOrLocked: return "Database Locked"
        case .permissionOrReadOnly: return "Read-Only Storage"
        case .diskFullOrIO: return "Disk / I/O Error"
        case .migrationOrSchemaFailure: return "Schema Error"
        case .backupFailed: return "Backup Failed"
        case .unknown: return "Storage Unavailable"
        }
    }

    // MARK: - Actions

    private func handleNewTabAction() {
        switch settings.newTabMode {
        case .startPage:
            engine.openNewTab()
        case .commandBar:
            commandPaletteOpensInNewTab = true
            isSettingsPresented = false
            isDownloadsPresented = false
            isBookmarksPresented = false
            isMusicPresented = false
            isCommandPalettePresented = true
        }
    }

    private func openCommandPaletteInPlace() {
        commandPaletteOpensInNewTab = false
        isSettingsPresented = false
        isDownloadsPresented = false
        isBookmarksPresented = false
        isMusicPresented = false
        isCommandPalettePresented = true
    }

    private func openSettingsSheet() {
        isCommandPalettePresented = false
        isDownloadsPresented = false
        isBookmarksPresented = false
        isMusicPresented = false
        isSettingsPresented = true
    }

    private func openDownloadsPopover() {
        isCommandPalettePresented = false
        isSettingsPresented = false
        isBookmarksPresented = false
        isMusicPresented = false
        isDownloadsPresented.toggle()
    }

    private func toggleMusicPlayer() {
        isCommandPalettePresented = false
        isSettingsPresented = false
        isDownloadsPresented = false
        isBookmarksPresented = false
        if let onToggleMusic {
            onToggleMusic()
        } else {
            isMusicPresented.toggle()
        }
    }
}

public extension BrowserShellView where ExtraOverlay == EmptyView {
    init(
        engine: BrowserEngine,
        isCommandPalettePresented: Binding<Bool>,
        commandPaletteOpensInNewTab: Binding<Bool>,
        isSettingsPresented: Binding<Bool>,
        isDownloadsPresented: Binding<Bool> = .constant(false),
        isBookmarksPresented: Binding<Bool> = .constant(false),
        musicController: MusicController? = nil,
        isMusicPresented: Binding<Bool> = .constant(false),
        onToggleMusic: (() -> Void)? = nil,
        addressFocusRequestID: UUID,
        fixedClockDate: Date? = nil,
        onBookmarkCurrentTab: (() -> Void)? = nil
    ) {
        self.init(
            engine: engine,
            isCommandPalettePresented: isCommandPalettePresented,
            commandPaletteOpensInNewTab: commandPaletteOpensInNewTab,
            isSettingsPresented: isSettingsPresented,
            isDownloadsPresented: isDownloadsPresented,
            isBookmarksPresented: isBookmarksPresented,
            musicController: musicController,
            isMusicPresented: isMusicPresented,
            onToggleMusic: onToggleMusic,
            addressFocusRequestID: addressFocusRequestID,
            fixedClockDate: fixedClockDate,
            onBookmarkCurrentTab: onBookmarkCurrentTab,
            extraOverlay: { EmptyView() }
        )
    }
}
