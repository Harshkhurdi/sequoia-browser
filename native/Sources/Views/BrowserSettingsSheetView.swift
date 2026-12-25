import SwiftUI

/// Frosted glass Settings sheet (`440pt` centered modal) housing the flagship "Move Tabs to Top"
/// feature alongside all visual customization & search settings from Requirements §2.2.
/// Faithful parity with `BrowserSettingsModal.tsx` and `ui-dark-settings-move-tabs.png`.
@MainActor
public struct BrowserSettingsSheetView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let engine: BrowserEngine
    public let isDark: Bool
    public let onDismiss: () -> Void

    @State private var customTemplateDraft: String = ""
    @State private var clearingScope = DataClearingScope()
    @State private var pendingClearSpaceTarget: (id: UUID, name: String)?
    @State private var isConfirmingClearSpace = false
    @State private var isConfirmingClearAll = false
    @State private var isClearingData = false
    @State private var lastClearResult: DataClearingResult?

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        onDismiss: @escaping () -> Void
    ) {
        self.engine = engine
        self.isDark = isDark
        self.onDismiss = onDismiss
    }

    private var settings: BrowserSettings { engine.settings }
    private var tabsOnTop: Bool { settings.isTabsOnTop }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var accentColor: Color { palette.accent(isDark: isDark) }
    private var accentSoft: Color { palette.accentSoft(isDark: isDark) }
    private var accentForeground: Color { palette.accentForeground(isDark: isDark) }

    public var body: some View {
        let dialogShape = RoundedRectangle(cornerRadius: radius.dialogCornerRadius, style: .continuous)

        ZStack {
            theme.dialogBackdrop.color
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    onDismiss()
                }
                .accessibilityHidden(true)

            VStack(spacing: 0) {
                header

                Rectangle()
                    .fill(theme.subtleDivider.color)
                    .frame(height: 1)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 16) {
                        moveTabsToTopCard

                        Rectangle()
                            .fill(theme.subtleDivider.color)
                            .frame(height: 1)

                        behaviorAndAppearanceSection

                        Rectangle()
                            .fill(theme.subtleDivider.color)
                            .frame(height: 1)

                        visualSystemSection

                        Rectangle()
                            .fill(theme.subtleDivider.color)
                            .frame(height: 1)

                        searchAndPrivacySection

                        Rectangle()
                            .fill(theme.subtleDivider.color)
                            .frame(height: 1)

                        videoPlaybackSection

                        Rectangle()
                            .fill(theme.subtleDivider.color)
                            .frame(height: 1)

                        spacesManagementSection

                        Rectangle()
                            .fill(theme.subtleDivider.color)
                            .frame(height: 1)

                        privacyAndStorageSection
                    }
                    .padding(20)
                }
                .frame(maxHeight: 540)

                Rectangle()
                    .fill(theme.subtleDivider.color)
                    .frame(height: 1)

                footer
            }
            .frame(maxWidth: 440)
            .background(
                ZStack {
                    if reduceTransparency {
                        dialogShape.fill(theme.windowBackground)
                    } else {
                        dialogShape.fill(.ultraThinMaterial)
                        dialogShape.fill(theme.dialogSurface.color)
                    }
                }
            )
            .clipShape(dialogShape)
            .overlay(
                dialogShape.strokeBorder(theme.dialogBorder.color, lineWidth: 1)
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.65 : 0.26),
                radius: 36,
                y: 18
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 24)
        }
        .onAppear {
            customTemplateDraft = settings.searchProvider.customTemplate ?? ""
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .alert(
            "Clear \(pendingClearSpaceTarget?.name ?? engine.activeSpace.name) Space Data?",
            isPresented: $isConfirmingClearSpace
        ) {
            Button("Cancel", role: .cancel) {
                pendingClearSpaceTarget = nil
            }
            Button("Clear Space Data", role: .destructive) {
                isClearingData = true
                let scopeSnapshot = clearingScope
                let target = pendingClearSpaceTarget
                pendingClearSpaceTarget = nil
                Task { @MainActor in
                    let result = await engine.clearCurrentSpaceData(
                        spaceID: target?.id,
                        scope: scopeSnapshot
                    )
                    isClearingData = false
                    lastClearResult = result
                }
            }
        } message: {
            Text(
                Self.buildClearConfirmationMessage(
                    scope: clearingScope,
                    forAllSpaces: false,
                    targetSpaceName: pendingClearSpaceTarget?.name ?? engine.activeSpace.name,
                    allSpaceNames: engine.spaces.map(\.name)
                )
            )
        }
        .alert(
            "Clear All Local Browsing Data?",
            isPresented: $isConfirmingClearAll
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Clear All Data", role: .destructive) {
                isClearingData = true
                let scopeSnapshot = clearingScope
                Task { @MainActor in
                    let result = await engine.clearAllBrowsingData(scope: scopeSnapshot)
                    isClearingData = false
                    lastClearResult = result
                }
            }
        } message: {
            Text(
                Self.buildClearConfirmationMessage(
                    scope: clearingScope,
                    forAllSpaces: true,
                    targetSpaceName: engine.activeSpace.name,
                    allSpaceNames: engine.spaces.map(\.name)
                )
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Browser Settings")
        .accessibilityIdentifier("sequoia.settingsSheet")
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Settings")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("Tabs, layout & appearance")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(theme.textSecondary)
            }

            Spacer()

            ChromeIconButton(
                systemName: "xmark",
                size: 24,
                iconSize: 12,
                isDark: isDark,
                helpText: "Close Settings (Esc)",
                accessibilityLabelText: "Close Settings",
                accessibilityID: "sequoia.settings.close",
                action: onDismiss
            )
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Flagship Feature: Move Tabs to Top Card

    private var moveTabsToTopCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Move Tabs to Top")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)

                    Text(
                        tabsOnTop
                            ? "Tabs are docked along the top bar. Switch off to return to the side."
                            : "Tabs are in the vertical sidebar. Switch on to move tabs to the top."
                    )
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                sequoiaToggleSwitch(
                    isOn: tabsOnTop,
                    label: "Move Tabs to Top",
                    accessibilityID: "sequoia.settings.moveTabsToggle"
                ) {
                    engine.toggleTabPosition()
                }
            }

            // 2-Column Side Bar vs Top Bar visual selector buttons
            HStack(spacing: 8) {
                layoutChoiceButton(
                    title: "Side Bar",
                    systemImage: "sidebar.left",
                    isSelected: !tabsOnTop,
                    accessibilityID: "sequoia.settings.layout.side"
                ) {
                    engine.setTabArchitecture(.verticalSidebar)
                }

                layoutChoiceButton(
                    title: "Top Bar",
                    systemImage: "menubar.rectangle",
                    isSelected: tabsOnTop,
                    accessibilityID: "sequoia.settings.layout.top"
                ) {
                    engine.setTabArchitecture(settings.preferredTopLayout.tabArchitecture)
                }
            }

            // Conditional Top Bar Style (Compact / Classic) when Tabs are on Top
            if tabsOnTop {
                Rectangle()
                    .fill(theme.subtleDivider.color)
                    .frame(height: 1)

                HStack {
                    Text("Top Bar Style")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(theme.textSecondary)

                    Spacer()

                    segmentedControl(
                        options: [
                            (PreferredTopLayout.compactTop, "Compact", nil),
                            (PreferredTopLayout.classicTop, "Classic", nil),
                        ],
                        selection: settings.tabArchitecture == .classicTop ? .classicTop : .compactTop,
                        accessibilityPrefix: "sequoia.settings.topStyle"
                    ) { chosen in
                        engine.setTabArchitecture(chosen.tabArchitecture)
                    }
                }
            }
        }
        .padding(14)
        .background(
            radius.outerShape.fill(
                isDark ? Color.white.opacity(0.035) : Color.black.opacity(0.025)
            )
        )
        .overlay(
            radius.outerShape.strokeBorder(
                isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.07),
                lineWidth: 1
            )
        )
    }

    private func layoutChoiceButton(
        title: String,
        systemImage: String,
        isSelected: Bool,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .opacity(0.85)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                Spacer()
            }
            .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(
                radius.innerShape.fill(isSelected ? accentSoft : Color.clear)
            )
            .overlay(
                radius.innerShape.strokeBorder(
                    isSelected
                        ? (isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.14))
                        : (isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.06)),
                    lineWidth: 1
                )
            )
            .contentShape(radius.innerShape)
        }
        .buttonStyle(.plain)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isSelected)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier(accessibilityID)
    }

    // MARK: - Behavior & Appearance Section

    private var behaviorAndAppearanceSection: some View {
        VStack(spacing: 12) {
            HStack {
                Text("New Tab Opens")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.textPrimary.opacity(0.9))

                Spacer()

                segmentedControl(
                    options: [
                        (NewTabMode.startPage, "Start Page", nil),
                        (NewTabMode.commandBar, "Command Bar", nil),
                    ],
                    selection: settings.newTabMode,
                    accessibilityPrefix: "sequoia.settings.newTabMode"
                ) { mode in
                    engine.updateSettings { $0.newTabMode = mode }
                }
            }

            HStack {
                Text("Appearance")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.textPrimary.opacity(0.9))

                Spacer()

                segmentedControl(
                    options: [
                        (ThemePreference.system, "System", "circle.lefthalf.filled"),
                        (ThemePreference.light, "Light", "sun.max"),
                        (ThemePreference.dark, "Dark", "moon"),
                    ],
                    selection: settings.theme,
                    accessibilityPrefix: "sequoia.settings.theme"
                ) { preference in
                    engine.updateSettings { $0.theme = preference }
                }
            }

            HStack {
                Text("Start Page Clock")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.textPrimary.opacity(0.9))

                Spacer()

                sequoiaToggleSwitch(
                    isOn: settings.showStartClock,
                    label: "Start Page Clock",
                    accessibilityID: "sequoia.settings.startClockToggle"
                ) {
                    engine.updateSettings { $0.showStartClock.toggle() }
                }
            }
        }
    }

    // MARK: - Visual System Controls (5 Palettes, 3 Vibrancies, 3 Radii, 4 Brand Marks)

    private var visualSystemSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Color Palette (all 5 curated palettes)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Color Palette")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.textPrimary.opacity(0.9))
                    Spacer()
                    Text(settings.paletteID.displayName)
                        .font(.system(size: 11))
                        .foregroundStyle(theme.textSecondary)
                }

                HStack(spacing: 10) {
                    ForEach(PaletteID.allCases) { paletteOption in
                        let isSelected = settings.paletteID == paletteOption
                        let optionTokens = paletteOption.tokens
                        Button {
                            engine.updateSettings { $0.paletteID = paletteOption }
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(optionTokens.swatchColor)
                                    .frame(width: 22, height: 22)
                                if isSelected {
                                    Circle()
                                        .strokeBorder(theme.textPrimary, lineWidth: 2)
                                        .frame(width: 28, height: 28)
                                }
                            }
                            .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                        .help(paletteOption.displayName)
                        .accessibilityLabel("\(paletteOption.displayName) palette")
                        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                        .accessibilityIdentifier("sequoia.settings.palette.\(paletteOption.rawValue)")
                    }
                    Spacer()
                }
            }

            // Glass Vibrancy
            HStack {
                Text("Glass Vibrancy")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.textPrimary.opacity(0.9))

                Spacer()

                segmentedControl(
                    options: VibrancyID.allCases.map { ($0, $0.displayName, nil) },
                    selection: settings.vibrancyID,
                    accessibilityPrefix: "sequoia.settings.vibrancy"
                ) { vibrancy in
                    engine.updateSettings { $0.vibrancyID = vibrancy }
                }
            }

            // Corner Precision
            HStack {
                Text("Corner Precision")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.textPrimary.opacity(0.9))

                Spacer()

                segmentedControl(
                    options: CornerRadiusID.allCases.map { ($0, $0.displayName, nil) },
                    selection: settings.cornerRadiusID,
                    accessibilityPrefix: "sequoia.settings.radius"
                ) { corner in
                    engine.updateSettings { $0.cornerRadiusID = corner }
                }
            }

            // Brand Icon (All 4 vector marks)
            VStack(alignment: .leading, spacing: 8) {
                Text("Brand Icon")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.textPrimary.opacity(0.9))

                HStack(spacing: 8) {
                    ForEach(BrandLogoID.allCases) { logo in
                        let isSelected = settings.logoID == logo
                        Button {
                            engine.updateSettings { $0.logoID = logo }
                        } label: {
                            VStack(spacing: 5) {
                                BrandLogoView(
                                    logoID: logo,
                                    paletteID: settings.paletteID,
                                    isDark: isDark,
                                    variant: .squircle,
                                    size: 28
                                )
                                Text(shortLogoLabel(for: logo))
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity)
                            .background(radius.innerShape.fill(isSelected ? accentSoft : Color.clear))
                            .overlay(
                                radius.innerShape.strokeBorder(
                                    isSelected ? theme.controlActiveBorder.color : theme.cardBorder.color,
                                    lineWidth: 1
                                )
                            )
                        }
                        .buttonStyle(.plain)
                        .help("\(logo.displayName) — \(logo.subtitle)")
                        .accessibilityLabel("\(logo.displayName) brand icon")
                        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                        .accessibilityIdentifier("sequoia.settings.logo.\(logo.rawValue)")
                    }
                }
            }
        }
    }

    private func shortLogoLabel(for logo: BrandLogoID) -> String {
        switch logo {
        case .prismSlash: return "Prism"
        case .kineticArc: return "Kinetic"
        case .veloMonolith: return "Velo"
        case .pureAperture: return "Aperture"
        }
    }

    // MARK: - Search Engine & Privacy Status

    private var searchAndPrivacySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Default Search")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.textPrimary.opacity(0.9))

                Spacer()

                Picker(
                    "Default Search Engine",
                    selection: Binding(
                        get: { settings.searchProvider.engine },
                        set: { newEngine in
                            engine.updateSettings { $0.searchProvider.engine = newEngine }
                        }
                    )
                ) {
                    ForEach(SearchEngineOption.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 150)
                .accessibilityIdentifier("sequoia.settings.searchEngine")
            }

            if settings.searchProvider.engine == .custom {
                let trimmedDraft = customTemplateDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                let isValid = engine.urlResolver.validateCustomSearchTemplate(trimmedDraft)
                VStack(alignment: .leading, spacing: 5) {
                    TextField("https://example.com/search?q={query}", text: $customTemplateDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5, design: .monospaced))
                        .onChange(of: customTemplateDraft) { _, newValue in
                            // A58: Persist custom search template ONLY when locally validated.
                            let candidate = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                            if engine.urlResolver.validateCustomSearchTemplate(candidate) {
                                engine.updateSettings { $0.searchProvider.customTemplate = candidate }
                            }
                        }
                        .accessibilityLabel("Custom HTTPS search template")

                    HStack(spacing: 5) {
                        Image(systemName: isValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(
                                isValid
                                    ? Color(hex: isDark ? "#34D399" : "#059669")
                                    : Color(hex: isDark ? "#FB923C" : "#EA580C")
                            )
                        Text(
                            isValid
                                ? "Valid HTTPS search template (saved)"
                                : "Requires an https:// URL containing {query} (unsaved until valid)"
                        )
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.textSecondary)
                    }
                }
            }

            // Content Blocker toggle with honest status & retry when unavailable
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text("Content Blocker")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.textPrimary.opacity(0.92))

                        Text(engine.contentBlockerStatus.summaryLabel)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(
                                engine.contentBlockerStatus.isUnavailable
                                    ? Color(hex: isDark ? "#F87171" : "#DC2626")
                                    : theme.textSecondary
                            )
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("sequoia.settings.contentBlockerStatus")

                        if let summary = engine.activeRuleSummary, engine.contentBlockerStatus.isActive {
                            Text(
                                summary.usingFallback
                                    ? "Ruleset v\(summary.version) · Built-in fallback"
                                    : (summary.compiledFromCache
                                        ? "Ruleset v\(summary.version) · Cached store"
                                        : "Ruleset v\(summary.version)")
                            )
                            .font(.system(size: 10, weight: .regular, design: .monospaced))
                            .foregroundStyle(theme.textMuted)
                        }
                    }

                    Spacer(minLength: 4)

                    sequoiaToggleSwitch(
                        isOn: engine.isContentBlockerEnabled,
                        label: "Content Blocker",
                        accessibilityID: "sequoia.settings.contentBlockerToggle"
                    ) {
                        engine.setContentBlockerEnabled(!engine.isContentBlockerEnabled)
                    }
                }

                if engine.contentBlockerStatus.isUnavailable {
                    Button {
                        engine.retryContentBlockerCompilation()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Retry Protection")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(accentForeground)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(radius.innerShape.fill(accentColor))
                        .contentShape(radius.innerShape)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Retry Content Blocker compilation")
                    .accessibilityIdentifier("sequoia.settings.contentBlockerRetry")
                }

                HStack(spacing: 6) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.textMuted)
                        .accessibilityHidden(true)

                    Text("Domain user scripts: Disabled by default for security.")
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("sequoia.settings.domainUserScriptsNote")
            }
            .padding(10)
            .background(radius.innerShape.fill(theme.cardFill.color))
            .overlay(radius.innerShape.strokeBorder(theme.cardBorder.color, lineWidth: 1))
        }
    }

    // MARK: - Video Playback Section (Phase 5.1 Automatic Floating Video)

    private var videoPlaybackSection: some View {
        let video = settings.floatingVideo
        let geometrySummary = "\(video.preferredCorner.displayName) · \(Int(round(video.preferredWidthPt))) pt"

        return VStack(alignment: .leading, spacing: 10) {
            Text("Video Playback")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.textPrimary.opacity(0.92))

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    Text("Automatically show floating video when switching tabs")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    sequoiaToggleSwitch(
                        isOn: video.autoShowOnTabSwitch,
                        label: "Automatically show floating video when switching tabs",
                        accessibilityID: "sequoia.settings.floatingVideo.autoShow"
                    ) {
                        engine.updateFloatingVideoSettings { $0.autoShowOnTabSwitch.toggle() }
                    }
                }

                Rectangle()
                    .fill(theme.subtleDivider.color)
                    .frame(height: 1)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Floating video website scope")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary.opacity(0.9))

                    segmentedControl(
                        options: FloatingVideoWebsiteScope.allCases.map { ($0, $0.displayName, nil) },
                        selection: video.websiteScope,
                        accessibilityPrefix: "sequoia.settings.floatingVideo.scope"
                    ) { chosenScope in
                        engine.updateFloatingVideoSettings { $0.websiteScope = chosenScope }
                    }
                    .accessibilityIdentifier("sequoia.settings.floatingVideo.scope")
                }

                Rectangle()
                    .fill(theme.subtleDivider.color)
                    .frame(height: 1)

                HStack(alignment: .center, spacing: 12) {
                    Text("Remember player size and position")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    sequoiaToggleSwitch(
                        isOn: video.rememberSizeAndPosition,
                        label: "Remember player size and position",
                        accessibilityID: "sequoia.settings.floatingVideo.rememberPosition"
                    ) {
                        engine.updateFloatingVideoSettings { $0.rememberSizeAndPosition.toggle() }
                    }
                }

                HStack(alignment: .center, spacing: 12) {
                    Text("Pause video when closing floating player")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    sequoiaToggleSwitch(
                        isOn: video.pauseOnClose,
                        label: "Pause video when closing floating player",
                        accessibilityID: "sequoia.settings.floatingVideo.pauseOnClose"
                    ) {
                        engine.updateFloatingVideoSettings { $0.pauseOnClose.toggle() }
                    }
                }

                Rectangle()
                    .fill(theme.subtleDivider.color)
                    .frame(height: 1)

                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Player Placement")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.textSecondary)
                        Text(geometrySummary)
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(theme.textMuted)
                            .accessibilityIdentifier("sequoia.settings.floatingVideo.summary")
                    }

                    Spacer(minLength: 4)

                    Button {
                        engine.resetFloatingVideoPositionAndSize()
                    } label: {
                        Text("Reset Floating Player Position & Size")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(radius.innerShape.fill(theme.controlFill.color))
                            .overlay(radius.innerShape.strokeBorder(theme.controlBorder.color, lineWidth: 1))
                            .contentShape(radius.innerShape)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reset Floating Player Position and Size")
                    .accessibilityIdentifier("sequoia.settings.floatingVideo.reset")
                }
            }
            .padding(10)
            .background(radius.innerShape.fill(theme.cardFill.color))
            .overlay(radius.innerShape.strokeBorder(theme.cardBorder.color, lineWidth: 1))

            Text("Automatic floating video stays disabled in Private Browsing by default. Only corner and size preferences are saved locally.")
                .font(.system(size: 10.5))
                .foregroundStyle(theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("sequoia.settings.floatingVideo.caption")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sequoia.settings.videoPlaybackSection")
    }

    // MARK: - Manage Spaces Section (Accessible in All Layouts)

    private var spacesManagementSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Manage Spaces")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.textPrimary.opacity(0.92))
                    Text("Create, rename, switch, or safely delete isolated Spaces.")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.textSecondary)
                }
                Spacer(minLength: 4)
            }

            SpaceManagementContentView(
                engine: engine,
                isDark: isDark,
                compactEmbedded: true
            )
            .padding(10)
            .background(radius.innerShape.fill(theme.cardFill.color))
            .overlay(radius.innerShape.strokeBorder(theme.cardBorder.color, lineWidth: 1))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sequoia.settings.spacesSection")
    }

    // MARK: - Privacy & Storage Section (A04 / A05 Scoped Data Clearing)

    private var privacyAndStorageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Privacy & Storage")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.textPrimary.opacity(0.92))

            Text("Choose which local data categories to clear. Downloaded files on disk are never deleted.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 7) {
                scopeToggleRow(
                    title: "Browsing History",
                    isOn: $clearingScope.clearHistory,
                    accessibilityID: "sequoia.settings.scope.history"
                )
                scopeToggleRow(
                    title: "Cookies & Site Data",
                    isOn: $clearingScope.clearSiteData,
                    accessibilityID: "sequoia.settings.scope.siteData"
                )
                scopeToggleRow(
                    title: "Download Records",
                    isOn: $clearingScope.clearDownloads,
                    accessibilityID: "sequoia.settings.scope.downloads"
                )
                scopeToggleRow(
                    title: "Bookmarks & Start Page Favorites",
                    isOn: $clearingScope.clearBookmarksAndFavorites,
                    accessibilityID: "sequoia.settings.scope.bookmarks"
                )
                scopeToggleRow(
                    title: "Site Protection Exceptions",
                    isOn: $clearingScope.clearSiteExceptions,
                    accessibilityID: "sequoia.settings.scope.siteExceptions"
                )
                VStack(alignment: .leading, spacing: 3) {
                    scopeToggleRow(
                        title: "Open/Saved Tabs & Local Pins",
                        isOn: $clearingScope.clearSavedTabsAndPins,
                        accessibilityID: "sequoia.settings.scope.tabsAndPins"
                    )
                    if clearingScope.clearSavedTabsAndPins {
                        Text("Clear All also removes shared cross-Space pins")
                            .font(.system(size: 10))
                            .foregroundStyle(theme.textMuted)
                            .accessibilityIdentifier("sequoia.settings.scope.tabsAndPinsHint")
                    }
                }
            }
            .padding(10)
            .background(radius.innerShape.fill(theme.cardFill.color))
            .overlay(radius.innerShape.strokeBorder(theme.cardBorder.color, lineWidth: 1))

            HStack(spacing: 8) {
                Button {
                    lastClearResult = nil
                    // A71: Lock the confirmed Space target before presenting the alert so switching
                    // Spaces while the dialog or async drain is pending can never change the target.
                    pendingClearSpaceTarget = (id: engine.activeSpaceID, name: engine.activeSpace.name)
                    isConfirmingClearSpace = true
                } label: {
                    Text("Clear \(engine.activeSpace.name) Data…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(radius.innerShape.fill(theme.controlFill.color))
                        .overlay(radius.innerShape.strokeBorder(theme.controlBorder.color, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isClearingData || clearingScope.isEmpty)
                .opacity((isClearingData || clearingScope.isEmpty) ? 0.45 : 1.0)
                .accessibilityIdentifier("sequoia.settings.clearSpaceData")

                Button {
                    lastClearResult = nil
                    isConfirmingClearAll = true
                } label: {
                    Text("Clear All Local Data…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color(hex: isDark ? "#F87171" : "#DC2626"))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            radius.innerShape.fill(
                                Color(hex: isDark ? "#F87171" : "#DC2626").opacity(isDark ? 0.12 : 0.08)
                            )
                        )
                        .overlay(
                            radius.innerShape.strokeBorder(
                                Color(hex: isDark ? "#F87171" : "#DC2626").opacity(0.24),
                                lineWidth: 1
                            )
                        )
                }
                .buttonStyle(.plain)
                .disabled(isClearingData || clearingScope.isEmpty)
                .opacity((isClearingData || clearingScope.isEmpty) ? 0.45 : 1.0)
                .accessibilityIdentifier("sequoia.settings.clearAllData")
            }

            if let lastClearResult {
                Text(lastClearResult.summaryMessage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(clearOutcomeColor(for: lastClearResult.outcome))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("sequoia.settings.clearNotice")
            }
        }
    }

    private func scopeToggleRow(
        title: String,
        isOn: Binding<Bool>,
        accessibilityID: String
    ) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(theme.textPrimary.opacity(0.9))
            Spacer()
            sequoiaToggleSwitch(
                isOn: isOn.wrappedValue,
                label: title,
                accessibilityID: accessibilityID
            ) {
                isOn.wrappedValue.toggle()
            }
        }
    }

    internal static func buildClearConfirmationMessage(
        scope: DataClearingScope,
        forAllSpaces: Bool,
        targetSpaceName: String,
        allSpaceNames: [String]
    ) -> String {
        let categories = scope.selectedCategoryNames(forAllSpaces: forAllSpaces).joined(separator: ", ")
        var sentences: [String] = []

        if forAllSpaces {
            let spaceList = allSpaceNames.isEmpty ? "all normal Spaces" : allSpaceNames.joined(separator: ", ")
            sentences.append("This removes \(categories) across ALL normal Spaces (\(spaceList)).")
            if scope.clearSavedTabsAndPins {
                sentences.append("Shared cross-Space pins across all Spaces will also be deleted.")
            }
        } else {
            sentences.append("This removes \(categories) for ONLY the \"\(targetSpaceName)\" Space.")
            sentences.append("Other Spaces and shared cross-Space pins remain untouched.")
        }

        if scope.closesOpenTabs {
            sentences.append("Open and saved tabs in the target Space(s) will be closed and replaced with Start Page.")
        } else if scope.unloadsLiveWebViewsWhilePreservingTabs {
            sentences.append("Live web views will be unloaded to clear site data while preserving your open/saved tabs and pins (tabs reload cleanly when revisited).")
        }

        sentences.append("Your downloaded files on disk will not be deleted.")
        return sentences.joined(separator: " ")
    }

    private func clearOutcomeColor(for outcome: DataClearingOutcome) -> Color {
        switch outcome {
        case .completeSuccess:
            return Color(hex: isDark ? "#34D399" : "#059669")
        case .partialSuccess:
            return Color(hex: isDark ? "#FB923C" : "#D97706")
        case .failed:
            return Color(hex: isDark ? "#F87171" : "#DC2626")
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            Text("All open tabs stay preserved when switching layout")
                .font(.system(size: 11))
                .foregroundStyle(theme.textMuted)
            Spacer()
            Text("⌘,")
                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                .foregroundStyle(theme.textMuted)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: - Custom Sequoia Controls

    private func sequoiaToggleSwitch(
        isOn: Bool,
        label: String,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? accentColor : theme.switchOffTrackFill.color)
                    .frame(width: 40, height: 22)

                Circle()
                    .fill(isOn ? accentForeground : theme.switchOffThumb)
                    .frame(width: 16, height: 16)
                    .shadow(color: Color.black.opacity(0.18), radius: 1.5, y: 0.5)
                    .offset(x: isOn ? 21 : 3)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isOn)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(accessibilityID)
    }

    private func segmentedControl<T: Hashable>(
        options: [(value: T, label: String, icon: String?)],
        selection: T,
        accessibilityPrefix: String,
        onSelect: @escaping (T) -> Void
    ) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = option.value == selection
                Button {
                    onSelect(option.value)
                } label: {
                    HStack(spacing: 4) {
                        if let icon = option.icon {
                            Image(systemName: icon)
                                .font(.system(size: 10, weight: .medium))
                        }
                        Text(option.label)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? theme.segmentedSelectedFill.color : Color.clear)
                    )
                    .shadow(
                        color: isSelected && !isDark ? Color.black.opacity(0.06) : Color.clear,
                        radius: 1.5,
                        y: 0.5
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("\(accessibilityPrefix).\(option.label.lowercased().replacingOccurrences(of: " ", with: "-"))")
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(theme.segmentedTrackFill.color)
        )
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: selection)
    }
}
