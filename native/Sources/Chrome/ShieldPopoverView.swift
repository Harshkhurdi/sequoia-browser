import SwiftUI

// MARK: - Canonical Shield Accessibility Identifiers

public enum ShieldAccessibilityID {
    public static let button = "sequoia.shield.button"
    public static let popover = "sequoia.shield.popover"
    public static let headline = "sequoia.shield.headline"
    public static let context = "sequoia.shield.context"
    public static let statusSummary = "sequoia.shield.statusSummary"
    public static let rulesetMeta = "sequoia.shield.rulesetMeta"
    public static let siteToggle = "sequoia.shield.siteToggle"
    public static let globalToggle = "sequoia.shield.globalToggle"
    public static let retry = "sequoia.shield.retry"
    public static let retryProtectedLoad = "sequoia.shield.retryProtectedLoad"
    public static let continueUnprotected = "sequoia.shield.continueUnprotected"
}

// MARK: - Honest Shield Visual Descriptor (Pure, Testable, Zero Fabricated Counts)

public struct ShieldVisualDescriptor: Sendable, Equatable {
    public enum Tone: Sendable, Equatable {
        case protectedActive
        case readyNeutral
        case pausedWarning
        case unavailableError
        case disabledMuted
        case compilingMuted
    }

    public let systemImageName: String
    public let tone: Tone
    public let headline: String
    public let contextSubtitle: String
    public let statusSummary: String
    public let rulesetMetadataLine: String?
    public let showsRetryCompilation: Bool
    public let showsPendingDecisionControls: Bool
    public let showsSiteToggle: Bool

    public static func resolve(
        state: ActiveTabShieldState,
        ruleSummary: ContentBlockerRuleSummary? = nil
    ) -> ShieldVisualDescriptor {
        let systemImageName: String
        let tone: Tone

        if !state.globalEnabled {
            systemImageName = "shield.slash"
            tone = .disabledMuted
        } else if state.blockerStatus.isUnavailable || state.isAwaitingInitialProtectionDecision {
            systemImageName = "exclamationmark.shield"
            tone = .unavailableError
        } else if state.isSitePaused {
            systemImageName = "shield.slash"
            tone = .pausedWarning
        } else if state.blockerStatus.isCompiling {
            systemImageName = "shield.lefthalf.filled"
            tone = .compilingMuted
        } else if state.isApplyingToCurrentTab {
            systemImageName = "shield.lefthalf.filled"
            tone = .protectedActive
        } else {
            systemImageName = "shield.lefthalf.filled"
            tone = .readyNeutral
        }

        let contextSubtitle: String
        if let host = state.host {
            contextSubtitle = state.isPrivate ? "\(host) · Private session" : host
        } else {
            contextSubtitle = state.isPrivate ? "Private session" : "Start Page"
        }

        let rulesetMetadataLine: String?
        if case .active(_, let version, let usingFallback) = state.blockerStatus {
            var parts = ["Ruleset v\(version)"]
            if usingFallback {
                parts.append("Built-in fallback")
            } else if let ruleSummary, ruleSummary.compiledFromCache {
                parts.append("Cached store")
            }
            rulesetMetadataLine = parts.joined(separator: " · ")
        } else if let ruleSummary, state.globalEnabled, !state.blockerStatus.isUnavailable {
            var parts = ["Ruleset v\(ruleSummary.version)"]
            if ruleSummary.usingFallback {
                parts.append("Built-in fallback")
            }
            rulesetMetadataLine = parts.joined(separator: " · ")
        } else {
            rulesetMetadataLine = nil
        }

        return ShieldVisualDescriptor(
            systemImageName: systemImageName,
            tone: tone,
            headline: state.statusHeadline,
            contextSubtitle: contextSubtitle,
            statusSummary: state.blockerStatus.summaryLabel,
            rulesetMetadataLine: rulesetMetadataLine,
            showsRetryCompilation: state.blockerStatus.isUnavailable,
            showsPendingDecisionControls: state.isAwaitingInitialProtectionDecision,
            showsSiteToggle: state.canToggleSiteException
        )
    }

    public static func siteToggleActionTitle(for state: ActiveTabShieldState) -> String {
        let host = state.host ?? "this site"
        return state.isSitePaused ? "Resume Shields on \(host)" : "Pause Shields on \(host)"
    }

    public static func siteScopeFootnote(isPrivate: Bool, activeSpaceName: String) -> String {
        if isPrivate {
            return "Applies only to this Private session and clears when closed."
        }
        return "Applies only to the \(activeSpaceName) Space."
    }
}

// MARK: - Compact Address Bar Shield Indicator Button

@MainActor
public struct ShieldIndicatorButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let engine: BrowserEngine
    public let isDark: Bool
    public let compact: Bool

    @State private var isPopoverPresented = false
    @State private var isHovered = false

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        compact: Bool = false
    ) {
        self.engine = engine
        self.isDark = isDark
        self.compact = compact
    }

    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var palette: SequoiaPaletteTokens { engine.settings.paletteID.tokens }

    private var shieldState: ActiveTabShieldState {
        engine.activeTabShieldState()
    }

    private var descriptor: ShieldVisualDescriptor {
        ShieldVisualDescriptor.resolve(
            state: shieldState,
            ruleSummary: engine.activeRuleSummary
        )
    }

    public var body: some View {
        Button {
            isPopoverPresented.toggle()
        } label: {
            Image(systemName: descriptor.systemImageName)
                .font(.system(size: compact ? 10 : 10.5, weight: .medium))
                .foregroundStyle(glyphColor)
                .frame(width: compact ? 16 : 18, height: 18)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isHovered || isPopoverPresented ? theme.controlHoverFill.color : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isHovered)
        .help("\(descriptor.headline) — \(descriptor.statusSummary)")
        .accessibilityLabel("Content Blocker Shields, \(descriptor.headline)")
        .accessibilityHint("Shows protection status and per-site shield controls")
        .accessibilityIdentifier(ShieldAccessibilityID.button)
        .popover(isPresented: $isPopoverPresented, arrowEdge: .bottom) {
            ShieldPopoverView(
                engine: engine,
                isDark: isDark
            )
        }
    }

    private var glyphColor: Color {
        switch descriptor.tone {
        case .protectedActive:
            if engine.settings.paletteID == .monochrome {
                return theme.textSecondary
            }
            return palette.accent(isDark: isDark)
        case .readyNeutral, .disabledMuted, .compilingMuted:
            return isHovered ? theme.textPrimary : theme.textMuted
        case .pausedWarning:
            return Color(hex: isDark ? "#FB923C" : "#EA580C")
        case .unavailableError:
            return Color(hex: isDark ? "#F87171" : "#DC2626")
        }
    }
}

// MARK: - Native Sequoia Shield Popover (~290pt)

@MainActor
public struct ShieldPopoverView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public let engine: BrowserEngine
    public let isDark: Bool
    private let stateOverride: ActiveTabShieldState?
    private let ruleSummaryOverride: ContentBlockerRuleSummary?

    @State private var isSiteToggleHovered = false

    public init(
        engine: BrowserEngine,
        isDark: Bool,
        stateOverride: ActiveTabShieldState? = nil,
        ruleSummaryOverride: ContentBlockerRuleSummary? = nil
    ) {
        self.engine = engine
        self.isDark = isDark
        self.stateOverride = stateOverride
        self.ruleSummaryOverride = ruleSummaryOverride
    }

    private var settings: BrowserSettings { engine.settings }
    private var radius: CornerRadiusID { settings.cornerRadiusID }
    private var palette: SequoiaPaletteTokens { settings.paletteID.tokens }
    private var theme: SequoiaThemeTokens { SequoiaThemeTokens.tokens(isDark: isDark) }
    private var accentColor: Color { palette.accent(isDark: isDark) }
    private var accentForeground: Color { palette.accentForeground(isDark: isDark) }

    private var state: ActiveTabShieldState {
        stateOverride ?? engine.activeTabShieldState()
    }

    private var ruleSummary: ContentBlockerRuleSummary? {
        ruleSummaryOverride ?? engine.activeRuleSummary
    }

    private var descriptor: ShieldVisualDescriptor {
        ShieldVisualDescriptor.resolve(state: state, ruleSummary: ruleSummary)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            Rectangle()
                .fill(theme.subtleDivider.color)
                .frame(height: 1)

            statusSection

            if descriptor.showsPendingDecisionControls {
                pendingDecisionSection
            }

            if descriptor.showsSiteToggle {
                Rectangle()
                    .fill(theme.subtleDivider.color)
                    .frame(height: 1)

                siteExceptionSection
            }

            Rectangle()
                .fill(theme.subtleDivider.color)
                .frame(height: 1)

            globalToggleSection
        }
        .padding(14)
        .frame(width: 290)
        .background(
            Group {
                if reduceTransparency {
                    theme.windowBackground
                } else {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        theme.dialogSurface.color
                    }
                }
            }
        )
        .preferredColorScheme(isDark ? .dark : .light)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Content Blocker Shields")
        .accessibilityIdentifier(ShieldAccessibilityID.popover)
    }

    // MARK: - Header

    private var headerSection: some View {
        HStack(spacing: 10) {
            ZStack {
                radius.innerShape
                    .fill(badgeBackgroundColor)
                    .frame(width: 30, height: 30)

                Image(systemName: descriptor.systemImageName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(statusToneColor)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(descriptor.headline)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .accessibilityIdentifier(ShieldAccessibilityID.headline)

                Text(descriptor.contextSubtitle)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(
                        state.isPrivate
                            ? Color(hex: isDark ? "#C084FC" : "#7E22CE")
                            : theme.textSecondary
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier(ShieldAccessibilityID.context)
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Honest Ruleset Status (Zero Fabricated Blocked Counts)

    private var statusSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 7) {
                if state.blockerStatus.isCompiling && !reduceMotion {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                        .padding(.top, 1)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(descriptor.statusSummary)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(ShieldAccessibilityID.statusSummary)

                    if let metadata = descriptor.rulesetMetadataLine {
                        Text(metadata)
                            .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(theme.textMuted)
                            .accessibilityIdentifier(ShieldAccessibilityID.rulesetMeta)
                    }
                }
            }

            if descriptor.showsRetryCompilation {
                Button {
                    engine.retryContentBlockerCompilation()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Retry Protection")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(accentForeground)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(radius.innerShape.fill(accentColor))
                    .contentShape(radius.innerShape)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
                .accessibilityLabel("Retry Protection compilation")
                .accessibilityIdentifier(ShieldAccessibilityID.retry)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(radius.innerShape.fill(theme.cardFill.color))
        .overlay(radius.innerShape.strokeBorder(theme.cardBorder.color, lineWidth: 1))
    }

    // MARK: - Pending Initial Protection Decision

    private var pendingDecisionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Navigation is paused while content protection is unavailable.")
                .font(.system(size: 11))
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 6) {
                Button {
                    engine.retryPendingProtectedNavigation()
                } label: {
                    Text("Retry Protected Load")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(accentForeground)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(radius.innerShape.fill(accentColor))
                        .contentShape(radius.innerShape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retry Protected Load")
                .accessibilityIdentifier(ShieldAccessibilityID.retryProtectedLoad)

                Button {
                    engine.proceedUnprotectedForPendingBlockedNavigation()
                } label: {
                    Text("Continue Without Protection")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(radius.innerShape.fill(theme.controlFill.color))
                        .overlay(radius.innerShape.strokeBorder(theme.controlBorder.color, lineWidth: 1))
                        .contentShape(radius.innerShape)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Continue Without Protection")
                .accessibilityIdentifier(ShieldAccessibilityID.continueUnprotected)
            }
        }
        .padding(10)
        .background(
            radius.innerShape.fill(
                Color(hex: isDark ? "#F87171" : "#DC2626").opacity(isDark ? 0.10 : 0.06)
            )
        )
        .overlay(
            radius.innerShape.strokeBorder(
                Color(hex: isDark ? "#F87171" : "#DC2626").opacity(0.24),
                lineWidth: 1
            )
        )
    }

    // MARK: - Per-Site Exception Toggle

    private var siteExceptionSection: some View {
        let actionTitle = ShieldVisualDescriptor.siteToggleActionTitle(for: state)
        let scopeNote = ShieldVisualDescriptor.siteScopeFootnote(
            isPrivate: state.isPrivate,
            activeSpaceName: engine.activeSpace.name
        )

        return VStack(alignment: .leading, spacing: 5) {
            Button {
                engine.toggleSiteProtectionForActiveTab()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: state.isSitePaused ? "shield.lefthalf.filled" : "shield.slash")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(
                            state.isSitePaused
                                ? accentColor
                                : Color(hex: isDark ? "#FB923C" : "#EA580C")
                        )

                    Text(actionTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    radius.innerShape.fill(
                        isSiteToggleHovered ? theme.controlHoverFill.color : theme.controlFill.color
                    )
                )
                .overlay(
                    radius.innerShape.strokeBorder(theme.controlBorder.color, lineWidth: 1)
                )
                .contentShape(radius.innerShape)
            }
            .buttonStyle(.plain)
            .onHover { isSiteToggleHovered = $0 }
            .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isSiteToggleHovered)
            .accessibilityLabel(actionTitle)
            .accessibilityValue(state.isSitePaused ? "Paused" : "Active")
            .accessibilityIdentifier(ShieldAccessibilityID.siteToggle)

            Text(scopeNote)
                .font(.system(size: 10.5))
                .foregroundStyle(theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Global Blocker Toggle

    private var globalToggleSection: some View {
        let isGlobalEnabled = stateOverride?.globalEnabled ?? engine.isContentBlockerEnabled

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Content Blocker")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.textPrimary)
                Text(isGlobalEnabled ? "Enabled across Spaces" : "Disabled globally")
                    .font(.system(size: 10.5))
                    .foregroundStyle(theme.textMuted)
            }

            Spacer(minLength: 4)

            Button {
                engine.setContentBlockerEnabled(!engine.isContentBlockerEnabled)
            } label: {
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(isGlobalEnabled ? accentColor : theme.switchOffTrackFill.color)
                        .frame(width: 36, height: 20)

                    Circle()
                        .fill(isGlobalEnabled ? accentForeground : theme.switchOffThumb)
                        .frame(width: 14, height: 14)
                        .shadow(color: Color.black.opacity(0.18), radius: 1.5, y: 0.5)
                        .offset(x: isGlobalEnabled ? 19 : 3)
                }
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .animation(SequoiaMotion.snappy(reduceMotion: reduceMotion), value: isGlobalEnabled)
            .accessibilityLabel("Content Blocker")
            .accessibilityValue(isGlobalEnabled ? "On" : "Off")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(ShieldAccessibilityID.globalToggle)
        }
    }

    // MARK: - Status Colors

    private var statusToneColor: Color {
        switch descriptor.tone {
        case .protectedActive:
            return accentColor
        case .readyNeutral, .disabledMuted, .compilingMuted:
            return theme.textSecondary
        case .pausedWarning:
            return Color(hex: isDark ? "#FB923C" : "#EA580C")
        case .unavailableError:
            return Color(hex: isDark ? "#F87171" : "#DC2626")
        }
    }

    private var badgeBackgroundColor: Color {
        switch descriptor.tone {
        case .protectedActive:
            return palette.accentSoft(isDark: isDark)
        case .readyNeutral, .disabledMuted, .compilingMuted:
            return theme.controlFill.color
        case .pausedWarning:
            return Color(hex: isDark ? "#FB923C" : "#EA580C").opacity(isDark ? 0.16 : 0.12)
        case .unavailableError:
            return Color(hex: isDark ? "#F87171" : "#DC2626").opacity(isDark ? 0.16 : 0.12)
        }
    }
}
