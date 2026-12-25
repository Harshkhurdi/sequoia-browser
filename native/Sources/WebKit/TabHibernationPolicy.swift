import Foundation

/// Immutable snapshot of all signals required to evaluate whether a background tab is safe
/// to hibernate without losing user state, media, downloads, forms, or authentication flows.
public struct TabHibernationInput: Sendable, Equatable {
    public let tab: BrowserTab
    public let isActiveTab: Bool
    public let hasLiveWebView: Bool
    public let mediaSnapshot: WebMediaSnapshot?
    public let isCapturingCameraOrMicrophone: Bool
    public let hasActiveDownloadForIdentity: Bool
    public let hasUnsavedFormInput: Bool
    public let hasActiveAuthPopupRelationship: Bool
    public let isFloatingVideoSource: Bool
    public let isActivityVerifiedIdle: Bool
    public let autoEvictionEnabled: Bool

    public init(
        tab: BrowserTab,
        isActiveTab: Bool,
        hasLiveWebView: Bool,
        mediaSnapshot: WebMediaSnapshot? = nil,
        isCapturingCameraOrMicrophone: Bool = false,
        hasActiveDownloadForIdentity: Bool = false,
        hasUnsavedFormInput: Bool = false,
        hasActiveAuthPopupRelationship: Bool = false,
        isFloatingVideoSource: Bool = false,
        isActivityVerifiedIdle: Bool = false,
        autoEvictionEnabled: Bool = false
    ) {
        self.tab = tab
        self.isActiveTab = isActiveTab
        self.hasLiveWebView = hasLiveWebView
        self.mediaSnapshot = mediaSnapshot
        self.isCapturingCameraOrMicrophone = isCapturingCameraOrMicrophone
        self.hasActiveDownloadForIdentity = hasActiveDownloadForIdentity
        self.hasUnsavedFormInput = hasUnsavedFormInput
        self.hasActiveAuthPopupRelationship = hasActiveAuthPopupRelationship
        self.isFloatingVideoSource = isFloatingVideoSource
        self.isActivityVerifiedIdle = isActivityVerifiedIdle
        self.autoEvictionEnabled = autoEvictionEnabled
    }
}

/// Pure, deterministic 15-minute background tab hibernation evaluator (Contract A & Phase 5).
///
/// Safety invariants:
/// - Automatic background eviction is OFF by default (`autoEvictionEnabled == false`).
/// - Active tabs, pinned tabs, playing media, camera/mic capture, active downloads,
///   unsaved form input, active authentication/OAuth flows, floating video sources,
///   and any tab whose idle activity could not be positively verified (`!isActivityVerifiedIdle`)
///   are ALWAYS retained (`isEligibleForEviction == false`).
/// - Layout switching never triggers hibernation.
public struct TabHibernationPolicy: Sendable, Equatable {
    public static let defaultIdleThresholdSeconds: TimeInterval = 15 * 60

    private static let authHostExactMatches: Set<String> = [
        "accounts.google.com",
        "login.microsoftonline.com",
        "login.live.com",
        "appleid.apple.com",
        "idmsa.apple.com",
        "auth0.com",
        "okta.com",
    ]

    private static let authHostPrefixes: [String] = [
        "login.",
        "signin.",
        "auth.",
        "sso.",
        "accounts.",
        "oauth.",
    ]

    private static let authPathMarkers: [String] = [
        "/oauth",
        "/oidc",
        "/signin",
        "/sign-in",
        "/login",
        "/log-in",
        "/sso",
        "/auth/",
    ]

    public let idleThresholdSeconds: TimeInterval

    public init(idleThresholdSeconds: TimeInterval = defaultIdleThresholdSeconds) {
        self.idleThresholdSeconds = max(1, idleThresholdSeconds)
    }

    public func evaluate(
        _ input: TabHibernationInput,
        now: Date = Date()
    ) -> TabHibernationEvaluation {
        let idleSeconds = max(0, now.timeIntervalSince(input.tab.lastActiveAt))
        var reasons = Set<TabHibernationProtectionReason>()

        if !input.autoEvictionEnabled {
            reasons.insert(.autoEvictionDisabled)
        }
        if idleSeconds < idleThresholdSeconds {
            reasons.insert(.belowIdleThreshold)
        }
        if input.isActiveTab {
            reasons.insert(.activeTab)
        }
        if input.tab.isPinned {
            reasons.insert(.pinnedTab)
        }
        if input.tab.isPlayingAudio || (input.mediaSnapshot?.isPlaying == true) {
            reasons.insert(.playingAudioOrMedia)
        }
        if input.isCapturingCameraOrMicrophone {
            reasons.insert(.capturingMedia)
        }
        if input.hasActiveDownloadForIdentity {
            reasons.insert(.activeDownload)
        }
        if input.hasUnsavedFormInput {
            reasons.insert(.unsavedFormInput)
        }
        if input.hasActiveAuthPopupRelationship || Self.isAuthenticationURL(input.tab.url) {
            reasons.insert(.activeAuthentication)
        }
        if input.isFloatingVideoSource {
            reasons.insert(.floatingVideoSource)
        }
        if !input.isActivityVerifiedIdle {
            reasons.insert(.uncertainActivity)
        }

        let isEligible = input.hasLiveWebView
            && !input.tab.isStartPage
            && input.tab.url != nil
            && reasons.isEmpty

        return TabHibernationEvaluation(
            tabID: input.tab.id,
            idleSeconds: idleSeconds,
            protectionReasons: reasons,
            isEligibleForEviction: isEligible
        )
    }

    public static func isAuthenticationURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        if PrivacyBoundary.containsAuthSecret(in: url) {
            return true
        }
        if let host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !host.isEmpty {
            if authHostExactMatches.contains(host) {
                return true
            }
            if authHostPrefixes.contains(where: { host.hasPrefix($0) }) {
                return true
            }
            if host.hasSuffix(".auth0.com") || host.hasSuffix(".okta.com") {
                return true
            }
        }
        let path = url.path.lowercased()
        if authPathMarkers.contains(where: { path.contains($0) }) {
            return true
        }
        return false
    }
}
