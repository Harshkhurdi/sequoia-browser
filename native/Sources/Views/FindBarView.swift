import SwiftUI

/// Compact floating frosted Sequoia Find-in-Page bar (`⌘F`).
///
/// Positioned cleanly at the top-right of the viewport (never overlapping chrome).
/// Strictly honors `FindInPageState.matchFound: Bool?` from public `WKFindResult.matchFound`:
/// displays `"Found"`, `"No match"`, or empty — never fabricates a match count.
@MainActor
public struct FindBarView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let engine: BrowserEngine
    public let isDark: Bool

    @State private var draftQuery: String
    @FocusState private var isFieldFocused: Bool

    public init(engine: BrowserEngine, isDark: Bool) {
        self.engine = engine
        self.isDark = isDark
        self._draftQuery = State(initialValue: engine.findState.query)
    }

    private var settings: BrowserSettings { engine.settings }
    private var findState: FindInPageState { engine.findState }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var hasQuery: Bool {
        !draftQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        let shape = radius.outerShape

        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(theme.textMuted)
                .accessibilityHidden(true)

            TextField("Find in page", text: $draftQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(theme.textPrimary)
                .focused($isFieldFocused)
                .frame(minWidth: 110, maxWidth: 170)
                .onChange(of: draftQuery) { _, newValue in
                    guard newValue != engine.findState.query else { return }
                    engine.performFind(query: newValue)
                }
                .onKeyPress(keys: [.return]) { press in
                    guard hasQuery else { return .ignored }
                    if press.modifiers.contains(.shift) {
                        engine.findPrevious()
                    } else {
                        engine.findNext()
                    }
                    return .handled
                }
                .accessibilityLabel("Find in page")
                .accessibilityIdentifier("sequoia.findBar.input")

            matchStatusBadge

            Rectangle()
                .fill(theme.subtleDivider.color)
                .frame(width: 1, height: 16)

            ChromeIconButton(
                systemName: "chevron.up",
                size: 22,
                iconSize: 11,
                isDark: isDark,
                isDisabled: !hasQuery,
                helpText: "Previous Match (⇧Return)",
                accessibilityLabelText: "Previous match",
                accessibilityID: "sequoia.findBar.previous"
            ) {
                engine.findPrevious()
            }

            ChromeIconButton(
                systemName: "chevron.down",
                size: 22,
                iconSize: 11,
                isDark: isDark,
                isDisabled: !hasQuery,
                helpText: "Next Match (Return)",
                accessibilityLabelText: "Next match",
                accessibilityID: "sequoia.findBar.next"
            ) {
                engine.findNext()
            }

            ChromeIconButton(
                systemName: "xmark",
                size: 22,
                iconSize: 10.5,
                isDark: isDark,
                helpText: "Close Find Bar (Esc)",
                accessibilityLabelText: "Close Find in Page",
                accessibilityID: "sequoia.findBar.close"
            ) {
                engine.dismissFindBar()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(
            ZStack {
                if reduceTransparency {
                    shape.fill(theme.windowBackground)
                } else {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(theme.dialogSurface.color)
                }
            }
        )
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(theme.dialogBorder.color, lineWidth: 1)
        )
        .shadow(
            color: Color.black.opacity(isDark ? 0.44 : 0.14),
            radius: 16,
            y: 6
        )
        .onAppear {
            draftQuery = findState.query
            isFieldFocused = true
        }
        .onChange(of: findState.query) { _, updated in
            if updated != draftQuery {
                draftQuery = updated
            }
        }
        .onKeyPress(.escape) {
            engine.dismissFindBar()
            return .handled
        }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: findState.matchFound)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in Page")
        .accessibilityIdentifier("sequoia.findBar")
    }

    @ViewBuilder
    private var matchStatusBadge: some View {
        if let matchFound = findState.matchFound {
            if matchFound {
                Text("Found")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color(hex: isDark ? "#34D399" : "#059669"))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color(hex: isDark ? "#34D399" : "#059669").opacity(isDark ? 0.16 : 0.12))
                    )
                    .accessibilityIdentifier("sequoia.findBar.statusFound")
            } else {
                Text("No match")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color(hex: isDark ? "#F87171" : "#DC2626"))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color(hex: isDark ? "#F87171" : "#DC2626").opacity(isDark ? 0.16 : 0.12))
                    )
                    .accessibilityIdentifier("sequoia.findBar.statusNoMatch")
            }
        }
    }
}
