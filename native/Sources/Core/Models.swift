import Foundation

// MARK: - Phase 0 Application Identity & Runtime Isolation

public struct AppIdentity: Sendable, Equatable {
    public let displayName: String
    public let bundleIdentifier: String
    public let shortVersion: String
    public let buildNumber: String

    public init(
        displayName: String,
        bundleIdentifier: String,
        shortVersion: String,
        buildNumber: String
    ) {
        self.displayName = displayName
        self.bundleIdentifier = bundleIdentifier
        self.shortVersion = shortVersion
        self.buildNumber = buildNumber
    }

    public static let expected = AppIdentity(
        displayName: "Sequoia Browser",
        bundleIdentifier: "local.sequoia.browser",
        shortVersion: "0.1.0",
        buildNumber: "1"
    )

    public static func from(bundle: Bundle = .main) -> AppIdentity {
        let info = bundle.infoDictionary ?? [:]
        return AppIdentity(
            displayName: (info["CFBundleDisplayName"] as? String)
                ?? (info["CFBundleName"] as? String)
                ?? expected.displayName,
            bundleIdentifier: bundle.bundleIdentifier ?? expected.bundleIdentifier,
            shortVersion: (info["CFBundleShortVersionString"] as? String) ?? expected.shortVersion,
            buildNumber: (info["CFBundleVersion"] as? String) ?? expected.buildNumber
        )
    }
}

public enum RuntimeMode: Sendable, Equatable {
    case standard
    case hostedTest(sessionID: UUID)
    /// Explicit opt-in isolated Release/manual verification mode (`--disposable-profile` or
    /// `SEQUOIA_DISPOSABLE_PROFILE=1`): runs full UI against temp storage & disposable Space UUIDs
    /// so automated profiling NEVER touches the owner's signed-in personal container (A85 / §29).
    case isolatedProfile(sessionID: UUID)

    public var isRunningTests: Bool {
        if case .hostedTest = self {
            return true
        }
        return false
    }

    public var isDisposableProfile: Bool {
        switch self {
        case .standard:
            return false
        case .hostedTest, .isolatedProfile:
            return true
        }
    }
}

public struct RuntimeEnvironment: Sendable, Equatable {
    public let mode: RuntimeMode
    public let identity: AppIdentity

    public init(mode: RuntimeMode, identity: AppIdentity) {
        self.mode = mode
        self.identity = identity
    }

    public var isRunningTests: Bool {
        mode.isRunningTests
    }

    public var isDisposableProfile: Bool {
        mode.isDisposableProfile
    }

    public var userDefaultsSuiteName: String? {
        switch mode {
        case .standard:
            return nil
        case .hostedTest(let sessionID):
            return "\(identity.bundleIdentifier).tests.\(sessionID.uuidString)"
        case .isolatedProfile(let sessionID):
            return "\(identity.bundleIdentifier).disposable.\(sessionID.uuidString)"
        }
    }

    /// Resolves an isolated JSON preferences file strictly inside `temporaryDirectory` for hosted tests
    /// and opt-in disposable profiling runs, avoiding `UserDefaults(suiteName:)` container writes.
    /// Returns `nil` in `.standard` mode so production uses `UserDefaults.standard` inside the container.
    public func preferencesFileURL(
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) -> URL? {
        switch mode {
        case .standard:
            return nil
        case .hostedTest, .isolatedProfile:
            return storageDirectoryURL(temporaryDirectory: temporaryDirectory)
                .appendingPathComponent("preferences.json", isDirectory: false)
        }
    }

    /// Resolves the storage root without creating directories or mutating state on disk.
    public func storageDirectoryURL(
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        applicationSupportDirectory: URL? = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first
    ) -> URL {
        switch mode {
        case .hostedTest(let sessionID):
            return temporaryDirectory
                .appendingPathComponent("SequoiaBrowserTests", isDirectory: true)
                .appendingPathComponent(sessionID.uuidString, isDirectory: true)
        case .isolatedProfile(let sessionID):
            return temporaryDirectory
                .appendingPathComponent("SequoiaDisposableProfiles", isDirectory: true)
                .appendingPathComponent(sessionID.uuidString, isDirectory: true)
        case .standard:
            let base = applicationSupportDirectory ?? temporaryDirectory
            return base.appendingPathComponent(identity.bundleIdentifier, isDirectory: true)
        }
    }

    public static func detect(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        hasXCTestClass: Bool = (NSClassFromString("XCTestCase") != nil),
        bundle: Bundle = .main,
        sessionID: UUID = UUID()
    ) -> RuntimeEnvironment {
        let testEnvPresent = environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
        let mode: RuntimeMode
        if testEnvPresent || hasXCTestClass {
            mode = .hostedTest(sessionID: sessionID)
        } else if arguments.contains("--disposable-profile")
            || environment["SEQUOIA_DISPOSABLE_PROFILE"] == "1"
        {
            mode = .isolatedProfile(sessionID: sessionID)
        } else {
            mode = .standard
        }
        return RuntimeEnvironment(mode: mode, identity: AppIdentity.from(bundle: bundle))
    }
}

public struct ShellWindowState: Sendable, Equatable {
    public let title: String
    public let subtitle: String
    public let isIsolatedTestHost: Bool

    public init(title: String, subtitle: String, isIsolatedTestHost: Bool) {
        self.title = title
        self.subtitle = subtitle
        self.isIsolatedTestHost = isIsolatedTestHost
    }

    public static func initial(for runtime: RuntimeEnvironment) -> ShellWindowState {
        if runtime.isRunningTests {
            return ShellWindowState(
                title: runtime.identity.displayName,
                subtitle: "Hosted test isolation active",
                isIsolatedTestHost: true
            )
        }
        return ShellWindowState(
            title: runtime.identity.displayName,
            subtitle: "Native macOS Shell",
            isIsolatedTestHost: false
        )
    }
}

// MARK: - Spaces & Browsing Identity (Contract A & Privacy)

public struct BrowserSpace: Identifiable, Sendable, Equatable, Hashable, Codable {
    public let id: UUID
    public var name: String
    public var dotColorHexDark: String
    public var dotColorHexLight: String
    public var sortOrder: Int

    public init(
        id: UUID,
        name: String,
        dotColorHexDark: String,
        dotColorHexLight: String,
        sortOrder: Int
    ) {
        self.id = id
        self.name = name
        self.dotColorHexDark = dotColorHexDark
        self.dotColorHexLight = dotColorHexLight
        self.sortOrder = sortOrder
    }

    /// Stable deterministic UUIDs preserved from Phase 1 into Phase 3 SQLite migration.
    public static let engineeringID = UUID(uuidString: "A1000000-0000-4000-8000-000000000001")!
    public static let designID = UUID(uuidString: "A1000000-0000-4000-8000-000000000002")!
    public static let readingID = UUID(uuidString: "A1000000-0000-4000-8000-000000000003")!

    /// Production default Space identifiers that must NEVER be instantiated as persistent
    /// `WKWebsiteDataStore(forIdentifier:)` during automated hosted tests (A07).
    public static let productionSeedIDs: Set<UUID> = [
        engineeringID,
        designID,
        readingID,
    ]

    public static let defaultSeeds: [BrowserSpace] = [
        BrowserSpace(
            id: engineeringID,
            name: "Engineering",
            dotColorHexDark: "#60A5FA",
            dotColorHexLight: "#2563EB",
            sortOrder: 0
        ),
        BrowserSpace(
            id: designID,
            name: "Design",
            dotColorHexDark: "#A78BFA",
            dotColorHexLight: "#7C3AED",
            sortOrder: 1
        ),
        BrowserSpace(
            id: readingID,
            name: "Reading",
            dotColorHexDark: "#34D399",
            dotColorHexLight: "#059669",
            sortOrder: 2
        ),
    ]

    /// Generates fresh disposable Space identities for isolated automated tests (never overlapping production UUIDs).
    public static func makeDisposableTestSeeds() -> [BrowserSpace] {
        [
            BrowserSpace(
                id: UUID(),
                name: "Engineering",
                dotColorHexDark: "#60A5FA",
                dotColorHexLight: "#2563EB",
                sortOrder: 0
            ),
            BrowserSpace(
                id: UUID(),
                name: "Design",
                dotColorHexDark: "#A78BFA",
                dotColorHexLight: "#7C3AED",
                sortOrder: 1
            ),
            BrowserSpace(
                id: UUID(),
                name: "Reading",
                dotColorHexDark: "#34D399",
                dotColorHexLight: "#059669",
                sortOrder: 2
            ),
        ]
    }
}

public enum BrowsingIdentity: Sendable, Equatable, Hashable, Codable {
    case space(UUID)
    case privateSession(UUID)

    public var isPrivate: Bool {
        if case .privateSession = self {
            return true
        }
        return false
    }

    public var spaceID: UUID? {
        if case .space(let id) = self {
            return id
        }
        return nil
    }

    public var privateSessionID: UUID? {
        if case .privateSession(let id) = self {
            return id
        }
        return nil
    }
}

// MARK: - Search Providers & URL Resolution (Contract A & Security)

public enum SearchEngineOption: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case duckDuckGo = "duckduckgo"
    case startpage = "startpage"
    case brave = "brave"
    case ecosia = "ecosia"
    case google = "google"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .duckDuckGo: return "DuckDuckGo"
        case .startpage: return "Startpage"
        case .brave: return "Brave Search"
        case .ecosia: return "Ecosia"
        case .google: return "Google"
        case .custom: return "Custom HTTPS"
        }
    }
}

public struct SearchProviderConfig: Sendable, Equatable, Codable {
    public var engine: SearchEngineOption
    public var customTemplate: String?

    public init(engine: SearchEngineOption = .duckDuckGo, customTemplate: String? = nil) {
        self.engine = engine
        self.customTemplate = customTemplate
    }

    public static let `default` = SearchProviderConfig(engine: .duckDuckGo, customTemplate: nil)
}

public enum URLRejectionReason: Sendable, Equatable {
    case disallowedScheme(String)
    case credentialsNotAllowed
    case malformedURL
    case invalidCustomSearchTemplate
    case authSecretNotPersistable

    public var userMessage: String {
        switch self {
        case .disallowedScheme(let scheme):
            return "Blocked unsupported scheme '\(scheme):'. Only http and https are allowed."
        case .credentialsNotAllowed:
            return "Blocked URL containing embedded credentials."
        case .malformedURL:
            return "Malformed URL. Check the address and try again."
        case .invalidCustomSearchTemplate:
            return "Invalid custom search template. Use an https:// URL containing {query}."
        case .authSecretNotPersistable:
            return "Blocked saving transient sign-in callback URL containing authentication secrets."
        }
    }
}

public enum NavigationInputResolution: Sendable, Equatable {
    case startPage
    case navigate(URL)
    case search(query: String, url: URL)
    case rejected(URLRejectionReason)
}

// MARK: - Tabs, Closed Tabs & Shared Pins

public struct TabErrorState: Sendable, Equatable {
    public let message: String
    public let failingURL: URL?
    public let isCertificateError: Bool
    public let errorCode: Int

    public init(
        message: String,
        failingURL: URL? = nil,
        isCertificateError: Bool = false,
        errorCode: Int = 0
    ) {
        self.message = message
        self.failingURL = failingURL
        self.isCertificateError = isCertificateError
        self.errorCode = errorCode
    }
}

public struct BrowserTab: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let identity: BrowsingIdentity
    public var pinID: UUID?
    public var isPinned: Bool
    /// Explicit native Start Page flag — separated from `url == nil` so initially blank WebKit popups
    /// (`window.open("", ...)`) stay live WebKit documents rather than collapsing into Start Page (A20/A42).
    public var isStartPage: Bool
    /// Optional opener tab identity recorded for WebKit popups so closing the popup returns focus cleanly (A42).
    public var openerTabID: UUID?
    public var title: String
    public var url: URL?
    public var isLoading: Bool
    public var estimatedProgress: Double
    public var canGoBack: Bool
    public var canGoForward: Bool
    /// True when the user navigated away from the native Start Page so Back can return to Start Page.
    public var hasStartPageBackBoundary: Bool
    /// True when the user went back to the native Start Page from live WebKit history so Forward returns to it.
    public var hasWebForwardFromStartPage: Bool
    public var isPlayingAudio: Bool
    public var isMuted: Bool
    public var pageZoom: Double
    public var isWebContentTerminated: Bool
    public var lastError: TabErrorState?
    public var isPendingLazyLoad: Bool
    public var lastActiveAt: Date

    public init(
        id: UUID = UUID(),
        identity: BrowsingIdentity,
        pinID: UUID? = nil,
        isPinned: Bool = false,
        isStartPage: Bool? = nil,
        openerTabID: UUID? = nil,
        title: String = "Start Page",
        url: URL? = nil,
        isLoading: Bool = false,
        estimatedProgress: Double = 0,
        canGoBack: Bool = false,
        canGoForward: Bool = false,
        hasStartPageBackBoundary: Bool = false,
        hasWebForwardFromStartPage: Bool = false,
        isPlayingAudio: Bool = false,
        isMuted: Bool = false,
        pageZoom: Double = 1.0,
        isWebContentTerminated: Bool = false,
        lastError: TabErrorState? = nil,
        isPendingLazyLoad: Bool = false,
        lastActiveAt: Date = Date()
    ) {
        self.id = id
        self.identity = identity
        self.pinID = identity.isPrivate ? nil : pinID
        self.isPinned = identity.isPrivate ? false : isPinned
        self.isStartPage = isStartPage ?? (url == nil)
        self.openerTabID = openerTabID
        self.title = title
        self.url = url
        self.isLoading = isLoading
        self.estimatedProgress = estimatedProgress
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.hasStartPageBackBoundary = hasStartPageBackBoundary
        self.hasWebForwardFromStartPage = hasWebForwardFromStartPage
        self.isPlayingAudio = isPlayingAudio
        self.isMuted = isMuted
        self.pageZoom = pageZoom
        self.isWebContentTerminated = isWebContentTerminated
        self.lastError = lastError
        self.isPendingLazyLoad = isPendingLazyLoad
        self.lastActiveAt = lastActiveAt
    }

    public var isPrivate: Bool { identity.isPrivate }
    public var isSharedPin: Bool { !isPrivate && isPinned && pinID != nil }
    public var isInsecureHTTP: Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        return scheme == "http"
    }
    /// True ONLY when an HTTPS navigation has no active error and is not presenting a failed/certificate error (A22).
    public var isVerifiedHTTPS: Bool {
        guard !isStartPage,
              let scheme = url?.scheme?.lowercased(),
              scheme == "https",
              lastError == nil,
              !isWebContentTerminated
        else {
            return false
        }
        return true
    }
    /// True when the active tab failed an HTTPS navigation or TLS certificate check (A22).
    public var hasFailedHTTPSOrCertificateError: Bool {
        guard let lastError else { return false }
        if lastError.isCertificateError {
            return true
        }
        let scheme = (lastError.failingURL ?? url)?.scheme?.lowercased()
        return scheme == "https"
    }
    public var effectiveCanGoBack: Bool {
        if isStartPage { return false }
        return canGoBack || hasStartPageBackBoundary
    }
    public var effectiveCanGoForward: Bool {
        if isStartPage { return hasWebForwardFromStartPage }
        return canGoForward
    }
}

public struct ClosedTabRecord: Sendable, Equatable {
    public let title: String
    public let url: URL?
    public let spaceID: UUID
    public let wasPinned: Bool
    public let pinID: UUID?
    public let closedAt: Date

    public init(
        title: String,
        url: URL?,
        spaceID: UUID,
        wasPinned: Bool = false,
        pinID: UUID? = nil,
        closedAt: Date = Date()
    ) {
        self.title = title
        self.url = url
        self.spaceID = spaceID
        self.wasPinned = wasPinned
        self.pinID = pinID
        self.closedAt = closedAt
    }
}

public struct GlobalPin: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public var url: String
    public var title: String
    public var sortOrder: Int

    public init(id: UUID = UUID(), url: String, title: String, sortOrder: Int) {
        self.id = id
        self.url = url
        self.title = title
        self.sortOrder = sortOrder
    }
}

// MARK: - Design Tokens & User Preferences (Phase 2 Visual Parity)

public enum ThemePreference: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }
}

public enum TabArchitecture: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case verticalSidebar = "vertical-sidebar"
    case compactTop = "compact-top"
    case classicTop = "classic-top"

    public var id: String { rawValue }

    public var isTopLayout: Bool {
        self == .compactTop || self == .classicTop
    }

    public var displayName: String {
        switch self {
        case .verticalSidebar: return "Auto-Slim Vertical Sidebar"
        case .compactTop: return "Unified Compact Top Bar"
        case .classicTop: return "Classic Top Tabs + Slim Toolbar"
        }
    }

    public var barHeightPt: Double {
        switch self {
        case .verticalSidebar: return 40
        case .compactTop: return 42
        case .classicTop: return 74
        }
    }

    public var sidebarWidthPt: Double? {
        self == .verticalSidebar ? 216 : nil
    }
}

public enum PreferredTopLayout: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case compactTop = "compact-top"
    case classicTop = "classic-top"

    public var id: String { rawValue }

    public var tabArchitecture: TabArchitecture {
        switch self {
        case .compactTop: return .compactTop
        case .classicTop: return .classicTop
        }
    }
}

public enum NewTabMode: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case startPage = "start-page"
    case commandBar = "command-bar"

    public var id: String { rawValue }
}

public enum BrandLogoID: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case prismSlash = "prism-slash"
    case kineticArc = "kinetic-arc"
    case veloMonolith = "velo-monolith"
    case pureAperture = "pure-aperture"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .prismSlash: return "Prism Slash"
        case .kineticArc: return "Kinetic Arc"
        case .veloMonolith: return "Velo Monolith"
        case .pureAperture: return "Pure Aperture"
        }
    }

    public var subtitle: String {
        switch self {
        case .prismSlash: return "Diagonal optical glass planes"
        case .kineticArc: return "Open precision ring with forward notch"
        case .veloMonolith: return "Folded geometric chevron ribbon"
        case .pureAperture: return "Minimal optical lens with crisp negative space"
        }
    }
}

public enum PaletteID: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case monochrome = "monochrome"
    case macosBlue = "macos-blue"
    case obsidianCyan = "obsidian-cyan"
    case warmTitanium = "warm-titanium"
    case emerald = "emerald"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .monochrome: return "Pure Monochrome"
        case .macosBlue: return "macOS Blue"
        case .obsidianCyan: return "Obsidian Cyan"
        case .warmTitanium: return "Warm Titanium"
        case .emerald: return "Forest Emerald"
        }
    }
}

public enum VibrancyID: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case ultraThin = "ultra-thin"
    case thin = "thin"
    case solidMinimal = "solid-minimal"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ultraThin: return "Ultra Thin"
        case .thin: return "Thin"
        case .solidMinimal: return "Solid Minimal"
        }
    }
}

public enum CornerRadiusID: String, CaseIterable, Sendable, Equatable, Codable, Identifiable {
    case crisp = "crisp"
    case native = "native"
    case soft = "soft"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .crisp: return "Crisp"
        case .native: return "Native"
        case .soft: return "Soft"
        }
    }

    public var outerRadiusPt: Double {
        switch self {
        case .crisp: return 6
        case .native: return 10
        case .soft: return 14
        }
    }

    public var innerRadiusPt: Double {
        switch self {
        case .crisp: return 4
        case .native: return 7
        case .soft: return 10
        }
    }
}

public struct BrowserSettings: Sendable, Equatable, Codable {
    public var theme: ThemePreference
    public var tabArchitecture: TabArchitecture
    public var preferredTopLayout: PreferredTopLayout
    public var newTabMode: NewTabMode
    public var logoID: BrandLogoID
    public var paletteID: PaletteID
    public var vibrancyID: VibrancyID
    public var cornerRadiusID: CornerRadiusID
    public var sidebarCollapsed: Bool
    public var showStartClock: Bool
    public var searchProvider: SearchProviderConfig

    public init(
        theme: ThemePreference = .dark,
        tabArchitecture: TabArchitecture = .verticalSidebar,
        preferredTopLayout: PreferredTopLayout = .compactTop,
        newTabMode: NewTabMode = .startPage,
        logoID: BrandLogoID = .prismSlash,
        paletteID: PaletteID = .monochrome,
        vibrancyID: VibrancyID = .ultraThin,
        cornerRadiusID: CornerRadiusID = .native,
        sidebarCollapsed: Bool = false,
        showStartClock: Bool = true,
        searchProvider: SearchProviderConfig = .default
    ) {
        self.theme = theme
        self.tabArchitecture = tabArchitecture
        self.preferredTopLayout = preferredTopLayout
        self.newTabMode = newTabMode
        self.logoID = logoID
        self.paletteID = paletteID
        self.vibrancyID = vibrancyID
        self.cornerRadiusID = cornerRadiusID
        self.sidebarCollapsed = sidebarCollapsed
        self.showStartClock = showStartClock
        self.searchProvider = searchProvider
    }

    public static let `default` = BrowserSettings()

    public var isTabsOnTop: Bool {
        tabArchitecture.isTopLayout
    }

    /// Mirrors prototype `toggleTabPosition`: Side <-> preferredTopLayout, restoring uncollapsed sidebar when returning to Side.
    public func toggledTabPosition() -> BrowserSettings {
        var copy = self
        if copy.tabArchitecture == .verticalSidebar {
            copy.tabArchitecture = copy.preferredTopLayout.tabArchitecture
        } else {
            copy.tabArchitecture = .verticalSidebar
            copy.sidebarCollapsed = false
        }
        return copy
    }

    public func cycledTabArchitecture() -> BrowserSettings {
        var copy = self
        switch copy.tabArchitecture {
        case .verticalSidebar:
            copy.tabArchitecture = .compactTop
            copy.preferredTopLayout = .compactTop
        case .compactTop:
            copy.tabArchitecture = .classicTop
            copy.preferredTopLayout = .classicTop
        case .classicTop:
            copy.tabArchitecture = .verticalSidebar
            copy.sidebarCollapsed = false
        }
        return copy
    }
}

// MARK: - Favorites, History, Bookmarks, Downloads, Find & Commands (Phases 2 & 3)

public struct FavoriteSlot: Identifiable, Sendable, Equatable, Codable {
    public let slotIndex: Int
    public var spaceID: UUID
    public var title: String
    public var url: String?
    public var bookmarkID: Int64?

    public var id: String { "\(spaceID.uuidString)-slot-\(slotIndex)" }
    public var isEmpty: Bool {
        guard let url else { return true }
        return url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(
        slotIndex: Int,
        spaceID: UUID,
        title: String = "",
        url: String? = nil,
        bookmarkID: Int64? = nil
    ) {
        self.slotIndex = slotIndex
        self.spaceID = spaceID
        self.title = title
        self.url = url
        self.bookmarkID = bookmarkID
    }

    public static func emptySlots(for spaceID: UUID, count: Int = 6) -> [FavoriteSlot] {
        (0..<count).map { FavoriteSlot(slotIndex: $0, spaceID: spaceID) }
    }
}

public struct HistoryRecord: Identifiable, Sendable, Equatable, Codable {
    public var id: Int64?
    public let spaceID: UUID
    public let url: String
    public var title: String
    public var visitCount: Int
    public var lastVisitedAt: Date

    public init(
        id: Int64? = nil,
        spaceID: UUID,
        url: String,
        title: String,
        visitCount: Int = 1,
        lastVisitedAt: Date = Date()
    ) {
        self.id = id
        self.spaceID = spaceID
        self.url = url
        self.title = title
        self.visitCount = visitCount
        self.lastVisitedAt = lastVisitedAt
    }
}

public struct BookmarkRecord: Identifiable, Sendable, Equatable, Codable {
    public var id: Int64?
    public let spaceID: UUID
    public var title: String
    public let url: String
    public var isStartFavorite: Bool
    public var sortOrder: Int
    public var createdAt: Date

    public init(
        id: Int64? = nil,
        spaceID: UUID,
        title: String,
        url: String,
        isStartFavorite: Bool = false,
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.spaceID = spaceID
        self.title = title
        self.url = url
        self.isStartFavorite = isStartFavorite
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

public enum DownloadState: String, Sendable, Equatable, Codable {
    case inProgress
    case completed
    case failed
    case cancelled
}

public struct DownloadRecord: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public let spaceID: UUID?
    public let isPrivate: Bool
    public var filename: String
    public var sourceOrigin: String?
    public var destinationURL: URL?
    public var destinationBookmark: Data?
    public var totalBytes: Int64?
    public var receivedBytes: Int64
    public let startedAt: Date
    public var state: DownloadState
    public var errorMessage: String?

    public init(
        id: UUID = UUID(),
        spaceID: UUID?,
        isPrivate: Bool = false,
        filename: String,
        sourceOrigin: String? = nil,
        destinationURL: URL? = nil,
        destinationBookmark: Data? = nil,
        totalBytes: Int64? = nil,
        receivedBytes: Int64 = 0,
        startedAt: Date = Date(),
        state: DownloadState = .inProgress,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.spaceID = isPrivate ? nil : spaceID
        self.isPrivate = isPrivate
        self.filename = filename
        self.sourceOrigin = sourceOrigin
        self.destinationURL = destinationURL
        self.destinationBookmark = destinationBookmark
        self.totalBytes = totalBytes
        self.receivedBytes = receivedBytes
        self.startedAt = startedAt
        self.state = state
        self.errorMessage = errorMessage
    }
}

public struct FindInPageState: Sendable, Equatable {
    public var isPresented: Bool
    public var query: String
    /// Reflects public `WKFindResult.matchFound`; nil before search executes. Never fabricates a match count.
    public var matchFound: Bool?
    public var caseSensitive: Bool

    public init(
        isPresented: Bool = false,
        query: String = "",
        matchFound: Bool? = nil,
        caseSensitive: Bool = false
    ) {
        self.isPresented = isPresented
        self.query = query
        self.matchFound = matchFound
        self.caseSensitive = caseSensitive
    }
}

public enum CommandResultKind: Sendable, Equatable {
    case openTab
    case favorite
    case bookmark
    case history
    case navigate
    case action
}

public enum CommandActionID: String, Sendable, Equatable, CaseIterable {
    case newTab = "new-tab"
    case newPrivateTab = "new-private-tab"
    case toggleTheme = "toggle-theme"
    case toggleSidebar = "toggle-sidebar"
    case switchLayout = "switch-layout"
    case openSettings = "open-settings"
    case reopenClosedTab = "reopen-closed-tab"
    case bookmarkCurrentTab = "bookmark-current-tab"
}

public struct CommandPaletteItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let kind: CommandResultKind
    public let title: String
    public let subtitle: String
    public let url: String?
    public let tabID: UUID?
    public let actionID: CommandActionID?
    public let score: Double

    public init(
        id: String,
        kind: CommandResultKind,
        title: String,
        subtitle: String,
        url: String? = nil,
        tabID: UUID? = nil,
        actionID: CommandActionID? = nil,
        score: Double
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.url = url
        self.tabID = tabID
        self.actionID = actionID
        self.score = score
    }
}

// MARK: - Session Persistence & Recovery Models (Contract B)

public struct SavedTabRecord: Identifiable, Sendable, Equatable, Codable {
    public let id: UUID
    public let spaceID: UUID
    public let pinID: UUID?
    public let isPinned: Bool
    public let title: String
    /// `nil` represents the native Start Page.
    public let url: String?
    public let sortOrder: Int
    public let lastActiveAt: Date

    public init(
        id: UUID,
        spaceID: UUID,
        pinID: UUID? = nil,
        isPinned: Bool? = nil,
        title: String,
        url: String?,
        sortOrder: Int,
        lastActiveAt: Date = Date()
    ) {
        self.id = id
        self.spaceID = spaceID
        self.pinID = pinID
        self.isPinned = isPinned ?? (pinID != nil)
        self.title = title
        self.url = url
        self.sortOrder = sortOrder
        self.lastActiveAt = lastActiveAt
    }
}

public struct SessionSnapshot: Sendable, Equatable, Codable {
    public let spaces: [BrowserSpace]
    public let globalPins: [GlobalPin]
    public let savedTabs: [SavedTabRecord]
    public let selectedTabBySpace: [UUID: UUID]
    public let activeSpaceID: UUID

    public init(
        spaces: [BrowserSpace],
        globalPins: [GlobalPin],
        savedTabs: [SavedTabRecord],
        selectedTabBySpace: [UUID: UUID],
        activeSpaceID: UUID
    ) {
        self.spaces = spaces
        self.globalPins = globalPins
        self.savedTabs = savedTabs
        self.selectedTabBySpace = selectedTabBySpace
        self.activeSpaceID = activeSpaceID
    }
}

public struct DatabaseRecoveryNotice: Sendable, Equatable {
    public let corruptBackupURL: URL
    public let reason: String
    public let usingTemporarySession: Bool

    public init(
        corruptBackupURL: URL,
        reason: String,
        usingTemporarySession: Bool
    ) {
        self.corruptBackupURL = corruptBackupURL
        self.reason = reason
        self.usingTemporarySession = usingTemporarySession
    }
}

public enum DatabaseFailureKind: String, Sendable, Equatable {
    case confirmedCorruption
    case busyOrLocked
    case permissionOrReadOnly
    case diskFullOrIO
    case migrationOrSchemaFailure
    case backupFailed
    case unknown
}

public enum StorageAvailabilityState: Sendable, Equatable {
    case initializing
    case ready
    case recovered(DatabaseRecoveryNotice)
    case degradedTemporary(kind: DatabaseFailureKind, reason: String, canRetry: Bool)

    public var isPersistent: Bool {
        switch self {
        case .ready:
            return true
        case .recovered(let notice):
            return !notice.usingTemporarySession
        case .initializing, .degradedTemporary:
            return false
        }
    }

    public var recoveryNotice: DatabaseRecoveryNotice? {
        if case .recovered(let notice) = self {
            return notice
        }
        return nil
    }
}

public enum StorageRuntimeError: Error, Sendable, Equatable, LocalizedError {
    case unavailable(String)
    case rejectedByPrivacyPolicy(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason):
            return reason
        case .rejectedByPrivacyPolicy(let reason):
            return reason
        }
    }
}

public struct DataClearingScope: Sendable, Equatable {
    public var clearHistory: Bool
    public var clearSiteData: Bool
    public var clearDownloads: Bool
    public var clearBookmarksAndFavorites: Bool
    public var clearSavedTabsAndPins: Bool

    public init(
        clearHistory: Bool = true,
        clearSiteData: Bool = true,
        clearDownloads: Bool = true,
        clearBookmarksAndFavorites: Bool = false,
        clearSavedTabsAndPins: Bool = false
    ) {
        self.clearHistory = clearHistory
        self.clearSiteData = clearSiteData
        self.clearDownloads = clearDownloads
        self.clearBookmarksAndFavorites = clearBookmarksAndFavorites
        self.clearSavedTabsAndPins = clearSavedTabsAndPins
    }

    public var isEmpty: Bool {
        !clearHistory && !clearSiteData && !clearDownloads && !clearBookmarksAndFavorites && !clearSavedTabsAndPins
    }

    /// True ONLY when the user explicitly opted to remove open/saved tabs and pins (A65).
    /// Clearing cookies & site data alone unloads live WebViews while preserving saved tabs and pins.
    public var closesOpenTabs: Bool {
        clearSavedTabsAndPins
    }

    /// True when site-data clearing will tear down live WebViews and retain tabs as lazy destinations (A65).
    public var unloadsLiveWebViewsWhilePreservingTabs: Bool {
        clearSiteData && !clearSavedTabsAndPins
    }

    public var selectedCategoryNames: [String] {
        selectedCategoryNames(forAllSpaces: true)
    }

    public func selectedCategoryNames(forAllSpaces: Bool) -> [String] {
        var names: [String] = []
        if clearHistory { names.append("browsing history") }
        if clearSiteData { names.append("cookies and cached site data") }
        if clearDownloads { names.append("download records") }
        if clearBookmarksAndFavorites { names.append("bookmarks and Start Page favorites") }
        if clearSavedTabsAndPins {
            names.append(
                forAllSpaces
                    ? "open/saved tabs, local pins, and shared cross-Space pins"
                    : "open/saved tabs and local pins"
            )
        }
        return names
    }
}

public enum SessionRestoreStatus: Sendable, Equatable {
    case notStarted
    case inProgress
    case restored
    case emptyInitial
    case failed(kind: DatabaseFailureKind, reason: String)

    public var allowsSessionOverwrite: Bool {
        switch self {
        case .restored, .emptyInitial:
            return true
        case .notStarted, .inProgress, .failed:
            return false
        }
    }
}

public enum PersistenceWriteCategory: String, Sendable, Equatable, Hashable {
    case history
    case bookmarksAndFavorites
    case downloads
    case sessionSnapshot
}

public enum TerminationFlushOutcome: Sendable, Equatable {
    case succeeded
    case failed(reasons: [String])
    case timedOut(pendingCount: Int)
    case degradedStorage(reason: String)

    public var isSuccess: Bool {
        if case .succeeded = self { return true }
        return false
    }
}

public struct TerminationFlushReport: Sendable, Equatable {
    public let outcome: TerminationFlushOutcome
    public let pendingOperationsRemaining: Int

    public init(outcome: TerminationFlushOutcome, pendingOperationsRemaining: Int = 0) {
        self.outcome = outcome
        self.pendingOperationsRemaining = pendingOperationsRemaining
    }

    public var userFacingMessage: String {
        switch outcome {
        case .succeeded:
            return "All browsing data saved."
        case .failed(let reasons):
            let detail = reasons.first ?? "A storage write failed."
            return "Sequoia Browser could not finish saving your browsing data (\(detail))."
        case .timedOut(let count):
            return "Saving browsing data timed out with \(count) pending operation(s)."
        case .degradedStorage(let reason):
            return "Persistent storage is currently unavailable (\(reason)). Changes from this session are not saved to disk."
        }
    }
}

public enum DataClearingOutcome: String, Sendable, Equatable {
    case completeSuccess
    case partialSuccess
    case failed
}

public struct DataClearingResult: Sendable, Equatable {
    public let outcome: DataClearingOutcome
    public let clearedCategories: [String]
    public let failedCategories: [String]
    public let errorMessages: [String]

    public init(
        outcome: DataClearingOutcome,
        clearedCategories: [String],
        failedCategories: [String],
        errorMessages: [String]
    ) {
        self.outcome = outcome
        self.clearedCategories = clearedCategories
        self.failedCategories = failedCategories
        self.errorMessages = errorMessages
    }

    public var summaryMessage: String {
        switch outcome {
        case .completeSuccess:
            if clearedCategories.isEmpty {
                return "No data categories were selected."
            }
            return "Cleared \(clearedCategories.joined(separator: ", ")). Downloaded files on disk were not modified."
        case .partialSuccess:
            let cleared = clearedCategories.isEmpty ? "none" : clearedCategories.joined(separator: ", ")
            let failed = failedCategories.joined(separator: ", ")
            return "Partially cleared (\(cleared)). Failed to clear: \(failed)."
        case .failed:
            let failed = failedCategories.isEmpty ? "requested data" : failedCategories.joined(separator: ", ")
            let detail = errorMessages.first.map { " (\($0))" } ?? ""
            return "Could not clear \(failed)\(detail)."
        }
    }
}

public struct DownloadActionError: Error, Sendable, Equatable, LocalizedError {
    public let downloadID: UUID
    public let message: String

    public init(downloadID: UUID, message: String) {
        self.downloadID = downloadID
        self.message = message
    }

    public var errorDescription: String? { message }
}
