import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import SequoiaBrowser

@MainActor
final class DesignTokensAndLayoutTests: XCTestCase {
    private var createdEngines: [BrowserEngine] = []

    override func tearDown() async throws {
        let engines = createdEngines
        createdEngines.removeAll()
        for engine in engines {
            await engine.registry.removeAllTrackedPersistentStores()
        }
        try await super.tearDown()
    }

    // MARK: - Ported src/lib/designSpec.test.ts Cases

    func testAllFivePalettesMatchDesignSpecExactHexesAndHighContrast() {
        let expected: [(PaletteID, String, String, String, String, (String, String), String)] = [
            (.monochrome, "#71717A", "#E4E4E7", "#18181B", "#FAFAFA", ("#27272A", "#111113"), "Pure Monochrome"),
            (.macosBlue, "#007AFF", "#0A84FF", "#007AFF", "#FFFFFF", ("#1D6FF2", "#0A47B5"), "macOS Blue"),
            (.obsidianCyan, "#06B6D4", "#22D3EE", "#0891B2", "#38BDF8", ("#111827", "#090D16"), "Obsidian Cyan"),
            (.warmTitanium, "#A69586", "#D6C7B8", "#736254", "#F7F3EE", ("#5C5248", "#332D27"), "Warm Titanium"),
            (.emerald, "#10B981", "#34D399", "#059669", "#ECFDF5", ("#106B52", "#083D2E"), "Forest Emerald"),
        ]

        XCTAssertEqual(PaletteID.allCases.count, 5)

        for (id, swatch, darkAccent, lightAccent, darkGlyph, darkSquircle, name) in expected {
            let tokens = id.tokens
            XCTAssertEqual(tokens.name, name)
            XCTAssertEqual(tokens.swatchHex, swatch)
            XCTAssertEqual(tokens.accentDarkHex, darkAccent)
            XCTAssertEqual(tokens.accentLightHex, lightAccent)
            XCTAssertEqual(tokens.squircleGlyphDarkHex, darkGlyph)
            XCTAssertEqual(tokens.squircleBgDarkStartHex, darkSquircle.0)
            XCTAssertEqual(tokens.squircleBgDarkEndHex, darkSquircle.1)

            // Verify accessible contrast for accent foregrounds on accent buttons in BOTH modes (>= 3.5:1 WCAG AA UI)
            let darkContrast = SequoiaContrast.contrastRatio(
                hexA: tokens.accentDarkHex,
                hexB: tokens.accentForegroundDarkHex
            )
            let lightContrast = SequoiaContrast.contrastRatio(
                hexA: tokens.accentLightHex,
                hexB: tokens.accentForegroundLightHex
            )
            XCTAssertGreaterThanOrEqual(
                darkContrast,
                3.5,
                "Palette \(id.rawValue) dark accent foreground contrast too low: \(darkContrast)"
            )
            XCTAssertGreaterThanOrEqual(
                lightContrast,
                3.5,
                "Palette \(id.rawValue) light accent foreground contrast too low: \(lightContrast)"
            )
        }
    }

    func testThemeTextContrastAndExactSurfaceHexes() {
        let dark = SequoiaThemeTokens.dark
        let light = SequoiaThemeTokens.light

        XCTAssertEqual(dark.windowBackgroundHex, "#141519")
        XCTAssertEqual(dark.viewportSurfaceHex, "#111216")
        XCTAssertEqual(dark.textPrimaryHex, "#F4F4F6")
        XCTAssertEqual(dark.textSecondaryHex, "#A1A1AA")

        XCTAssertEqual(light.windowBackgroundHex, "#F7F8FA")
        XCTAssertEqual(light.viewportSurfaceHex, "#FFFFFF")
        XCTAssertEqual(light.textPrimaryHex, "#111318")
        XCTAssertEqual(light.textSecondaryHex, "#525866")

        // Verify WCAG AAA/AA text contrast ratios
        XCTAssertGreaterThan(
            SequoiaContrast.contrastRatio(hexA: dark.textPrimaryHex, hexB: dark.windowBackgroundHex),
            14.0
        )
        XCTAssertGreaterThan(
            SequoiaContrast.contrastRatio(hexA: dark.textSecondaryHex, hexB: dark.windowBackgroundHex),
            6.5
        )
        XCTAssertGreaterThan(
            SequoiaContrast.contrastRatio(hexA: light.textPrimaryHex, hexB: light.windowBackgroundHex),
            15.0
        )
        XCTAssertGreaterThan(
            SequoiaContrast.contrastRatio(hexA: light.textSecondaryHex, hexB: light.windowBackgroundHex),
            6.0
        )
    }

    func testVibrancySpecsMatchDesignSpecMaterialsAndTints() {
        XCTAssertEqual(VibrancyID.allCases.count, 3)

        let ultraThin = VibrancyID.ultraThin.tokens
        XCTAssertEqual(ultraThin.label, "Ultra Thin")
        XCTAssertEqual(ultraThin.swiftUIMaterialName, ".ultraThinMaterial")
        XCTAssertEqual(ultraThin.nsVisualEffectMaterial, .hudWindow)
        XCTAssertEqual(ultraThin.blurRadiusPt, 28)
        XCTAssertEqual(ultraThin.darkChromeTint, SequoiaRGBA(r255: 18, g255: 19, b255: 24, alpha: 0.48))
        XCTAssertEqual(ultraThin.lightChromeTint, SequoiaRGBA(r255: 246, g255: 247, b255: 250, alpha: 0.56))
        XCTAssertEqual(ultraThin.darkSurfaceTint, SequoiaRGBA(r255: 20, g255: 21, b255: 26, alpha: 0.56))
        XCTAssertEqual(ultraThin.lightSurfaceTint, SequoiaRGBA(r255: 248, g255: 249, b255: 251, alpha: 0.64))

        let thin = VibrancyID.thin.tokens
        XCTAssertEqual(thin.swiftUIMaterialName, ".thinMaterial")
        XCTAssertEqual(thin.nsVisualEffectMaterial, .sidebar)
        XCTAssertEqual(thin.blurRadiusPt, 22)

        let solid = VibrancyID.solidMinimal.tokens
        XCTAssertEqual(solid.swiftUIMaterialName, ".regularMaterial")
        XCTAssertEqual(solid.nsVisualEffectMaterial, .windowBackground)
        XCTAssertEqual(solid.blurRadiusPt, 10)
    }

    func testCornerPrecisionNestedRadiusMath() {
        XCTAssertEqual(CornerRadiusID.crisp.outerRadiusPt, 6)
        XCTAssertEqual(CornerRadiusID.crisp.innerRadiusPt, 4)

        XCTAssertEqual(CornerRadiusID.native.outerRadiusPt, 10)
        XCTAssertEqual(CornerRadiusID.native.innerRadiusPt, 7)

        XCTAssertEqual(CornerRadiusID.soft.outerRadiusPt, 14)
        XCTAssertEqual(CornerRadiusID.soft.innerRadiusPt, 10)

        for preset in CornerRadiusID.allCases {
            XCTAssertLessThan(preset.innerRadiusPt, preset.outerRadiusPt)
        }
    }

    func testAllFourBrandLogoGeometriesMatchPrototypeCoordinates() {
        let box = CGSize(width: 100, height: 100)

        let prismPrimary = BrandLogoGeometry.prismSlashPrimary(in: box).boundingRect
        XCTAssertEqual(prismPrimary.minX, 23, accuracy: 0.1)
        XCTAssertEqual(prismPrimary.maxX, 77, accuracy: 0.1)
        XCTAssertEqual(prismPrimary.minY, 24, accuracy: 0.1)
        XCTAssertEqual(prismPrimary.maxY, 76, accuracy: 0.1)

        let prismSecondary = BrandLogoGeometry.prismSlashSecondary(in: box).boundingRect
        XCTAssertEqual(prismSecondary.minX, 45, accuracy: 0.1)
        XCTAssertEqual(prismSecondary.maxX, 83, accuracy: 0.1)
        XCTAssertEqual(prismSecondary.minY, 41, accuracy: 0.1)
        XCTAssertEqual(prismSecondary.maxY, 76, accuracy: 0.1)

        // Kinetic Arc MUST sweep the full 315° open ring (x: 24..76, y: 24..76), NOT just the 45° gap!
        let kineticRing = BrandLogoGeometry.kineticArcRing(in: box).boundingRect
        XCTAssertEqual(kineticRing.minX, 24, accuracy: 0.5)
        XCTAssertEqual(kineticRing.maxX, 76, accuracy: 0.5)
        XCTAssertEqual(kineticRing.minY, 24, accuracy: 0.5)
        XCTAssertEqual(kineticRing.maxY, 76, accuracy: 0.5)

        let kineticNotch = BrandLogoGeometry.kineticArcNotch(in: box).boundingRect
        XCTAssertEqual(kineticNotch.minX, 56, accuracy: 0.1)
        XCTAssertEqual(kineticNotch.maxX, 77, accuracy: 0.1)
        XCTAssertEqual(kineticNotch.minY, 30, accuracy: 0.1)
        XCTAssertEqual(kineticNotch.maxY, 49, accuracy: 0.1)

        let veloPrimary = BrandLogoGeometry.veloMonolithPrimary(in: box).boundingRect
        XCTAssertEqual(veloPrimary.minX, 25, accuracy: 0.1)
        XCTAssertEqual(veloPrimary.maxX, 58, accuracy: 0.1)
        XCTAssertEqual(veloPrimary.minY, 28, accuracy: 0.1)
        XCTAssertEqual(veloPrimary.maxY, 73, accuracy: 0.1)

        let apertureOuter = BrandLogoGeometry.pureApertureOuterCircle(in: box).boundingRect
        XCTAssertEqual(apertureOuter.minX, 26, accuracy: 0.1)
        XCTAssertEqual(apertureOuter.maxX, 74, accuracy: 0.1)
        let apertureDot = BrandLogoGeometry.pureApertureCenterDot(in: box).boundingRect
        XCTAssertEqual(apertureDot.width, 14, accuracy: 0.1)
        XCTAssertEqual(apertureDot.height, 14, accuracy: 0.1)
    }

    func testToggleTabPositionHonorsPreferredTopLayoutAndRestoresSidebar() {
        let initial = BrowserSettings.default
        XCTAssertFalse(initial.isTabsOnTop)
        XCTAssertEqual(initial.tabArchitecture, .verticalSidebar)

        // Side -> Compact Top (default preferredTopLayout)
        let movedTop = initial.toggledTabPosition()
        XCTAssertEqual(movedTop.tabArchitecture, .compactTop)
        XCTAssertTrue(movedTop.isTabsOnTop)

        // Compact Top -> Side (uncollapsed)
        var collapsedBeforeReturn = movedTop
        collapsedBeforeReturn.sidebarCollapsed = true
        let movedBackSide = collapsedBeforeReturn.toggledTabPosition()
        XCTAssertEqual(movedBackSide.tabArchitecture, .verticalSidebar)
        XCTAssertFalse(movedBackSide.sidebarCollapsed)

        // Side -> Classic Top when preferredTopLayout == .classicTop
        var classicPreferred = BrowserSettings.default
        classicPreferred.preferredTopLayout = .classicTop
        let movedClassic = classicPreferred.toggledTabPosition()
        XCTAssertEqual(movedClassic.tabArchitecture, .classicTop)
        XCTAssertTrue(movedClassic.isTabsOnTop)

        // Classic Top -> Side
        let backFromClassic = movedClassic.toggledTabPosition()
        XCTAssertEqual(backFromClassic.tabArchitecture, .verticalSidebar)
        XCTAssertFalse(backFromClassic.sidebarCollapsed)
    }

    func testReduceMotionDisablesSnappyAndCommandAnimations() {
        XCTAssertNotNil(SequoiaMotion.snappy(reduceMotion: false))
        XCTAssertNil(SequoiaMotion.snappy(reduceMotion: true))
        XCTAssertNotNil(SequoiaMotion.commandPresent(reduceMotion: false))
        XCTAssertNil(SequoiaMotion.commandPresent(reduceMotion: true))
    }

    // MARK: - Offscreen Shell Rendering, Zero-Reload Layout Switch & Narrow Window Tests

    func testBrowserShellPreservesWebViewIdentityAcrossAllLayoutSwitches() {
        let engine = makeSyntheticEngine()
        // Open a non-StartPage tab with a strictly local loopback URL and `isPendingLazyLoad: true`
        // so zero outbound internet traffic starts, then register a real offline WKWebView with local HTML.
        let targetURL = URL(string: "http://127.0.0.1:1/layout-test")!
        let liveTab = engine.openNewTab(
            url: targetURL,
            title: "Layout Continuity",
            activate: true,
            isPendingLazyLoad: true
        )
        if let spaceID = liveTab.identity.spaceID {
            XCTAssertFalse(BrowserSpace.productionSeedIDs.contains(spaceID))
        }
        let initialWebView = engine.registry.webView(for: liveTab, inheritedConfiguration: nil)
        initialWebView.loadHTMLString("<html><body><h1>Layout Continuity</h1></body></html>", baseURL: nil)

        let settleDeadline = Date().addingTimeInterval(2.0)
        while initialWebView.isLoading && Date() < settleDeadline {
            pumpRunLoop(seconds: 0.02)
        }
        XCTAssertTrue(engine.activeWebView === initialWebView)

        let host = makeOffscreenShellWindow(
            engine: engine,
            size: CGSize(width: 1180, height: 760),
            commandPaletteOpen: false,
            settingsOpen: false
        )
        defer { host.window.close() }

        let initialLoadCount = engine.registry.loadCount(for: liveTab.id)

        let initialContainer = findWebViewContainer(in: host.window.contentView)
        XCTAssertNotNil(initialContainer)
        XCTAssertTrue(initialContainer?.hostedWebView === initialWebView)

        // Cycle Side -> Compact -> Classic -> Side (Collapsed) -> Side (Expanded)
        let sequence: [(TabArchitecture, Bool)] = [
            (.compactTop, false),
            (.classicTop, false),
            (.verticalSidebar, true),
            (.verticalSidebar, false),
        ]

        for (arch, collapsed) in sequence {
            engine.updateSettings { settings in
                settings.tabArchitecture = arch
                settings.sidebarCollapsed = collapsed
            }
            pumpRunLoop(seconds: 0.08)

            XCTAssertTrue(
                engine.activeWebView === initialWebView,
                "WKWebView identity changed when switching to \(arch.rawValue) (collapsed: \(collapsed))"
            )
            XCTAssertEqual(
                engine.registry.loadCount(for: liveTab.id),
                initialLoadCount,
                "Layout switch to \(arch.rawValue) unexpectedly triggered a page reload"
            )
            let currentContainer = findWebViewContainer(in: host.window.contentView)
            XCTAssertTrue(
                currentContainer === initialContainer,
                "WebViewContainerView was recreated instead of staying stably mounted across \(arch.rawValue)"
            )
            XCTAssertTrue(
                currentContainer?.hostedWebView === initialWebView,
                "Hosted WKWebView detached during transition to \(arch.rawValue)"
            )
        }
    }

    func testOffscreenShellRendersAllLayoutsThemesPalettesAndNarrowWidth() {
        let engine = makeSyntheticEngine()
        let host = makeOffscreenShellWindow(
            engine: engine,
            size: CGSize(width: 680, height: 520),
            commandPaletteOpen: false,
            settingsOpen: false
        )
        defer { host.window.close() }

        for theme in [ThemePreference.dark, ThemePreference.light] {
            for arch in TabArchitecture.allCases {
                for palette in PaletteID.allCases {
                    engine.updateSettings { settings in
                        settings.theme = theme
                        settings.tabArchitecture = arch
                        settings.sidebarCollapsed = false
                        settings.paletteID = palette
                    }
                    host.window.contentView?.layoutSubtreeIfNeeded()
                }
            }
        }

        // Also exercise collapsed sidebar at narrow width
        engine.updateSettings { settings in
            settings.tabArchitecture = .verticalSidebar
            settings.sidebarCollapsed = true
        }
        pumpRunLoop(seconds: 0.05)

        // Full-size content view spans the full 680x520 window bounds (contentLayoutRect excludes the 28pt titlebar).
        XCTAssertEqual(host.window.contentView?.bounds.width ?? 0, 680, accuracy: 1.0)
        XCTAssertEqual(host.window.contentView?.bounds.height ?? 0, 520, accuracy: 1.0)
    }

    // MARK: - Weak-Reference Teardown & Retain-Cycle Regression Tests (A29)

    func testAddressTextFieldAndCoordinatorDeallocateWithoutRetainCycle() {
        weak var weakField: AddressNSTextField?
        weak var weakCoordinator: SequoiaAddressTextField.Coordinator?

        autoreleasepool {
            let tabID = UUID()
            var isFocused = false
            let representable = SequoiaAddressTextField(
                activeTabID: tabID,
                displayDomain: "example.org",
                fullURLString: "https://example.org/path",
                placeholder: "Search or enter URL",
                isDark: true,
                focusRequestID: UUID(),
                isFocused: Binding(get: { isFocused }, set: { isFocused = $0 }),
                onSubmit: { _ in }
            )
            let coordinator = representable.makeCoordinator()
            let field = AddressNSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
            field.delegate = coordinator
            field.onBecameFirstResponder = { [weak coordinator, weak field] in
                guard let field else { return }
                coordinator?.handleFocusGained(field: field)
            }
            weakField = field
            weakCoordinator = coordinator

            // Exercise the closure path and explicit dismantle cleanup
            field.onBecameFirstResponder?()
            SequoiaAddressTextField.dismantleNSView(field, coordinator: coordinator)
        }

        pumpRunLoop(seconds: 0.05)
        XCTAssertNil(weakField, "AddressNSTextField leaked via retain cycle")
        XCTAssertNil(weakCoordinator, "SequoiaAddressTextField.Coordinator leaked via retain cycle")
    }

    func testWebViewContainerWindowConfiguratorAndRepeatedLayoutSwitchesDeallocateCleanly() {
        weak var weakContainer: WebViewContainerView?
        weak var weakConfigurator: WindowConfiguratorAnchorView?
        weak var weakAddressField: AddressNSTextField?

        autoreleasepool {
            let engine = makeSyntheticEngine()
            let host = makeOffscreenShellWindow(
                engine: engine,
                size: CGSize(width: 1180, height: 760),
                commandPaletteOpen: false,
                settingsOpen: false
            )

            weakContainer = findWebViewContainer(in: host.window.contentView)
            weakConfigurator = findSubview(ofType: WindowConfiguratorAnchorView.self, in: host.window.contentView)
            weakAddressField = findSubview(ofType: AddressNSTextField.self, in: host.window.contentView)
            XCTAssertNotNil(weakContainer)
            XCTAssertNotNil(weakConfigurator)
            XCTAssertNotNil(weakAddressField)

            // Repeated layout switching cycles: Side -> Compact -> Classic -> Side
            for _ in 0..<2 {
                for arch in [TabArchitecture.compactTop, .classicTop, .verticalSidebar] {
                    engine.updateSettings { settings in
                        settings.tabArchitecture = arch
                        settings.sidebarCollapsed = false
                    }
                    pumpRunLoop(seconds: 0.04)
                }
            }

            host.window.makeFirstResponder(nil)
            host.window.contentView = nil
            host.window.orderOut(nil)
            host.window.close()
        }

        pumpRunLoop(seconds: 0.1)
        XCTAssertNil(weakContainer, "WebViewContainerView retained after window teardown")
        XCTAssertNil(weakConfigurator, "WindowConfiguratorAnchorView retained after window teardown")
        XCTAssertNil(weakAddressField, "AddressNSTextField retained after repeated layout switching and window teardown")
    }

    // MARK: - Deterministic 2x Screenshot Capture & Manifest (A34, Opt-In via SEQUOIA_CAPTURE_SCREENSHOTS)

    private struct VisualCaptureManifestEntry: Codable {
        let filename: String
        let pixelWidth: Int
        let pixelHeight: Int
        let windowWidthPt: Int
        let windowHeightPt: Int
        let scaleFactor: Double
        let theme: String
        let palette: String
        let architecture: String
        let overlay: String
        let clockFixture: String
    }

    private struct VisualCaptureManifest: Codable {
        let captureCount: Int
        let scaleFactor: Double
        let clockFixture: String
        let fixtureMode: String
        let captures: [VisualCaptureManifestEntry]
    }

    func testCaptureDeterministicVisualReferenceScreenshotsIfRequested() throws {
        guard let outputDirPath = ProcessInfo.processInfo.environment["SEQUOIA_CAPTURE_SCREENSHOTS"],
              !outputDirPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return
        }

        let outputDir = URL(fileURLWithPath: outputDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let windowSize = CGSize(width: 1180, height: 760)
        var manifestEntries: [VisualCaptureManifestEntry] = []

        func recordAndVerify(
            filename: String,
            expectedSizePt: CGSize,
            theme: String,
            palette: String,
            architecture: String,
            overlay: String
        ) throws {
            let fileURL = outputDir.appendingPathComponent(filename)
            let dims = try verifyRetinaPNGArtifact(
                at: fileURL,
                expectedPixelWidth: Int(expectedSizePt.width) * 2,
                expectedPixelHeight: Int(expectedSizePt.height) * 2
            )
            manifestEntries.append(
                VisualCaptureManifestEntry(
                    filename: filename,
                    pixelWidth: dims.width,
                    pixelHeight: dims.height,
                    windowWidthPt: Int(expectedSizePt.width),
                    windowHeightPt: Int(expectedSizePt.height),
                    scaleFactor: 2.0,
                    theme: theme,
                    palette: palette,
                    architecture: architecture,
                    overlay: overlay,
                    clockFixture: "17:22"
                )
            )
        }

        // 1. Dark Vertical Sidebar
        do {
            let engine = makeSyntheticEngine(theme: .dark, architecture: .verticalSidebar)
            try captureShell(engine: engine, size: windowSize, commandOpen: false, settingsOpen: false, to: outputDir.appendingPathComponent("dark-vertical-sidebar.png"))
            try recordAndVerify(filename: "dark-vertical-sidebar.png", expectedSizePt: windowSize, theme: "dark", palette: "monochrome", architecture: "vertical-sidebar", overlay: "none")
        }

        // 2. Dark Compact Top
        do {
            let engine = makeSyntheticEngine(theme: .dark, architecture: .compactTop)
            try captureShell(engine: engine, size: windowSize, commandOpen: false, settingsOpen: false, to: outputDir.appendingPathComponent("dark-compact-top.png"))
            try recordAndVerify(filename: "dark-compact-top.png", expectedSizePt: windowSize, theme: "dark", palette: "monochrome", architecture: "compact-top", overlay: "none")
        }

        // 3. Dark Classic Top
        do {
            let engine = makeSyntheticEngine(theme: .dark, architecture: .classicTop)
            try captureShell(engine: engine, size: windowSize, commandOpen: false, settingsOpen: false, to: outputDir.appendingPathComponent("dark-classic-top.png"))
            try recordAndVerify(filename: "dark-classic-top.png", expectedSizePt: windowSize, theme: "dark", palette: "monochrome", architecture: "classic-top", overlay: "none")
        }

        // 4. Light Vertical Sidebar
        do {
            let engine = makeSyntheticEngine(theme: .light, architecture: .verticalSidebar)
            try captureShell(engine: engine, size: windowSize, commandOpen: false, settingsOpen: false, to: outputDir.appendingPathComponent("light-vertical-sidebar.png"))
            try recordAndVerify(filename: "light-vertical-sidebar.png", expectedSizePt: windowSize, theme: "light", palette: "monochrome", architecture: "vertical-sidebar", overlay: "none")
        }

        // 5. Light Compact Top
        do {
            let engine = makeSyntheticEngine(theme: .light, architecture: .compactTop)
            try captureShell(engine: engine, size: windowSize, commandOpen: false, settingsOpen: false, to: outputDir.appendingPathComponent("light-compact-top.png"))
            try recordAndVerify(filename: "light-compact-top.png", expectedSizePt: windowSize, theme: "light", palette: "monochrome", architecture: "compact-top", overlay: "none")
        }

        // 6. Light Classic Top
        do {
            let engine = makeSyntheticEngine(theme: .light, architecture: .classicTop)
            try captureShell(engine: engine, size: windowSize, commandOpen: false, settingsOpen: false, to: outputDir.appendingPathComponent("light-classic-top.png"))
            try recordAndVerify(filename: "light-classic-top.png", expectedSizePt: windowSize, theme: "light", palette: "monochrome", architecture: "classic-top", overlay: "none")
        }

        // 7. Dark Settings Sheet ("Move Tabs to Top")
        do {
            let engine = makeSyntheticEngine(theme: .dark, architecture: .verticalSidebar)
            try captureShell(engine: engine, size: windowSize, commandOpen: false, settingsOpen: true, to: outputDir.appendingPathComponent("dark-settings-move-tabs.png"))
            try recordAndVerify(filename: "dark-settings-move-tabs.png", expectedSizePt: windowSize, theme: "dark", palette: "monochrome", architecture: "vertical-sidebar", overlay: "settings")
        }

        // 8. Dark Command Palette (⌘K)
        do {
            let engine = makeSyntheticEngine(theme: .dark, architecture: .verticalSidebar)
            try captureShell(engine: engine, size: windowSize, commandOpen: true, settingsOpen: false, to: outputDir.appendingPathComponent("dark-command-palette.png"))
            try recordAndVerify(filename: "dark-command-palette.png", expectedSizePt: windowSize, theme: "dark", palette: "monochrome", architecture: "vertical-sidebar", overlay: "command-palette")
        }

        // 9. Dark Palettes & Brand Marks Showcase
        do {
            let showcaseSize = CGSize(width: 920, height: 420)
            try capturePalettesShowcase(to: outputDir.appendingPathComponent("dark-palettes-showcase.png"))
            try recordAndVerify(filename: "dark-palettes-showcase.png", expectedSizePt: showcaseSize, theme: "dark", palette: "all-5", architecture: "showcase", overlay: "none")
        }

        XCTAssertEqual(manifestEntries.count, 9, "Expected exact 9 deterministic visual reference captures")

        let manifest = VisualCaptureManifest(
            captureCount: manifestEntries.count,
            scaleFactor: 2.0,
            clockFixture: "17:22",
            fixtureMode: "synthetic-offline-disposable-spaces",
            captures: manifestEntries
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: outputDir.appendingPathComponent("capture-manifest.json"), options: .atomic)
    }

    // MARK: - Synthetic Fixture & Offscreen Rendering Helpers

    private var frozenReferenceDate: Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 19
        components.hour = 17
        components.minute = 22
        return Calendar.current.date(from: components) ?? Date()
    }

    private func makeSyntheticEngine(
        theme: ThemePreference = .dark,
        architecture: TabArchitecture = .verticalSidebar
    ) -> BrowserEngine {
        let spaces = BrowserSpace.makeDisposableTestSeeds()
        let spaceID = spaces[0].id
        XCTAssertFalse(BrowserSpace.productionSeedIDs.contains(spaceID))
        let pinned1 = BrowserTab(
            identity: .space(spaceID),
            isPinned: true,
            title: "Swift Docs",
            url: URL(string: "https://example.org/swift-docs"),
            isPendingLazyLoad: true
        )
        let pinned2 = BrowserTab(
            identity: .space(spaceID),
            isPinned: true,
            title: "WebKit Guide",
            url: URL(string: "https://example.org/webkit"),
            isPendingLazyLoad: true
        )
        let startTab = BrowserTab(
            identity: .space(spaceID),
            isPinned: false,
            title: "Start Page",
            url: nil
        )
        let tab1 = BrowserTab(
            identity: .space(spaceID),
            isPinned: false,
            title: "Cycle 14 — Roadmap",
            url: URL(string: "https://example.org/roadmap"),
            isPendingLazyLoad: true
        )
        let tab2 = BrowserTab(
            identity: .space(spaceID),
            isPinned: false,
            title: "On Tactile Software",
            url: URL(string: "https://example.org/essays/tactile"),
            isPendingLazyLoad: true
        )
        let tab3 = BrowserTab(
            identity: .space(spaceID),
            isPinned: false,
            title: "Sequoia Motion Study",
            url: URL(string: "https://example.org/motion"),
            isPlayingAudio: true,
            isPendingLazyLoad: true
        )

        let tabStore = TabStore(
            spaces: spaces,
            initialTabs: [pinned1, pinned2, startTab, tab1, tab2, tab3],
            activeSpaceID: spaceID
        )
        tabStore.selectTab(id: startTab.id)

        var settings = BrowserSettings.default
        settings.theme = theme
        settings.tabArchitecture = architecture

        let engine = BrowserEngine(
            runtime: RuntimeEnvironment.detect(),
            tabStore: tabStore,
            settings: settings
        )

        let syntheticFavorites: [(String, String)] = [
            ("Swift Docs", "https://example.org/swift"),
            ("WebKit", "https://example.org/webkit"),
            ("Roadmap", "https://example.org/roadmap"),
            ("Essays", "https://example.org/essays"),
            ("Motion", "https://example.org/motion"),
            ("Standards", "https://example.org/standards"),
        ]
        for (idx, fav) in syntheticFavorites.enumerated() {
            engine.updateFavoriteSlot(spaceID: spaceID, slotIndex: idx, title: fav.0, url: fav.1)
        }

        createdEngines.append(engine)
        return engine
    }

    private func makeOffscreenShellWindow(
        engine: BrowserEngine,
        size: CGSize,
        commandPaletteOpen: Bool,
        settingsOpen: Bool
    ) -> (window: NSWindow, hostingView: NSView) {
        let isDark = engine.settings.theme != .light
        let rootView = SnapshotShellHarness(
            engine: engine,
            initialCommandOpen: commandPaletteOpen,
            initialSettingsOpen: settingsOpen,
            fixedClockDate: frozenReferenceDate
        )

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.backgroundColor = NSColor(hex: isDark ? "#141519" : "#F7F8FA")
        window.contentView = hostingView
        window.setFrame(NSRect(x: -4000, y: -4000, width: size.width, height: size.height), display: true)
        hostingView.layoutSubtreeIfNeeded()
        pumpRunLoop(seconds: 0.12)

        return (window, hostingView)
    }

    private func captureShell(
        engine: BrowserEngine,
        size: CGSize,
        commandOpen: Bool,
        settingsOpen: Bool,
        to url: URL
    ) throws {
        let host = makeOffscreenShellWindow(
            engine: engine,
            size: size,
            commandPaletteOpen: commandOpen,
            settingsOpen: settingsOpen
        )
        defer { host.window.close() }
        try writeRetinaPNG(of: host.hostingView, size: size, to: url)
    }

    private func capturePalettesShowcase(to url: URL) throws {
        let size = CGSize(width: 920, height: 420)
        let showcase = PalettesAndLogosShowcaseView()
        let hostingView = NSHostingView(rootView: showcase)
        hostingView.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(hex: "#141519")
        window.contentView = hostingView
        window.setFrame(NSRect(x: -4000, y: -4000, width: size.width, height: size.height), display: true)
        hostingView.layoutSubtreeIfNeeded()
        pumpRunLoop(seconds: 0.1)
        defer { window.close() }

        try writeRetinaPNG(of: hostingView, size: size, to: url)
    }

    private func writeRetinaPNG(of view: NSView, size: CGSize, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        let scale = 2
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width) * scale,
            pixelsHigh: Int(size.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            XCTFail("Failed to allocate 2x NSBitmapImageRep")
            return
        }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG data for \(url.lastPathComponent)")
            return
        }
        try pngData.write(to: url, options: .atomic)
    }

    private func verifyRetinaPNGArtifact(
        at url: URL,
        expectedPixelWidth: Int,
        expectedPixelHeight: Int
    ) throws -> (width: Int, height: Int) {
        let data = try Data(contentsOf: url)
        let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        XCTAssertGreaterThanOrEqual(data.count, 24, "PNG artifact truncated: \(url.lastPathComponent)")
        XCTAssertEqual(Array(data.prefix(8)), pngSignature, "Invalid PNG magic bytes: \(url.lastPathComponent)")

        func readBigEndianUInt32(at offset: Int) -> Int {
            let b0 = Int(data[offset]) << 24
            let b1 = Int(data[offset + 1]) << 16
            let b2 = Int(data[offset + 2]) << 8
            let b3 = Int(data[offset + 3])
            return b0 | b1 | b2 | b3
        }

        let width = readBigEndianUInt32(at: 16)
        let height = readBigEndianUInt32(at: 20)
        XCTAssertEqual(width, expectedPixelWidth, "Unexpected PNG pixel width for \(url.lastPathComponent)")
        XCTAssertEqual(height, expectedPixelHeight, "Unexpected PNG pixel height for \(url.lastPathComponent)")
        return (width, height)
    }

    private func findWebViewContainer(in view: NSView?) -> WebViewContainerView? {
        findSubview(ofType: WebViewContainerView.self, in: view)
    }

    private func findSubview<T: NSView>(ofType type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let match = view as? T {
            return match
        }
        for subview in view.subviews {
            if let found = findSubview(ofType: type, in: subview) {
                return found
            }
        }
        return nil
    }

    private func pumpRunLoop(seconds: TimeInterval) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }
}

// MARK: - Test-Only Harnesses

@MainActor
private struct SnapshotShellHarness: View {
    let engine: BrowserEngine
    @State var commandOpen: Bool
    @State var commandInNewTab: Bool = false
    @State var settingsOpen: Bool
    let fixedClockDate: Date

    init(
        engine: BrowserEngine,
        initialCommandOpen: Bool,
        initialSettingsOpen: Bool,
        fixedClockDate: Date
    ) {
        self.engine = engine
        self._commandOpen = State(initialValue: initialCommandOpen)
        self._settingsOpen = State(initialValue: initialSettingsOpen)
        self.fixedClockDate = fixedClockDate
    }

    var body: some View {
        let isDark = engine.settings.theme != .light
        ZStack {
            // Subtle deterministic backdrop simulating desktop luminance behind offscreen vibrancy
            LinearGradient(
                colors: isDark
                    ? [Color(hex: "#191B22"), Color(hex: "#101116"), Color(hex: "#171820")]
                    : [Color(hex: "#EEF1F6"), Color(hex: "#F9FAFC"), Color(hex: "#E8ECF3")],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            BrowserShellView(
                engine: engine,
                isCommandPalettePresented: $commandOpen,
                commandPaletteOpensInNewTab: $commandInNewTab,
                isSettingsPresented: $settingsOpen,
                addressFocusRequestID: UUID(),
                fixedClockDate: fixedClockDate
            )
        }
    }
}

@MainActor
private struct PalettesAndLogosShowcaseView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text("Sequoia Browser — 5 Curated Palettes & 4 Original Vector Brand Marks")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color(hex: "#F4F4F6"))

            HStack(spacing: 14) {
                ForEach(PaletteID.allCases) { paletteID in
                    let tokens = paletteID.tokens
                    VStack(spacing: 10) {
                        BrandLogoView(
                            logoID: .prismSlash,
                            paletteID: paletteID,
                            isDark: true,
                            variant: .squircle,
                            size: 52
                        )
                        Text(tokens.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(Color(hex: "#F4F4F6"))
                        HStack(spacing: 6) {
                            Circle().fill(tokens.accent(isDark: true)).frame(width: 12, height: 12)
                            Text(tokens.accentDarkHex)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(Color(hex: "#A1A1AA"))
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(tokens.accentSoft(isDark: true))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
                    )
                }
            }

            HStack(spacing: 14) {
                ForEach(BrandLogoID.allCases) { logoID in
                    HStack(spacing: 12) {
                        BrandLogoView(logoID: logoID, paletteID: .monochrome, isDark: true, variant: .squircle, size: 44)
                        BrandLogoView(logoID: logoID, paletteID: .macosBlue, isDark: true, variant: .mark, size: 28)
                        BrandLogoView(logoID: logoID, paletteID: .monochrome, isDark: true, variant: .mono, size: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(logoID.displayName)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color(hex: "#F4F4F6"))
                            Text(logoID.subtitle)
                                .font(.system(size: 10))
                                .foregroundStyle(Color(hex: "#A1A1AA"))
                                .lineLimit(2)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    )
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(hex: "#141519"))
    }
}
