import SwiftUI

/// Native Sequoia Browser Start Page.
/// Exact visual parity with `StartPageView.tsx`, `ui-dark-vertical-sidebar.png`, and `ui-light-mode.png`.
/// Provides 6 editable per-Space favorite slots with zero demo ads, feeds, or hardcoded destinations.
@MainActor
public struct StartPageView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let engine: BrowserEngine
    public let isDark: Bool
    public let availableWidth: CGFloat
    /// Optional fixed date injected by deterministic visual snapshot tests (e.g. `17:22`).
    public let fixedClockDate: Date?
    public let isOverlayPresented: Bool
    public let onOpenCommandBar: () -> Void

    @State private var inputValue: String = ""
    @FocusState private var isSearchFocused: Bool
    @State private var hoveredSlotIndex: Int?
    @State private var editingSlot: FavoriteSlot?
    @State private var draftFavTitle: String = ""
    @State private var draftFavURL: String = ""
    @State private var draftFavError: String?

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        availableWidth: CGFloat = 960,
        fixedClockDate: Date? = nil,
        isOverlayPresented: Bool = false,
        onOpenCommandBar: @escaping () -> Void
    ) {
        self.engine = engine
        self.isDark = isDark
        self.availableWidth = availableWidth
        self.fixedClockDate = fixedClockDate
        self.isOverlayPresented = isOverlayPresented
        self.onOpenCommandBar = onOpenCommandBar
    }

    private var settings: BrowserSettings { engine.settings }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var accentColor: Color { palette.accent(isDark: isDark) }
    private var accentForeground: Color { palette.accentForeground(isDark: isDark) }
    private var isPrivate: Bool { engine.activeTab.isPrivate }

    private var favoriteColumnCount: Int {
        availableWidth < 540 ? 3 : 6
    }

    public var body: some View {
        ZStack {
            // Vibrancy applies to Start Page (never double-stacked over opaque live WKWebView pages).
            VibrancyBackdropView(
                vibrancyID: settings.vibrancyID,
                role: .startPage,
                isDark: isDark
            )

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    Spacer(minLength: 28)

                    VStack(spacing: 0) {
                        headerBrandAndClock
                            .padding(.bottom, 32)

                        searchInputBar

                        if !isPrivate {
                            favoritesGrid
                                .padding(.top, 36)
                        } else {
                            privateModeNote
                                .padding(.top, 28)
                        }
                    }
                    .frame(maxWidth: 600)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 32)

                    Spacer(minLength: 28)
                }
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical, alignment: .center)
            }
        }
        .onAppear {
            scheduleInitialSearchFocusIfEligible()
        }
        .onChange(of: engine.activeTabID) { _, _ in
            // A16: Reset transient Start Page drafts and popovers across tab/identity switches.
            inputValue = ""
            editingSlot = nil
            draftFavError = nil
            scheduleInitialSearchFocusIfEligible()
        }
        .onChange(of: engine.activeSpaceID) { _, _ in
            inputValue = ""
            editingSlot = nil
            draftFavError = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isPrivate ? "Private Start Page" : "Start Page")
        .accessibilityIdentifier("sequoia.startPage")
    }

    private func scheduleInitialSearchFocusIfEligible() {
        guard !isOverlayPresented && engine.activeTab.isStartPage else { return }
        DispatchQueue.main.async {
            if !isOverlayPresented && engine.activeTab.isStartPage && !isSearchFocused {
                isSearchFocused = true
            }
        }
    }

    // MARK: - Brand Squircle & Optional 36pt Light Clock

    private var headerBrandAndClock: some View {
        VStack(spacing: 12) {
            BrandLogoView(
                logoID: settings.logoID,
                paletteID: settings.paletteID,
                isDark: isDark,
                variant: .squircle,
                size: 52
            )
            .shadow(
                color: Color.black.opacity(isDark ? 0.34 : 0.16),
                radius: 14,
                y: 8
            )
            .accessibilityLabel(settings.logoID.displayName)

            if settings.showStartClock {
                if let fixedClockDate {
                    clockBlock(for: fixedClockDate)
                } else {
                    TimelineView(.periodic(from: .now, by: 30)) { timeline in
                        clockBlock(for: timeline.date)
                    }
                }
            } else {
                Text(isPrivate ? "Private Browsing · \(settings.logoID.displayName)" : settings.logoID.displayName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isPrivate ? Color(hex: isDark ? "#C084FC" : "#7E22CE") : theme.textSecondary)
            }
        }
    }

    private func clockBlock(for date: Date) -> some View {
        VStack(spacing: 6) {
            Text(formatted24HourTime(from: date))
                .font(.system(size: 36, weight: .light, design: .default))
                .monospacedDigit()
                .tracking(-1.0)
                .foregroundStyle(theme.textPrimary)
                .accessibilityIdentifier("sequoia.startPage.clock")

            Text(greetingSubtitle(for: date))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isPrivate ? Color(hex: isDark ? "#C084FC" : "#7E22CE") : theme.textSecondary)
        }
    }

    private func formatted24HourTime(from date: Date) -> String {
        let components = Calendar.current.dateComponents([.hour, .minute], from: date)
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        return String(format: "%02d:%02d", hour, minute)
    }

    private func greetingSubtitle(for date: Date) -> String {
        if isPrivate {
            return "Private Session · Ephemeral storage"
        }
        let hour = Calendar.current.component(.hour, from: date)
        let greeting: String
        if hour < 12 {
            greeting = "Good morning"
        } else if hour < 18 {
            greeting = "Good afternoon"
        } else {
            greeting = "Good evening"
        }
        return "\(greeting) · \(settings.logoID.displayName)"
    }

    // MARK: - Centered Glass URL / Search Input

    private var searchInputBar: some View {
        let trimmed = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let shape = RoundedRectangle(cornerRadius: radius.startInputCornerRadius, style: .continuous)

        let fillColor: Color = isDark
            ? Color.white.opacity(isSearchFocused ? 0.09 : 0.055)
            : Color.white.opacity(isSearchFocused ? 0.95 : 0.75)

        let strokeColor: Color = isDark
            ? Color.white.opacity(isSearchFocused ? 0.22 : 0.10)
            : Color.black.opacity(isSearchFocused ? 0.20 : 0.08)

        return HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(isSearchFocused ? theme.textPrimary : theme.textMuted)
                .accessibilityHidden(true)

            TextField("Search or enter website name", text: $inputValue)
                .textFieldStyle(.plain)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(theme.textPrimary)
                .focused($isSearchFocused)
                .onSubmit {
                    submitSearch()
                }
                .accessibilityLabel("Start page search or URL input")
                .accessibilityIdentifier("sequoia.startPage.searchField")

            if !trimmed.isEmpty {
                Button(action: submitSearch) {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(accentForeground)
                        .frame(width: 28, height: 28)
                        .background(radius.innerShape.fill(accentColor))
                }
                .buttonStyle(.plain)
                .help("Go to URL or search")
                .accessibilityLabel("Go to URL or search")
                .accessibilityIdentifier("sequoia.startPage.submit")
            } else {
                Button(action: onOpenCommandBar) {
                    Text("⌘K")
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            radius.innerShape.fill(
                                isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.035)
                            )
                        )
                        .overlay(
                            radius.innerShape.strokeBorder(
                                isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.08),
                                lineWidth: 1
                            )
                        )
                }
                .buttonStyle(.plain)
                .help("Open Command Bar (⌘K)")
                .accessibilityLabel("Open Command Bar")
                .accessibilityIdentifier("sequoia.startPage.commandTrigger")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(shape.fill(fillColor))
        .overlay(shape.strokeBorder(strokeColor, lineWidth: 1))
        .shadow(
            color: Color.black.opacity(isDark ? 0.34 : 0.06),
            radius: isDark ? 18 : 14,
            y: isDark ? 10 : 6
        )
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isSearchFocused)
    }

    private func submitSearch() {
        let trimmed = inputValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        engine.navigate(input: trimmed)
        inputValue = ""
    }

    // MARK: - 6 Editable Minimalist Favorite Slots

    private var favoritesGrid: some View {
        let slots = Array(engine.activeSpaceFavorites.prefix(6))
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: 12),
            count: favoriteColumnCount
        )

        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(slots) { slot in
                favoriteTile(slot)
            }
        }
        .onAppear {
            if !isOverlayPresented && engine.activeTab.isStartPage {
                isSearchFocused = true
            }
        }
        .onChange(of: engine.activeTabID) { _, _ in
            // A16: Reset transient Start Page drafts and popovers across tab/identity switches.
            inputValue = ""
            editingSlot = nil
            draftFavError = nil
            if !isOverlayPresented && engine.activeTab.isStartPage {
                isSearchFocused = true
            }
        }
        .onChange(of: engine.activeSpaceID) { _, _ in
            inputValue = ""
            editingSlot = nil
            draftFavError = nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pinned favorites")
        .accessibilityIdentifier("sequoia.startPage.favoritesGrid")
    }

    private func favoriteTile(_ slot: FavoriteSlot) -> some View {
        let isHovered = hoveredSlotIndex == slot.slotIndex
        let isPopoverPresented = Binding<Bool>(
            get: { editingSlot?.slotIndex == slot.slotIndex },
            set: { presented in
                if !presented {
                    editingSlot = nil
                    draftFavError = nil
                }
            }
        )

        return Button {
            if let url = slot.url, !slot.isEmpty {
                engine.navigate(input: url)
            } else {
                beginEditing(slot)
            }
        } label: {
            VStack(spacing: 8) {
                ZStack {
                    radius.innerShape
                        .fill(
                            isHovered
                                ? (isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.07))
                                : (isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.04))
                        )
                        .frame(width: 36, height: 36)

                    if slot.isEmpty {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(theme.textMuted)
                    } else {
                        favoriteMonogramOrGlyph(for: slot)
                    }
                }

                Text(slot.isEmpty ? "Add" : slot.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(slot.isEmpty ? theme.textMuted : theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)
            .background(
                radius.outerShape.fill(
                    isHovered ? theme.cardHoverFill.color : theme.cardFill.color
                )
            )
            .overlay(
                radius.outerShape.strokeBorder(
                    isHovered ? theme.cardHoverBorder.color : theme.cardBorder.color,
                    lineWidth: 1
                )
            )
            .offset(y: (isHovered && !reduceMotion) ? -2 : 0)
            .contentShape(radius.outerShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredSlotIndex = hovering ? slot.slotIndex : nil
        }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
        .contextMenu {
            Button(slot.isEmpty ? "Add Favorite…" : "Edit Favorite…") {
                beginEditing(slot)
            }
            if !slot.isEmpty {
                Divider()
                Button("Clear Slot", role: .destructive) {
                    engine.clearFavoriteSlot(spaceID: slot.spaceID, slotIndex: slot.slotIndex)
                }
            }
        }
        .popover(isPresented: isPopoverPresented, arrowEdge: .bottom) {
            favoriteEditorPopover(for: slot)
        }
        .help(slot.isEmpty ? "Add favorite shortcut" : "\(slot.title) — \(slot.url ?? "")")
        .accessibilityLabel(slot.isEmpty ? "Empty favorite slot \(slot.slotIndex + 1)" : "Open favorite \(slot.title)")
        .accessibilityIdentifier("sequoia.startPage.favorite.\(slot.slotIndex)")
    }

    @ViewBuilder
    private func favoriteMonogramOrGlyph(for slot: FavoriteSlot) -> some View {
        let initial = slot.title.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() }
        if let initial, !initial.isEmpty {
            Text(initial)
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .foregroundStyle(favoriteTintColor(for: slot.slotIndex))
        } else {
            Image(systemName: "globe")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.textSecondary)
        }
    }

    private func favoriteTintColor(for slotIndex: Int) -> Color {
        let darkPalette = ["#FB923C", "#E4E4E7", "#818CF8", "#34D399", "#38BDF8", "#A1A1AA"]
        let lightPalette = ["#EA580C", "#3F3F46", "#4F46E5", "#059669", "#0284C7", "#52525B"]
        let colors = isDark ? darkPalette : lightPalette
        return Color(hex: colors[slotIndex % colors.count])
    }

    private func beginEditing(_ slot: FavoriteSlot) {
        draftFavTitle = slot.title
        draftFavURL = slot.url ?? ""
        draftFavError = nil
        editingSlot = slot
    }

    private func favoriteEditorPopover(for slot: FavoriteSlot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(slot.isEmpty ? "Add Favorite" : "Edit Favorite")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(theme.textPrimary)

            VStack(alignment: .leading, spacing: 4) {
                Text("Title")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.textSecondary)
                TextField("e.g. Swift Docs", text: $draftFavTitle)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("URL (HTTPS or HTTP)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.textSecondary)
                TextField("https://example.org", text: $draftFavURL)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit {
                        saveEditedFavorite(slot)
                    }
            }

            if let draftFavError {
                Text(draftFavError)
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: isDark ? "#FB923C" : "#DC2626"))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if !slot.isEmpty {
                    Button("Clear", role: .destructive) {
                        engine.clearFavoriteSlot(spaceID: slot.spaceID, slotIndex: slot.slotIndex)
                        editingSlot = nil
                    }
                    .controlSize(.small)
                }

                Spacer()

                Button("Cancel") {
                    editingSlot = nil
                }
                .controlSize(.small)

                Button("Save") {
                    saveEditedFavorite(slot)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    private func saveEditedFavorite(_ slot: FavoriteSlot) {
        let trimmedURL = draftFavURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedURL.isEmpty {
            engine.clearFavoriteSlot(spaceID: slot.spaceID, slotIndex: slot.slotIndex)
            editingSlot = nil
            return
        }

        let resolution = engine.urlResolver.resolve(trimmedURL, searchConfig: engine.settings.searchProvider)
        switch resolution {
        case .navigate(let validatedURL):
            engine.updateFavoriteSlot(
                spaceID: slot.spaceID,
                slotIndex: slot.slotIndex,
                title: draftFavTitle,
                url: validatedURL.absoluteString
            )
            editingSlot = nil
        case .rejected(let reason):
            draftFavError = reason.userMessage
        case .startPage, .search:
            draftFavError = "Enter a valid website address (for example, example.org or https://example.org)."
        }
    }

    private var privateModeNote: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: isDark ? "#C084FC" : "#7E22CE"))
            Text("Private tabs use an isolated non-persistent WebKit store. History, cookies, and closed tabs are not saved.")
                .font(.system(size: 11.5))
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(radius.outerShape.fill(theme.cardFill.color))
        .overlay(radius.outerShape.strokeBorder(theme.cardBorder.color, lineWidth: 1))
    }
}
