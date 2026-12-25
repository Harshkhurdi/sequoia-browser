import CoreFoundation
import Foundation
import WebKit

/// Main-actor receiver protocol used by `WeakMediaScriptMessageHandler` so `WKUserContentController`
/// never retains `MediaBridgeCoordinator`, `BrowserEngine`, or `WKWebView`.
@MainActor
public protocol MediaBridgeMessageReceiving: AnyObject {
    func handleMediaScriptMessage(_ message: WKScriptMessage)
}

/// Weak `WKScriptMessageHandler` proxy preventing retain cycles between `WKUserContentController`
/// and native coordinators.
@MainActor
public final class WeakMediaScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var receiver: (any MediaBridgeMessageReceiving)?

    public init(receiver: any MediaBridgeMessageReceiving) {
        self.receiver = receiver
        super.init()
    }

    public func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        receiver?.handleMediaScriptMessage(message)
    }
}

public enum MediaBridgeEvent: Sendable, Equatable {
    case snapshot(WebMediaSnapshot)
    case cleared(tabID: UUID, documentGeneration: Int)
}

public enum MediaBridgeValidationResult: Sendable, Equatable {
    case accepted(MediaBridgeEvent)
    case rateLimited
    case rejected(String)
}

/// Coordinates isolated `WKContentWorld` media-bridge script injection, weak message handling,
/// strict payload validation, rate limiting, and typed JS control dispatch.
@MainActor
public final class MediaBridgeCoordinator: MediaBridgeMessageReceiving {
    public struct TabContext: Sendable {
        public let tabID: UUID
        public let identity: BrowsingIdentity
        public let expectedURL: URL?

        public init(tabID: UUID, identity: BrowsingIdentity, expectedURL: URL?) {
            self.tabID = tabID
            self.identity = identity
            self.expectedURL = expectedURL
        }
    }

    private struct WeakHandlerBox {
        weak var handler: WeakMediaScriptMessageHandler?
    }

    public static var contentWorld: WKContentWorld {
        WKContentWorld.world(name: MediaBridgeConfiguration.contentWorldName)
    }

    public var resolveTabContext: (@MainActor (WKWebView) -> (context: TabContext, expectedWebView: WKWebView)?)?
    public var onSnapshot: (@MainActor (WebMediaSnapshot) -> Void)?
    public var onCleared: (@MainActor (UUID) -> Void)?

    private var attachedWebViewIDs: Set<ObjectIdentifier> = []
    private var weakHandlersByTab: [UUID: WeakHandlerBox] = [:]
    private var navigationEpochByTab: [UUID: Int] = [:]
    private var documentGenerationByTab: [UUID: Int] = [:]
    private var lastSnapshotByTab: [UUID: WebMediaSnapshot] = [:]
    private var lastProgressTimestampByTab: [UUID: Date] = [:]
    private var cachedScriptSource: String?
    private var hasAttemptedScriptLoad = false

    public init() {}

    /// Loads `media-bridge.js` from `Bundle.main` (checking `Scripts/` first, then bundle root).
    public static func loadBridgeScriptSource(bundle: Bundle = .main) -> String? {
        if let scriptsURL = bundle.url(
            forResource: "media-bridge",
            withExtension: "js",
            subdirectory: "Scripts"
        ), let source = try? String(contentsOf: scriptsURL, encoding: .utf8), !source.isEmpty {
            return source
        }
        if let rootURL = bundle.url(forResource: "media-bridge", withExtension: "js"),
           let source = try? String(contentsOf: rootURL, encoding: .utf8), !source.isEmpty
        {
            return source
        }
        return nil
    }

    /// Exposes the weakly referenced script message handler installed for `tabID` (useful for lifecycle/leak tests).
    public func installedWeakHandler(for tabID: UUID) -> WeakMediaScriptMessageHandler? {
        weakHandlersByTab[tabID]?.handler
    }

    /// Installs the isolated-world `media-bridge.js` user script and weak message handler on `webView` once.
    public func attach(
        to webView: WKWebView,
        tabID: UUID,
        bundle: Bundle = .main,
        scriptSourceOverride: String? = nil
    ) {
        let objectID = ObjectIdentifier(webView)
        guard !attachedWebViewIDs.contains(objectID) else {
            return
        }

        let controller = webView.configuration.userContentController
        let world = Self.contentWorld

        // Replace any inherited handler in this exact isolated world to avoid duplicate registration.
        controller.removeScriptMessageHandler(
            forName: MediaBridgeConfiguration.messageHandlerName,
            contentWorld: world
        )
        let weakHandler = WeakMediaScriptMessageHandler(receiver: self)
        controller.add(weakHandler, contentWorld: world, name: MediaBridgeConfiguration.messageHandlerName)
        weakHandlersByTab[tabID] = WeakHandlerBox(handler: weakHandler)

        let source: String?
        if let scriptSourceOverride {
            source = scriptSourceOverride
        } else {
            if !hasAttemptedScriptLoad {
                hasAttemptedScriptLoad = true
                cachedScriptSource = Self.loadBridgeScriptSource(bundle: bundle)
            }
            source = cachedScriptSource
        }

        if let source, !source.isEmpty {
            let alreadyInstalled = controller.userScripts.contains { existing in
                existing.source == source && existing.isForMainFrameOnly
            }
            if !alreadyInstalled {
                let userScript = WKUserScript(
                    source: source,
                    injectionTime: .atDocumentEnd,
                    forMainFrameOnly: true,
                    in: world
                )
                controller.addUserScript(userScript)
            }
        }

        attachedWebViewIDs.insert(objectID)
    }

    /// Detaches the isolated-world script message handler and cleans up per-tab tracking state.
    public func detach(from webView: WKWebView, tabID: UUID) {
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: MediaBridgeConfiguration.messageHandlerName,
            contentWorld: Self.contentWorld
        )
        attachedWebViewIDs.remove(ObjectIdentifier(webView))
        clearState(for: tabID)
    }

    /// Removes all cached per-tab state without requiring a live `WKWebView` reference.
    public func clearState(for tabID: UUID) {
        weakHandlersByTab.removeValue(forKey: tabID)
        navigationEpochByTab.removeValue(forKey: tabID)
        documentGenerationByTab.removeValue(forKey: tabID)
        lastSnapshotByTab.removeValue(forKey: tabID)
        lastProgressTimestampByTab.removeValue(forKey: tabID)
    }

    /// Advances the monotonic document generation for `tabID` (invalidating stale messages with lower `documentGeneration`).
    @discardableResult
    public func advanceDocumentGeneration(for tabID: UUID) -> Int {
        let next = (documentGenerationByTab[tabID] ?? 0) + 1
        documentGenerationByTab[tabID] = next
        lastSnapshotByTab.removeValue(forKey: tabID)
        lastProgressTimestampByTab.removeValue(forKey: tabID)
        return next
    }

    /// Advances the native navigation epoch for a brand-new committed document / crash recovery / clear
    /// while resetting the per-document JS payload floor to `1` so a freshly injected `media-bridge.js`
    /// starting at `documentGeneration = 1` on the new document is accepted cleanly.
    @discardableResult
    public func resetForNewDocument(for tabID: UUID, preservePayloadGenerationFloor: Bool = false) -> Int {
        let nextEpoch = (navigationEpochByTab[tabID] ?? 0) + 1
        navigationEpochByTab[tabID] = nextEpoch
        if !preservePayloadGenerationFloor {
            documentGenerationByTab[tabID] = 1
        }
        lastSnapshotByTab.removeValue(forKey: tabID)
        lastProgressTimestampByTab.removeValue(forKey: tabID)
        return currentDocumentGeneration(for: tabID)
    }

    public func currentDocumentGeneration(for tabID: UUID) -> Int {
        (navigationEpochByTab[tabID] ?? 0) + (documentGenerationByTab[tabID] ?? 0)
    }

    // MARK: - WKScriptMessage Reception

    public func handleMediaScriptMessage(_ message: WKScriptMessage) {
        guard message.name == MediaBridgeConfiguration.messageHandlerName,
              let webView = message.webView,
              let resolved = resolveTabContext?(webView)
        else {
            return
        }

        let frameOrigin = Self.normalizedOrigin(from: message.frameInfo.securityOrigin)
        let result = validateAndParse(
            payload: message.body,
            tabID: resolved.context.tabID,
            identity: resolved.context.identity,
            webViewMatches: (webView === resolved.expectedWebView),
            isMainFrame: message.frameInfo.isMainFrame,
            expectedWebViewURL: webView.url ?? resolved.context.expectedURL,
            frameOrigin: frameOrigin
        )

        guard case .accepted(let event) = result else {
            return
        }

        switch event {
        case .snapshot(let snapshot):
            onSnapshot?(snapshot)
        case .cleared(let tabID, _):
            onCleared?(tabID)
        }
    }

    // MARK: - Strict Payload Validation & Rate Limiting

    public func validateAndParse(
        payload: Any,
        tabID: UUID,
        identity: BrowsingIdentity,
        webViewMatches: Bool,
        isMainFrame: Bool,
        expectedWebViewURL: URL?,
        frameOrigin: String? = nil,
        now: Date = Date()
    ) -> MediaBridgeValidationResult {
        guard webViewMatches else {
            return .rejected("Message webView does not match expected tab WKWebView.")
        }
        guard isMainFrame else {
            return .rejected("Only main-frame media bridge messages are accepted.")
        }
        guard let dict = payload as? [String: Any] else {
            return .rejected("Media bridge payload must be a dictionary.")
        }

        guard let expectedOrigin = Self.normalizedOrigin(from: expectedWebViewURL) else {
            return .rejected("Tab does not have a valid http/https security origin.")
        }

        var originVerified = false
        if let frameOrigin {
            guard frameOrigin == expectedOrigin else {
                return .rejected("Frame security origin does not match tab origin.")
            }
            originVerified = true
        }

        if let rawOriginValue = dict["origin"], !(rawOriginValue is NSNull) {
            guard let rawOrigin = rawOriginValue as? String,
                  rawOrigin.count <= MediaBridgeConfiguration.maxOriginLength,
                  let payloadOrigin = Self.normalizedOrigin(fromString: rawOrigin),
                  payloadOrigin == expectedOrigin
            else {
                return .rejected("Payload origin is malformed or mismatched.")
            }
            originVerified = true
        }

        guard originVerified else {
            return .rejected("Missing verified frame or payload security origin.")
        }

        // Monotonic documentGeneration validation.
        let currentGen = documentGenerationByTab[tabID] ?? 0
        let effectiveGen: Int
        if let rawGen = dict["documentGeneration"] {
            guard let parsedGen = Self.strictNonNegativeInt(from: rawGen) else {
                return .rejected("documentGeneration must be a non-negative integer.")
            }
            if parsedGen < currentGen {
                return .rejected("Stale documentGeneration (\(parsedGen) < \(currentGen)).")
            }
            effectiveGen = parsedGen
            if parsedGen > currentGen {
                documentGenerationByTab[tabID] = parsedGen
                lastSnapshotByTab.removeValue(forKey: tabID)
                lastProgressTimestampByTab.removeValue(forKey: tabID)
            }
        } else {
            effectiveGen = currentGen
        }

        // Handle explicit cleared signal immediately (never rate-limited).
        if let rawType = dict["type"] {
            guard let eventType = rawType as? String, eventType.count <= 32 else {
                return .rejected("Invalid event type field.")
            }
            let normalizedType = eventType.lowercased()
            if normalizedType == "cleared" || normalizedType == "clear" {
                lastSnapshotByTab.removeValue(forKey: tabID)
                lastProgressTimestampByTab.removeValue(forKey: tabID)
                return .accepted(.cleared(tabID: tabID, documentGeneration: effectiveGen))
            }
            guard normalizedType == "state" || normalizedType == "update" || normalizedType == "snapshot" else {
                return .rejected("Unsupported media bridge event type '\(normalizedType)'.")
            }
        }

        // Strict required booleans (rejecting missing or numeric non-booleans).
        guard let isPlaying = Self.strictBool(from: dict["isPlaying"]) else {
            return .rejected("Missing or invalid boolean 'isPlaying'.")
        }
        guard let isMuted = Self.strictBool(from: dict["isMuted"]) else {
            return .rejected("Missing or invalid boolean 'isMuted'.")
        }

        // Strict required finite numeric fields.
        guard let currentTime = Self.strictFiniteDouble(from: dict["currentTime"]),
              currentTime >= 0
        else {
            return .rejected("Missing, negative, or non-finite 'currentTime'.")
        }
        guard let volume = Self.strictFiniteDouble(from: dict["volume"]),
              volume >= 0.0, volume <= 1.0
        else {
            return .rejected("Missing or out-of-range 'volume' (must be in 0...1).")
        }

        // Optional duration: convert non-finite / NaN / <= 0 to `nil` (honest indefinite/live).
        let duration: Double?
        if let rawDuration = dict["duration"], !(rawDuration is NSNull) {
            guard let numericDuration = Self.strictRawDouble(from: rawDuration) else {
                return .rejected("Invalid non-numeric 'duration' field.")
            }
            if numericDuration.isFinite && !numericDuration.isNaN && numericDuration > 0 {
                duration = numericDuration
            } else {
                duration = nil
            }
        } else {
            duration = nil
        }

        // Optional booleans with strict type checking when provided.
        let isLive: Bool
        if let rawIsLive = dict["isLive"], !(rawIsLive is NSNull) {
            guard let parsed = Self.strictBool(from: rawIsLive) else {
                return .rejected("Invalid boolean 'isLive'.")
            }
            isLive = parsed
        } else {
            isLive = false
        }

        let hasVideo: Bool
        if let rawHasVideo = dict["hasVideo"], !(rawHasVideo is NSNull) {
            guard let parsed = Self.strictBool(from: rawHasVideo) else {
                return .rejected("Invalid boolean 'hasVideo'.")
            }
            hasVideo = parsed
        } else {
            hasVideo = false
        }

        let videoWidth: Int
        if let rawWidth = dict["videoWidth"], !(rawWidth is NSNull) {
            guard let parsed = Self.strictNonNegativeInt(from: rawWidth) else {
                return .rejected("Invalid 'videoWidth'.")
            }
            videoWidth = min(parsed, 16_384)
        } else {
            videoWidth = 0
        }

        let videoHeight: Int
        if let rawHeight = dict["videoHeight"], !(rawHeight is NSNull) {
            guard let parsed = Self.strictNonNegativeInt(from: rawHeight) else {
                return .rejected("Invalid 'videoHeight'.")
            }
            videoHeight = min(parsed, 16_384)
        } else {
            videoHeight = 0
        }

        let isPrimaryCandidate: Bool
        if let rawPrimary = dict["isPrimaryCandidate"], !(rawPrimary is NSNull) {
            guard let parsed = Self.strictBool(from: rawPrimary) else {
                return .rejected("Invalid boolean 'isPrimaryCandidate'.")
            }
            isPrimaryCandidate = parsed
        } else {
            isPrimaryCandidate = hasVideo && videoWidth > 0 && videoHeight > 0
        }

        let isSystemPiP: Bool
        if let rawPiP = dict["isSystemPiP"], !(rawPiP is NSNull) {
            guard let parsed = Self.strictBool(from: rawPiP) else {
                return .rejected("Invalid boolean 'isSystemPiP'.")
            }
            isSystemPiP = parsed
        } else {
            isSystemPiP = false
        }

        let isUserInitiated: Bool
        if let rawUserInitiated = dict["isUserInitiated"], !(rawUserInitiated is NSNull) {
            guard let parsed = Self.strictBool(from: rawUserInitiated) else {
                return .rejected("Invalid boolean 'isUserInitiated'.")
            }
            isUserInitiated = parsed
        } else {
            isUserInitiated = false
        }

        let canControl: Bool
        if let rawCanControl = dict["canControl"], !(rawCanControl is NSNull) {
            guard let parsed = Self.strictBool(from: rawCanControl) else {
                return .rejected("Invalid boolean 'canControl'.")
            }
            canControl = parsed
        } else {
            canControl = true
        }

        // Bounded & control-stripped title.
        let rawTitleString: String
        if let rawTitle = dict["title"], !(rawTitle is NSNull) {
            guard let str = rawTitle as? String else {
                return .rejected("Invalid non-string 'title'.")
            }
            rawTitleString = str
        } else {
            rawTitleString = ""
        }
        let cleanedTitle = Self.sanitizeBoundedText(
            rawTitleString,
            maxLength: MediaBridgeConfiguration.maxTitleLength
        )
        let safeTitle = PrivacyBoundary.sanitizedTitle(cleanedTitle, fallbackURL: expectedWebViewURL)

        let unavailableReason: String?
        if let rawReason = dict["unavailableReason"], !(rawReason is NSNull) {
            guard let str = rawReason as? String else {
                return .rejected("Invalid non-string 'unavailableReason'.")
            }
            let cleaned = Self.sanitizeBoundedText(str, maxLength: MediaBridgeConfiguration.maxTitleLength)
            unavailableReason = cleaned.isEmpty ? nil : cleaned
        } else {
            unavailableReason = nil
        }

        let snapshot = WebMediaSnapshot(
            tabID: tabID,
            identity: identity,
            documentGeneration: effectiveGen,
            origin: expectedOrigin,
            title: safeTitle,
            isPlaying: isPlaying,
            isMuted: isMuted,
            volume: volume,
            currentTime: currentTime,
            duration: duration,
            isLive: isLive,
            hasVideo: hasVideo,
            videoWidth: videoWidth,
            videoHeight: videoHeight,
            isPrimaryCandidate: isPrimaryCandidate,
            isSystemPiP: isSystemPiP,
            isUserInitiated: isUserInitiated,
            canControl: canControl,
            unavailableReason: unavailableReason,
            updatedAt: now
        )

        // Rate-limit progress-only updates while passing state transitions immediately.
        if let previous = lastSnapshotByTab[tabID],
           !Self.isStateTransition(from: previous, to: snapshot),
           let lastTimestamp = lastProgressTimestampByTab[tabID],
           now.timeIntervalSince(lastTimestamp) < MediaBridgeConfiguration.minimumProgressIntervalSeconds
        {
            return .rateLimited
        }

        lastSnapshotByTab[tabID] = snapshot
        lastProgressTimestampByTab[tabID] = now
        return .accepted(.snapshot(snapshot))
    }

    // MARK: - Typed Command Dispatch (Zero String Interpolation)

    /// Dispatches a typed `MediaBridgeCommand` into the isolated `WKContentWorld` using
    /// `callAsyncJavaScript` structured arguments.
    @discardableResult
    public func dispatch(_ command: MediaBridgeCommand, to webView: WKWebView) -> Bool {
        guard let encoded = Self.encodeCommandArguments(command) else {
            return false
        }

        webView.callAsyncJavaScript(
            "return window.__sequoiaMediaBridgeControl ? window.__sequoiaMediaBridgeControl.execute(action, value) : false;",
            arguments: [
                "action": encoded.action,
                "value": encoded.value,
            ],
            in: nil,
            in: Self.contentWorld,
            completionHandler: nil
        )
        return true
    }

    /// Pure command argument encoder exposed for unit testing finite bounds & command mapping.
    public static func encodeCommandArguments(_ command: MediaBridgeCommand) -> (action: String, value: Any)? {
        switch command {
        case .play:
            return ("play", NSNull())
        case .pause:
            return ("pause", NSNull())
        case .togglePlayPause:
            return ("togglePlayPause", NSNull())
        case .setMuted(let muted):
            return ("setMuted", muted)
        case .setVolume(let volume):
            guard volume.isFinite, !volume.isNaN else { return nil }
            let clamped = min(1.0, max(0.0, volume))
            return ("setVolume", clamped)
        case .seekTo(let seconds):
            guard seconds.isFinite, !seconds.isNaN else { return nil }
            return ("seekTo", max(0.0, seconds))
        case .seekBy(let delta):
            guard delta.isFinite, !delta.isNaN else { return nil }
            return ("seekBy", delta)
        case .enterFloatingPresentation:
            return ("enterFloatingPresentation", NSNull())
        case .exitFloatingPresentation:
            return ("exitFloatingPresentation", NSNull())
        case .requestFullscreen:
            return ("requestFullscreen", NSNull())
        case .requestSystemPiP:
            return ("requestSystemPiP", NSNull())
        }
    }

    // MARK: - Normalization & Strict Schema Helpers

    public static func normalizedOrigin(from url: URL?) -> String? {
        guard let origin = PrivacyBoundary.sanitizedDownloadOrigin(from: url) else {
            return nil
        }
        return origin.lowercased()
    }

    public static func normalizedOrigin(fromString raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= MediaBridgeConfiguration.maxOriginLength,
              let url = URL(string: trimmed)
        else {
            return nil
        }
        return normalizedOrigin(from: url)
    }

    public static func normalizedOrigin(from securityOrigin: WKSecurityOrigin) -> String? {
        let scheme = securityOrigin.protocol.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard scheme == "http" || scheme == "https" else {
            return nil
        }
        let host = securityOrigin.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !host.isEmpty else {
            return nil
        }
        let formattedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        let port = securityOrigin.port
        if port > 0 {
            let isDefaultPort = (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
            if !isDefaultPort {
                return "\(scheme)://\(formattedHost):\(port)"
            }
        }
        return "\(scheme)://\(formattedHost)"
    }

    private static func isStateTransition(from previous: WebMediaSnapshot, to next: WebMediaSnapshot) -> Bool {
        if previous.documentGeneration != next.documentGeneration { return true }
        if previous.origin != next.origin { return true }
        if previous.title != next.title { return true }
        if previous.isPlaying != next.isPlaying { return true }
        if previous.isMuted != next.isMuted { return true }
        if abs(previous.volume - next.volume) > 0.0001 { return true }
        if previous.duration != next.duration { return true }
        if previous.isLive != next.isLive { return true }
        if previous.hasVideo != next.hasVideo { return true }
        if previous.videoWidth != next.videoWidth || previous.videoHeight != next.videoHeight { return true }
        if previous.isPrimaryCandidate != next.isPrimaryCandidate { return true }
        if previous.isSystemPiP != next.isSystemPiP { return true }
        if previous.canControl != next.canControl { return true }
        if previous.unavailableReason != next.unavailableReason { return true }
        return false
    }

    private static func strictBool(from value: Any?) -> Bool? {
        guard let value else { return nil }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) == CFBooleanGetTypeID() else {
                return nil
            }
            return number.boolValue
        }
        return value as? Bool
    }

    private static func strictRawDouble(from value: Any?) -> Double? {
        guard let value else { return nil }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
                return nil
            }
            return number.doubleValue
        }
        if let d = value as? Double { return d }
        if let f = value as? Float { return Double(f) }
        if let i = value as? Int { return Double(i) }
        return nil
    }

    private static func strictFiniteDouble(from value: Any?) -> Double? {
        guard let raw = strictRawDouble(from: value), raw.isFinite, !raw.isNaN else {
            return nil
        }
        return raw
    }

    private static func strictNonNegativeInt(from value: Any?) -> Int? {
        guard let value else { return nil }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else {
                return nil
            }
            let d = number.doubleValue
            guard d.isFinite, !d.isNaN, d >= 0, d <= Double(Int.max), d.rounded(.towardZero) == d else {
                return nil
            }
            return Int(d)
        }
        if let i = value as? Int, i >= 0 {
            return i
        }
        return nil
    }

    private static func sanitizeBoundedText(_ raw: String, maxLength: Int) -> String {
        guard !raw.isEmpty, maxLength > 0 else { return "" }
        let cleanedScalars = raw.unicodeScalars.filter { scalar in
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return false
            }
            if CharacterSet.controlCharacters.contains(scalar) {
                return false
            }
            switch scalar.value {
            case 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0x061C:
                return false
            default:
                return true
            }
        }
        let trimmed = String(String.UnicodeScalarView(cleanedScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength else {
            return trimmed
        }
        return String(trimmed.prefix(maxLength))
    }
}
