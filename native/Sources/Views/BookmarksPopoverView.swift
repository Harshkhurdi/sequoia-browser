import Foundation
import SwiftUI

/// Frosted `360pt` Bookmarks & Recent History panel scoped to the active normal Space.
/// Clearly disables persistence browsing inside Private Browsing.
@MainActor
public struct BookmarksPopoverView: View {
    public enum LibraryTab: String, CaseIterable, Sendable {
        case bookmarks = "Bookmarks"
        case history = "History"
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let engine: BrowserEngine
    public let isDark: Bool
    public let onDismiss: () -> Void

    @State private var selectedTab: LibraryTab = .bookmarks
    @State private var hoveredRowKey: String?

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        initialTab: LibraryTab = .bookmarks,
        onDismiss: @escaping () -> Void
    ) {
        self.engine = engine
        self.isDark = isDark
        self._selectedTab = State(initialValue: initialTab)
        self.onDismiss = onDismiss
    }

    private var settings: BrowserSettings { engine.settings }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var isPrivate: Bool { engine.activeTab.isPrivate }

    public var body: some View {
        let dialogShape = RoundedRectangle(cornerRadius: radius.dialogCornerRadius, style: .continuous)

        ZStack(alignment: .topTrailing) {
            theme.dialogBackdrop.color.opacity(0.35)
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

                if isPrivate {
                    privateDisabledState
                } else {
                    if selectedTab == .bookmarks {
                        bookmarksContent
                    } else {
                        historyContent
                    }
                }
            }
            .frame(width: 360)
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
                color: Color.black.opacity(isDark ? 0.56 : 0.22),
                radius: 28,
                y: 14
            )
            .padding(.top, 52)
            .padding(.trailing, 16)
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bookmarks and History")
        .accessibilityIdentifier("sequoia.bookmarksPopover")
    }

    // MARK: - Header & Segmented Switcher

    private var header: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bookmarks & History")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text(isPrivate ? "Private Session" : "\(engine.activeSpace.name) Space")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(
                            isPrivate
                                ? Color(hex: isDark ? "#C084FC" : "#7E22CE")
                                : theme.textSecondary
                        )
                }

                Spacer()

                ChromeIconButton(
                    systemName: "xmark",
                    size: 24,
                    iconSize: 11.5,
                    isDark: isDark,
                    helpText: "Close (Esc)",
                    accessibilityLabelText: "Close Bookmarks and History",
                    accessibilityID: "sequoia.bookmarks.close",
                    action: onDismiss
                )
            }

            if !isPrivate {
                HStack(spacing: 2) {
                    ForEach(LibraryTab.allCases, id: \.self) { tab in
                        let isSelected = selectedTab == tab
                        Button {
                            selectedTab = tab
                        } label: {
                            Text(tab.rawValue)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(isSelected ? theme.textPrimary : theme.textSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isSelected ? theme.segmentedSelectedFill.color : Color.clear)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                        .accessibilityIdentifier("sequoia.bookmarks.tab.\(tab.rawValue.lowercased())")
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(theme.segmentedTrackFill.color)
                )
                .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: selectedTab)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Private Browsing Disabled State

    private var privateDisabledState: some View {
        VStack(spacing: 8) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(Color(hex: isDark ? "#C084FC" : "#7E22CE"))

            Text("History and bookmarks are disabled in Private Browsing")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.textPrimary)
                .multilineTextAlignment(.center)

            Text("Private tabs use an isolated non-persistent session and never read or save Space bookmarks or history.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textMuted)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("sequoia.bookmarks.privateDisabled")
    }

    // MARK: - Bookmarks Tab

    private var bookmarksContent: some View {
        VStack(spacing: 0) {
            if !engine.activeTab.isStartPage && !engine.activeTab.isPrivate {
                Button {
                    engine.toggleBookmarkForCurrentTab()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: engine.isCurrentTabBookmarked ? "star.fill" : "star")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(
                                engine.isCurrentTabBookmarked
                                    ? palette.accent(isDark: isDark)
                                    : theme.textSecondary
                            )
                        Text(engine.isCurrentTabBookmarked ? "Remove Bookmark" : "Bookmark This Page")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text("⌘D")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(theme.textMuted)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(radius.innerShape.fill(theme.controlFill.color))
                    .overlay(radius.innerShape.strokeBorder(theme.controlBorder.color, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)
                .accessibilityIdentifier("sequoia.bookmarks.toggleCurrent")
            }

            if engine.bookmarksForActiveSpace.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bookmark")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(theme.textMuted)
                    Text("No bookmarks in \(engine.activeSpace.name)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                    Text("Press ⌘D on any page to save a bookmark to this Space.")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.textMuted)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("sequoia.bookmarks.empty")
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(engine.bookmarksForActiveSpace, id: \.url) { bookmark in
                            let rowKey = "bm-\(bookmark.url)"
                            let isHovered = hoveredRowKey == rowKey
                            HStack(spacing: 8) {
                                Button {
                                    engine.navigate(input: bookmark.url)
                                    onDismiss()
                                } label: {
                                    HStack(spacing: 9) {
                                        Image(systemName: "bookmark.fill")
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.accent(isDark: isDark))
                                            .frame(width: 20, height: 20)
                                            .background(
                                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                    .fill(theme.controlFill.color)
                                            )

                                        VStack(alignment: .leading, spacing: 1.5) {
                                            Text(bookmark.title)
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(theme.textPrimary)
                                                .lineLimit(1)
                                            Text(bookmark.url)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(theme.textSecondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if let bookmarkID = bookmark.id {
                                    Button {
                                        engine.removeBookmark(id: bookmarkID)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(theme.textMuted)
                                            .frame(width: 20, height: 20)
                                    }
                                    .buttonStyle(.plain)
                                    .opacity(isHovered ? 1.0 : 0.45)
                                    .help("Delete bookmark")
                                    .accessibilityLabel("Delete bookmark \(bookmark.title)")
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                radius.innerShape.fill(isHovered ? theme.controlFill.color : Color.clear)
                            )
                            .onHover { hovering in
                                hoveredRowKey = hovering ? rowKey : nil
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 320)
                .clipped()
                .padding(.vertical, 4)
                .accessibilityIdentifier("sequoia.bookmarks.list")
            }
        }
    }

    // MARK: - History Tab

    private var historyContent: some View {
        Group {
            if engine.recentHistoryForActiveSpace.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.system(size: 20, weight: .light))
                        .foregroundStyle(theme.textMuted)
                    Text("No recent history in \(engine.activeSpace.name)")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                    Text("Visited pages in this Space will appear here locally.")
                        .font(.system(size: 11))
                        .foregroundStyle(theme.textMuted)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("sequoia.history.empty")
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 2) {
                        ForEach(engine.recentHistoryForActiveSpace, id: \.url) { entry in
                            let rowKey = "hist-\(entry.url)"
                            let isHovered = hoveredRowKey == rowKey
                            Button {
                                engine.navigate(input: entry.url)
                                onDismiss()
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 11))
                                        .foregroundStyle(theme.textSecondary)
                                        .frame(width: 20, height: 20)
                                        .background(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(theme.controlFill.color)
                                        )

                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(entry.title)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(theme.textPrimary)
                                            .lineLimit(1)
                                        Text(entry.url)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(theme.textSecondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer(minLength: 4)

                                    Text(relativeTimeString(for: entry.lastVisitedAt))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(theme.textMuted)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    radius.innerShape.fill(isHovered ? theme.controlFill.color : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                hoveredRowKey = hovering ? rowKey : nil
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 320)
                .clipped()
                .padding(.vertical, 4)
                .accessibilityIdentifier("sequoia.history.list")
            }
        }
    }

    private func relativeTimeString(for date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
