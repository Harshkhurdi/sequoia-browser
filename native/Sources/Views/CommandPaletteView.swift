import SwiftUI

/// Spotlight Command Bar (`⌘K`).
/// Exact parity with `CommandPalette.tsx`: centered `560pt` frosted glass dialog with `11%` top offset,
/// fuzzy matching via `engine.searchCommands`, keyboard `↑`/`↓` wraparound, `Return` execute, `Escape` dismiss.
@MainActor
public struct CommandPaletteView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let engine: BrowserEngine
    public let isDark: Bool
    public let openInNewTab: Bool
    public let onDismiss: () -> Void
    public let onOpenSettings: () -> Void
    public let onNewTab: () -> Void
    public let onBookmarkCurrentTab: (() -> Void)?
    public let onToggleMusic: (() -> Void)?

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @State private var asyncResults: [CommandPaletteItem]? = nil
    @State private var asyncResultsTaskID: String? = nil
    @FocusState private var isInputFocused: Bool

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        openInNewTab: Bool,
        onDismiss: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onNewTab: @escaping () -> Void,
        onBookmarkCurrentTab: (() -> Void)? = nil,
        onToggleMusic: (() -> Void)? = nil
    ) {
        self.engine = engine
        self.isDark = isDark
        self.openInNewTab = openInNewTab
        self.onDismiss = onDismiss
        self.onOpenSettings = onOpenSettings
        self.onNewTab = onNewTab
        self.onBookmarkCurrentTab = onBookmarkCurrentTab
        self.onToggleMusic = onToggleMusic
    }

    private var settings: BrowserSettings { engine.settings }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var accentSoft: Color { palette.accentSoft(isDark: isDark) }

    /// Resolves displayed command results without ever returning stale async results from a prior taskID (A17).
    internal static func resolveDisplayedResults(
        currentTaskID: String,
        asyncTaskID: String?,
        asyncItems: [CommandPaletteItem]?,
        syncFallback: () -> [CommandPaletteItem]
    ) -> [CommandPaletteItem] {
        if let asyncItems, asyncTaskID == currentTaskID {
            return asyncItems
        }
        return syncFallback()
    }

    private var results: [CommandPaletteItem] {
        Self.resolveDisplayedResults(
            currentTaskID: searchTaskID,
            asyncTaskID: asyncResultsTaskID,
            asyncItems: asyncResults,
            syncFallback: {
                engine.searchCommands(query: query, openInNewTab: openInNewTab)
            }
        )
    }

    private var searchTaskID: String {
        "\(query)|\(openInNewTab)|\(engine.activeSpaceID.uuidString)|\(engine.activeTabID.uuidString)|\(engine.activeTab.isPrivate)|\(engine.activeVisibleTabs.count)|\(engine.bookmarksForActiveSpace.count)"
    }

    public var body: some View {
        GeometryReader { proxy in
            let topOffset = max(36, min(proxy.size.height * 0.11, 110))
            let dialogShape = RoundedRectangle(cornerRadius: radius.commandCornerRadius, style: .continuous)

            ZStack(alignment: .top) {
                // Click-to-dismiss dimmed backdrop
                theme.dialogBackdrop.color
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onDismiss()
                    }
                    .accessibilityHidden(true)

                // Centered 560pt Frosted Glass Dialog
                VStack(spacing: 0) {
                    searchHeader

                    Rectangle()
                        .fill(theme.subtleDivider.color)
                        .frame(height: 1)

                    resultsList

                    Rectangle()
                        .fill(theme.subtleDivider.color)
                        .frame(height: 1)

                    footerHints
                }
                .frame(maxWidth: 560)
                .background(
                    ZStack {
                        if reduceTransparency {
                            dialogShape.fill(theme.windowBackground)
                        } else {
                            dialogShape.fill(.ultraThinMaterial)
                            dialogShape.fill(theme.commandSurface.color)
                        }
                    }
                )
                .clipShape(dialogShape)
                .overlay(
                    dialogShape.strokeBorder(theme.dialogBorder.color, lineWidth: 1)
                )
                .shadow(
                    color: Color.black.opacity(isDark ? 0.62 : 0.26),
                    radius: 32,
                    y: 16
                )
                .padding(.horizontal, 16)
                .padding(.top, topOffset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            selectedIndex = 0
            isInputFocused = true
            asyncResults = nil
            asyncResultsTaskID = nil
        }
        .onChange(of: searchTaskID) { _, _ in
            // A17: Immediately invalidate any cached async results whenever query, tab, Space,
            // identity, or openInNewTab changes so Return never executes a stale item.
            asyncResults = nil
            asyncResultsTaskID = nil
            selectedIndex = 0
        }
        .task(id: searchTaskID) {
            let expectedTaskID = searchTaskID
            let currentQuery = query
            let fetched = await engine.searchCommandsAsync(query: currentQuery, openInNewTab: openInNewTab)
            guard !Task.isCancelled, expectedTaskID == searchTaskID else { return }
            asyncResults = fetched
            asyncResultsTaskID = expectedTaskID
            if selectedIndex >= fetched.count {
                selectedIndex = 0
            }
        }
        .onKeyPress(.downArrow) {
            moveSelection(delta: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(delta: -1)
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command Bar")
        .accessibilityIdentifier("sequoia.commandPalette")
    }

    // MARK: - Search Header

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(theme.textMuted)
                .accessibilityHidden(true)

            TextField(
                openInNewTab
                    ? "Open URL in new tab or switch to an open tab..."
                    : "Type a URL, search, or switch open tabs...",
                text: $query
            )
            .textFieldStyle(.plain)
            .font(.system(size: 14.5, weight: .regular))
            .foregroundStyle(theme.textPrimary)
            .focused($isInputFocused)
            .onSubmit {
                executeSelectedOrQuery()
            }
            .accessibilityLabel("Command Bar input")
            .accessibilityIdentifier("sequoia.commandPalette.input")

            Button(action: onDismiss) {
                Text("ESC")
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(theme.controlBorder.color, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help("Close Command Bar (Esc)")
            .accessibilityLabel("Close Command Bar")
            .accessibilityIdentifier("sequoia.commandPalette.close")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    // MARK: - Results List

    private var resultsList: some View {
        let currentResults = results
        return ScrollViewReader { scrollProxy in
            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    if currentResults.isEmpty {
                        Text("No matching tabs or commands")
                            .font(.system(size: 12.5))
                            .foregroundStyle(theme.textMuted)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else {
                        ForEach(Array(currentResults.enumerated()), id: \.element.id) { index, item in
                            resultRow(item: item, index: index, isSelected: index == clampedSelectedIndex(for: currentResults))
                                .id(item.id)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            }
            .frame(maxHeight: 320)
            .clipped()
            .padding(.vertical, 6)
            .onChange(of: selectedIndex) { _, newIndex in
                guard currentResults.indices.contains(newIndex) else { return }
                if reduceMotion {
                    scrollProxy.scrollTo(currentResults[newIndex].id)
                } else {
                    withAnimation(SequoiaMotion.snappy(reduceMotion: false)) {
                        scrollProxy.scrollTo(currentResults[newIndex].id)
                    }
                }
            }
        }
        .accessibilityIdentifier("sequoia.commandPalette.results")
    }

    private func resultRow(item: CommandPaletteItem, index: Int, isSelected: Bool) -> some View {
        Button {
            execute(item: item)
        } label: {
            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.045))
                            .frame(width: 24, height: 24)

                        iconForItem(item)
                    }

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(item.title)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text(item.subtitle)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 8)

                if let shortcutBadge = Self.shortcutBadgeText(for: item) {
                    Text(shortcutBadge)
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(theme.controlBorder.color, lineWidth: 1)
                        )
                } else {
                    Text(badgeText(for: item.kind))
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(theme.textMuted)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                radius.innerShape.fill(isSelected ? accentSoft : Color.clear)
            )
            .contentShape(radius.innerShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                selectedIndex = index
            }
        }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isSelected)
        .accessibilityLabel("\(item.title), \(badgeText(for: item.kind))")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    internal static func actionIconName(for actionID: CommandActionID?) -> String {
        switch actionID {
        case .toggleMusicPlayer:
            return "music.note"
        default:
            return "slider.horizontal.3"
        }
    }

    internal static func shortcutBadgeText(for item: CommandPaletteItem) -> String? {
        guard item.kind == .action, item.actionID == .toggleMusicPlayer else {
            return nil
        }
        return "⇧⌘M"
    }

    @ViewBuilder
    private func iconForItem(_ item: CommandPaletteItem) -> some View {
        switch item.kind {
        case .action:
            Image(systemName: Self.actionIconName(for: item.actionID))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.textSecondary)
        case .navigate:
            Image(systemName: "arrow.right")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.textSecondary)
        case .favorite:
            Image(systemName: "star")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.textSecondary)
        case .bookmark:
            Image(systemName: "bookmark")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.textSecondary)
        case .history:
            Image(systemName: "clock")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.textSecondary)
        case .openTab:
            if let tabID = item.tabID,
               let tab = engine.activeVisibleTabs.first(where: { $0.id == tabID })
            {
                TabGlyphView(
                    tab: tab,
                    logoID: settings.logoID,
                    paletteID: settings.paletteID,
                    isDark: isDark,
                    size: 13
                )
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(theme.textSecondary)
            }
        }
    }

    private func badgeText(for kind: CommandResultKind) -> String {
        switch kind {
        case .openTab: return "Switch Tab"
        case .favorite: return "Favorite"
        case .bookmark: return "Bookmark"
        case .history: return "History"
        case .action: return "Command"
        case .navigate: return openInNewTab ? "New Tab" : "Go"
        }
    }

    // MARK: - Footer

    private var footerHints: some View {
        HStack {
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Image(systemName: "return")
                        .font(.system(size: 10))
                    Text("Select")
                }
                Text("↑↓ Navigate")
            }
            .font(.system(size: 11))
            .foregroundStyle(theme.textMuted)

            Spacer()

            Text("⌘K")
                .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                .foregroundStyle(theme.textMuted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Selection & Execution Helpers

    private func clampedSelectedIndex(for items: [CommandPaletteItem]) -> Int {
        guard !items.isEmpty else { return 0 }
        return min(max(selectedIndex, 0), items.count - 1)
    }

    private func moveSelection(delta: Int) {
        let count = results.count
        guard count > 0 else {
            selectedIndex = 0
            return
        }
        selectedIndex = (clampedSelectedIndex(for: results) + delta + count) % count
    }

    private func executeSelectedOrQuery() {
        let currentResults = results
        if currentResults.indices.contains(clampedSelectedIndex(for: currentResults)), !currentResults.isEmpty {
            execute(item: currentResults[clampedSelectedIndex(for: currentResults)])
            return
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            engine.navigate(input: trimmed, inNewTab: openInNewTab)
            onDismiss()
        }
    }

    private func execute(item: CommandPaletteItem) {
        switch item.kind {
        case .openTab:
            if let tabID = item.tabID {
                engine.selectTab(id: tabID)
            }
            onDismiss()

        case .favorite, .bookmark, .history, .navigate:
            if let url = item.url {
                engine.navigate(input: url, inNewTab: openInNewTab)
            }
            onDismiss()

        case .action:
            onDismiss()
            if let actionID = item.actionID {
                performAction(actionID)
            }
        }
    }

    private func performAction(_ actionID: CommandActionID) {
        switch actionID {
        case .newTab:
            onNewTab()
        case .newPrivateTab:
            engine.openNewPrivateTab()
        case .toggleTheme:
            engine.toggleTheme()
        case .toggleSidebar:
            engine.toggleSidebarCollapsed()
        case .switchLayout:
            engine.cycleTabArchitecture()
        case .openSettings:
            onOpenSettings()
        case .reopenClosedTab:
            engine.reopenClosedTab()
        case .bookmarkCurrentTab:
            onBookmarkCurrentTab?()
        case .toggleMusicPlayer:
            onToggleMusic?()
        }
    }
}
