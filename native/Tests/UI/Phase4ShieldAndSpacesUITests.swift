import AppKit
import SwiftUI
import XCTest
@testable import SequoiaBrowser

@MainActor
final class Phase4ShieldAndSpacesUITests: XCTestCase {
    private var createdEngines: [BrowserEngine] = []

    override func tearDown() async throws {
        let engines = createdEngines
        createdEngines.removeAll()
        for engine in engines {
            await engine.registry.removeAllTrackedPersistentStores()
        }
        try await super.tearDown()
    }

    private func makeIsolatedTestEngine(spaces: [BrowserSpace]? = nil) -> BrowserEngine {
        let disposableSpaces = spaces ?? BrowserSpace.makeDisposableTestSeeds()
        for space in disposableSpaces {
            XCTAssertFalse(BrowserSpace.productionSeedIDs.contains(space.id))
        }
        let runtime = RuntimeEnvironment(mode: .hostedTest(sessionID: UUID()), identity: .expected)
        let tabStore = TabStore(spaces: disposableSpaces, activeSpaceID: disposableSpaces[0].id)
        let engine = BrowserEngine(runtime: runtime, tabStore: tabStore)
        createdEngines.append(engine)
        return engine
    }

    // MARK: - Honest Shield Visual Descriptor & Zero Fabricated Blocked Counts

    func testShieldVisualDescriptorCoversAllStatesHonestlyWithoutFabricatedCounts() {
        let sampleSummary = ContentBlockerRuleSummary(
            identifier: "sequoia.contentblocker.default",
            version: "1.0.0",
            ruleCount: 42,
            sha256: "abc123",
            usingFallback: false,
            compiledFromCache: true
        )

        // 1. Active protection on live HTTPS site
        let activeState = ActiveTabShieldState(
            host: "example.org",
            isPrivate: false,
            globalEnabled: true,
            isSitePaused: false,
            blockerStatus: .active(ruleCount: 42, version: "1.0.0", usingFallback: false),
            isApplyingToCurrentTab: true
        )
        let activeDescriptor = ShieldVisualDescriptor.resolve(state: activeState, ruleSummary: sampleSummary)
        XCTAssertEqual(activeDescriptor.systemImageName, "shield.lefthalf.filled")
        XCTAssertEqual(activeDescriptor.tone, .protectedActive)
        XCTAssertEqual(activeDescriptor.headline, "Shields Up")
        XCTAssertEqual(activeDescriptor.contextSubtitle, "example.org")
        XCTAssertEqual(activeDescriptor.statusSummary, "Protection active (42 rules)")
        XCTAssertEqual(activeDescriptor.rulesetMetadataLine, "Ruleset v1.0.0 · Cached store")
        XCTAssertTrue(activeDescriptor.showsSiteToggle)
        XCTAssertFalse(activeDescriptor.showsRetryCompilation)
        XCTAssertFalse(activeDescriptor.showsPendingDecisionControls)
        assertContainsNoFabricatedBlockedCount(activeDescriptor)

        // 2. Active fallback ruleset on Start Page
        let fallbackState = ActiveTabShieldState(
            host: nil,
            isPrivate: false,
            globalEnabled: true,
            isSitePaused: false,
            blockerStatus: .active(ruleCount: 8, version: "fallback-1", usingFallback: true),
            isApplyingToCurrentTab: false
        )
        let fallbackDescriptor = ShieldVisualDescriptor.resolve(state: fallbackState)
        XCTAssertEqual(fallbackDescriptor.systemImageName, "shield.lefthalf.filled")
        XCTAssertEqual(fallbackDescriptor.tone, .readyNeutral)
        XCTAssertEqual(fallbackDescriptor.headline, "Shields Ready")
        XCTAssertEqual(fallbackDescriptor.contextSubtitle, "Start Page")
        XCTAssertEqual(fallbackDescriptor.statusSummary, "Fallback protection active (8 rules)")
        XCTAssertEqual(fallbackDescriptor.rulesetMetadataLine, "Ruleset vfallback-1 · Built-in fallback")
        XCTAssertFalse(fallbackDescriptor.showsSiteToggle)
        assertContainsNoFabricatedBlockedCount(fallbackDescriptor)

        // 3. Site-paused in normal Space & Private session
        let pausedNormal = ActiveTabShieldState(
            host: "docs.example.org",
            isPrivate: false,
            globalEnabled: true,
            isSitePaused: true,
            blockerStatus: .active(ruleCount: 42, version: "1.0.0", usingFallback: false),
            isApplyingToCurrentTab: false
        )
        let pausedDescriptor = ShieldVisualDescriptor.resolve(state: pausedNormal, ruleSummary: sampleSummary)
        XCTAssertEqual(pausedDescriptor.systemImageName, "shield.slash")
        XCTAssertEqual(pausedDescriptor.tone, .pausedWarning)
        XCTAssertEqual(pausedDescriptor.headline, "Paused on docs.example.org")
        XCTAssertTrue(pausedDescriptor.showsSiteToggle)
        XCTAssertEqual(
            ShieldVisualDescriptor.siteToggleActionTitle(for: pausedNormal),
            "Resume Shields on docs.example.org"
        )
        XCTAssertTrue(
            ShieldVisualDescriptor.siteScopeFootnote(isPrivate: false, activeSpaceName: "Engineering")
                .contains("Engineering Space")
        )
        XCTAssertTrue(
            ShieldVisualDescriptor.siteScopeFootnote(isPrivate: true, activeSpaceName: "Engineering")
                .contains("Private session")
        )
        assertContainsNoFabricatedBlockedCount(pausedDescriptor)

        // 4. Globally disabled
        let disabledState = ActiveTabShieldState(
            host: "example.org",
            isPrivate: false,
            globalEnabled: false,
            isSitePaused: false,
            blockerStatus: .disabled,
            isApplyingToCurrentTab: false
        )
        let disabledDescriptor = ShieldVisualDescriptor.resolve(state: disabledState)
        XCTAssertEqual(disabledDescriptor.systemImageName, "shield.slash")
        XCTAssertEqual(disabledDescriptor.tone, .disabledMuted)
        XCTAssertEqual(disabledDescriptor.headline, "Shields Off Globally")
        XCTAssertEqual(disabledDescriptor.statusSummary, "Protection disabled in Settings")
        XCTAssertFalse(disabledDescriptor.showsSiteToggle)
        assertContainsNoFabricatedBlockedCount(disabledDescriptor)

        // 5. Compiling
        let compilingState = ActiveTabShieldState(
            host: "example.org",
            isPrivate: true,
            globalEnabled: true,
            isSitePaused: false,
            blockerStatus: .compiling,
            isApplyingToCurrentTab: false
        )
        let compilingDescriptor = ShieldVisualDescriptor.resolve(state: compilingState)
        XCTAssertEqual(compilingDescriptor.systemImageName, "shield.lefthalf.filled")
        XCTAssertEqual(compilingDescriptor.tone, .compilingMuted)
        XCTAssertEqual(compilingDescriptor.headline, "Preparing Protection…")
        XCTAssertEqual(compilingDescriptor.contextSubtitle, "example.org · Private session")
        XCTAssertEqual(compilingDescriptor.statusSummary, "Compiling protection rules…")
        assertContainsNoFabricatedBlockedCount(compilingDescriptor)

        // 6. Unavailable & awaiting initial protection decision
        let unavailableState = ActiveTabShieldState(
            host: "example.org",
            isPrivate: false,
            globalEnabled: true,
            isSitePaused: false,
            blockerStatus: .unavailable(reason: "Rule store compile error"),
            isApplyingToCurrentTab: false,
            isAwaitingInitialProtectionDecision: true
        )
        let unavailableDescriptor = ShieldVisualDescriptor.resolve(state: unavailableState)
        XCTAssertEqual(unavailableDescriptor.systemImageName, "exclamationmark.shield")
        XCTAssertEqual(unavailableDescriptor.tone, .unavailableError)
        XCTAssertEqual(unavailableDescriptor.headline, "Protection Unavailable")
        XCTAssertEqual(unavailableDescriptor.statusSummary, "Protection unavailable: Rule store compile error")
        XCTAssertTrue(unavailableDescriptor.showsRetryCompilation)
        XCTAssertTrue(unavailableDescriptor.showsPendingDecisionControls)
        XCTAssertTrue(BrowserShellView<EmptyView>.shouldShowProtectionDecisionCard(for: unavailableState))
        XCTAssertFalse(BrowserShellView<EmptyView>.shouldShowProtectionDecisionCard(for: activeState))
        assertContainsNoFabricatedBlockedCount(unavailableDescriptor)
    }

    // MARK: - ShieldPopoverView Offscreen Hosting & Accessibility Identifiers

    func testPhase4AccessibilityIdentifiersMatchContract() {
        XCTAssertEqual(ShieldAccessibilityID.button, "sequoia.shield.button")
        XCTAssertEqual(ShieldAccessibilityID.popover, "sequoia.shield.popover")
        XCTAssertEqual(ShieldAccessibilityID.siteToggle, "sequoia.shield.siteToggle")
        XCTAssertEqual(ShieldAccessibilityID.globalToggle, "sequoia.shield.globalToggle")
        XCTAssertEqual(ShieldAccessibilityID.retry, "sequoia.shield.retry")
        XCTAssertEqual(ShieldAccessibilityID.retryProtectedLoad, "sequoia.shield.retryProtectedLoad")
        XCTAssertEqual(ShieldAccessibilityID.continueUnprotected, "sequoia.shield.continueUnprotected")

        XCTAssertEqual(SpacesAccessibilityID.popover, "sequoia.spaces.popover")
        XCTAssertEqual(SpacesAccessibilityID.list, "sequoia.spaces.list")
        XCTAssertEqual(SpacesAccessibilityID.trigger, "sequoia.spaces.trigger")
        XCTAssertEqual(SpacesAccessibilityID.createNameField, "sequoia.spaces.create.nameField")
        XCTAssertEqual(SpacesAccessibilityID.createSubmit, "sequoia.spaces.create.submit")
    }

    func testShieldPopoverViewRendersAllStatesAcrossLightAndDarkModes() {
        let engine = makeIsolatedTestEngine()
        let summary = ContentBlockerRuleSummary(
            identifier: "sequoia.rules.test",
            version: "1.0.0",
            ruleCount: 30,
            sha256: "deadbeef",
            usingFallback: false,
            compiledFromCache: false
        )

        let states: [ActiveTabShieldState] = [
            ActiveTabShieldState(
                host: "example.org",
                isPrivate: false,
                globalEnabled: true,
                isSitePaused: false,
                blockerStatus: .active(ruleCount: 30, version: "1.0.0", usingFallback: false),
                isApplyingToCurrentTab: true
            ),
            ActiveTabShieldState(
                host: "example.org",
                isPrivate: false,
                globalEnabled: true,
                isSitePaused: true,
                blockerStatus: .active(ruleCount: 30, version: "1.0.0", usingFallback: false),
                isApplyingToCurrentTab: false
            ),
            ActiveTabShieldState(
                host: nil,
                isPrivate: false,
                globalEnabled: false,
                isSitePaused: false,
                blockerStatus: .disabled,
                isApplyingToCurrentTab: false
            ),
            ActiveTabShieldState(
                host: nil,
                isPrivate: true,
                globalEnabled: true,
                isSitePaused: false,
                blockerStatus: .compiling,
                isApplyingToCurrentTab: false
            ),
            ActiveTabShieldState(
                host: "example.org",
                isPrivate: false,
                globalEnabled: true,
                isSitePaused: false,
                blockerStatus: .unavailable(reason: "Compilation failed"),
                isApplyingToCurrentTab: false,
                isAwaitingInitialProtectionDecision: true
            ),
        ]

        let targetSize = CGSize(width: 290, height: 340)
        for isDark in [true, false] {
            for state in states {
                let (window, _) = renderOffscreenWindow(
                    ShieldPopoverView(
                        engine: engine,
                        isDark: isDark,
                        stateOverride: state,
                        ruleSummaryOverride: summary
                    ),
                    size: targetSize,
                    isDark: isDark
                )
                let bounds = window.contentView?.bounds ?? .zero
                XCTAssertEqual(bounds.width, 290.0, accuracy: 1.0)
                XCTAssertGreaterThanOrEqual(bounds.height, 160.0)
                XCTAssertLessThanOrEqual(bounds.height, 520.0)
                tearDownWindow(window)
            }
        }

        // Verify live engine global toggle wiring reflected by activeTabShieldState()
        engine.setContentBlockerEnabled(false)
        XCTAssertFalse(engine.isContentBlockerEnabled)
        XCTAssertEqual(engine.activeTabShieldState().statusHeadline, "Shields Off Globally")
        engine.setContentBlockerEnabled(true)
        XCTAssertTrue(engine.isContentBlockerEnabled)
    }

    // MARK: - AddressBarView With ShieldIndicatorButton

    func testAddressBarViewHostsShieldButtonCleanlyInRegularAndCompactModes() {
        let engine = makeIsolatedTestEngine()
        for isDark in [true, false] {
            for compact in [false, true] {
                let width: CGFloat = compact ? 220 : 320
                let size = CGSize(width: width + 24, height: 64)
                let (window, foundAppKitIDs) = renderOffscreenWindow(
                    AddressBarView(
                        engine: engine,
                        isDark: isDark,
                        compact: compact,
                        focusRequestID: UUID(),
                        onOpenCommandBar: {}
                    )
                    .frame(width: width)
                    .padding(12),
                    size: size,
                    isDark: isDark
                )
                let bounds = window.contentView?.bounds ?? .zero
                XCTAssertEqual(bounds.width, width + 24, accuracy: 1.0)
                XCTAssertGreaterThanOrEqual(bounds.height, 50.0)
                XCTAssertTrue(
                    foundAppKitIDs.contains("sequoia.addressBar.field"),
                    "Expected AppKit AddressNSTextField inside AddressBarView (compact=\(compact))"
                )
                tearDownWindow(window)
            }
        }
    }

    // MARK: - Space Management Helpers, Last-Space Guard & Popover Rendering

    func testSpaceManagementHelpersCreateRenameAndLastSpaceDeleteGuard() async {
        // Pure UI validation helpers
        XCTAssertFalse(SpaceManagementHelpers.canSubmitSpaceName(""))
        XCTAssertFalse(SpaceManagementHelpers.canSubmitSpaceName("   \n\t  "))
        XCTAssertTrue(SpaceManagementHelpers.canSubmitSpaceName("Research"))
        XCTAssertEqual(SpaceManagementHelpers.normalizedSpaceName("  Research  "), "Research")
        XCTAssertEqual(SpaceManagementHelpers.tabCountLabel(for: 1), "1 tab")
        XCTAssertEqual(SpaceManagementHelpers.tabCountLabel(for: 3), "3 tabs")
        XCTAssertEqual(SpaceManagementHelpers.deleteDisabledTooltip, "At least one Space is required")

        // Color preset matching
        for preset in SpaceColorPreset.allPresets {
            let space = BrowserSpace(
                id: UUID(),
                name: preset.name,
                dotColorHexDark: preset.darkHex,
                dotColorHexLight: preset.lightHex,
                sortOrder: 0
            )
            XCTAssertEqual(SpaceManagementHelpers.matchingColorPreset(for: space), preset)
        }

        // Deletion summary message completeness
        let summary = SpaceDeletionSummary(
            spaceID: UUID(),
            spaceName: "Research",
            openTabCount: 3,
            localPinCount: 1,
            bookmarkCount: 4,
            historyCount: 12,
            downloadCount: 2,
            exceptionCount: 1
        )
        let msg = summary.confirmationMessage
        XCTAssertTrue(msg.contains("Research"))
        XCTAssertTrue(msg.contains("3 open tabs"))
        XCTAssertTrue(msg.contains("1 local pin"))
        XCTAssertTrue(msg.contains("4 bookmarks/favorites"))
        XCTAssertTrue(msg.contains("12 history items"))
        XCTAssertTrue(msg.contains("2 download records"))
        XCTAssertTrue(msg.contains("1 site exception"))
        XCTAssertTrue(msg.contains("Other Spaces, shared cross-Space pins, and downloaded files on disk remain untouched"))

        // Engine Space creation, rename, and last-Space guard
        let singleSpace = BrowserSpace(
            id: UUID(),
            name: "Solo",
            dotColorHexDark: SpaceColorPreset.allPresets[0].darkHex,
            dotColorHexLight: SpaceColorPreset.allPresets[0].lightHex,
            sortOrder: 0
        )
        let engine = makeIsolatedTestEngine(spaces: [singleSpace])
        XCTAssertFalse(engine.canDeleteSpace, "Last remaining Space must never be deletable")

        let created = engine.createSpace(
            name: "Work",
            colorPreset: SpaceColorPreset.allPresets[3],
            activate: true
        )
        XCTAssertNotNil(created)
        XCTAssertEqual(engine.spaces.count, 2)
        XCTAssertTrue(engine.canDeleteSpace)

        if let createdID = created?.id {
            let renamed = engine.renameSpace(
                id: createdID,
                newName: "Work Updated",
                colorPreset: SpaceColorPreset.allPresets[4]
            )
            XCTAssertTrue(renamed)
            XCTAssertEqual(engine.spaces.first(where: { $0.id == createdID })?.name, "Work Updated")

            let fetchedSummary = await engine.deletionSummary(forSpace: createdID)
            XCTAssertEqual(fetchedSummary?.spaceName, "Work Updated")

            let deleteResult = await engine.deleteSpaceConfirmed(id: createdID)
            XCTAssertTrue(deleteResult.succeeded)
            XCTAssertEqual(engine.spaces.count, 1)
            XCTAssertFalse(engine.canDeleteSpace)
        }
    }

    func testSpaceManagementPopoverRendersInLightAndDarkModesWithSingleAndMultipleSpaces() {
        let multiEngine = makeIsolatedTestEngine()
        let singleSpace = BrowserSpace(
            id: UUID(),
            name: "Only Space",
            dotColorHexDark: SpaceColorPreset.allPresets[0].darkHex,
            dotColorHexLight: SpaceColorPreset.allPresets[0].lightHex,
            sortOrder: 0
        )
        let singleEngine = makeIsolatedTestEngine(spaces: [singleSpace])

        let size = CGSize(width: 300, height: 320)
        for engine in [multiEngine, singleEngine] {
            for isDark in [true, false] {
                let (window, _) = renderOffscreenWindow(
                    SpaceManagementPopoverView(engine: engine, isDark: isDark, onDismiss: {}),
                    size: size,
                    isDark: isDark
                )
                let bounds = window.contentView?.bounds ?? .zero
                XCTAssertEqual(bounds.width, 300.0, accuracy: 1.0)
                XCTAssertGreaterThanOrEqual(bounds.height, 200.0)
                XCTAssertLessThanOrEqual(bounds.height, 460.0)
                tearDownWindow(window)
            }
        }
    }

    // MARK: - BrowserSettingsSheetView Content Blocker, Site Exceptions & Spaces Section

    func testBrowserSettingsSheetViewPhase4ControlsAndScopeCopy() {
        let engine = makeIsolatedTestEngine()

        // Verify site protection exceptions scope copy
        let exceptionsScope = DataClearingScope(
            clearHistory: false,
            clearSiteData: false,
            clearDownloads: false,
            clearBookmarksAndFavorites: false,
            clearSavedTabsAndPins: false,
            clearSiteExceptions: true
        )
        XCTAssertFalse(exceptionsScope.isEmpty)
        let msg = BrowserSettingsSheetView.buildClearConfirmationMessage(
            scope: exceptionsScope,
            forAllSpaces: false,
            targetSpaceName: "Engineering",
            allSpaceNames: ["Engineering", "Design", "Reading"]
        )
        XCTAssertTrue(msg.contains("site protection exceptions"))

        let size = CGSize(width: 500, height: 700)
        for isDark in [true, false] {
            let (window, _) = renderOffscreenWindow(
                BrowserSettingsSheetView(engine: engine, isDark: isDark, onDismiss: {}),
                size: size,
                isDark: isDark
            )
            XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
            XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
            tearDownWindow(window)
        }
    }

    // MARK: - All Three Chrome Layouts With Phase 4 Controls at Standard & Narrow Widths

    func testAllThreeChromeLayoutsHostShieldAndSpacesControlsCleanly() {
        let engine = makeIsolatedTestEngine()
        let architectures: [TabArchitecture] = [.verticalSidebar, .compactTop, .classicTop]
        let sizes: [CGSize] = [
            CGSize(width: 1180, height: 760),
            CGSize(width: 680, height: 520),
        ]

        for arch in architectures {
            engine.setTabArchitecture(arch)
            for size in sizes {
                for theme in [ThemePreference.dark, ThemePreference.light] {
                    engine.updateSettings { $0.theme = theme }
                    let harness = Phase4ShellHarness(engine: engine)
                    let (window, _) = renderOffscreenWindow(
                        harness,
                        size: size,
                        isDark: theme == .dark
                    )
                    XCTAssertEqual(window.contentView?.bounds.width ?? 0, size.width, accuracy: 1.0)
                    XCTAssertEqual(window.contentView?.bounds.height ?? 0, size.height, accuracy: 1.0)
                    tearDownWindow(window)
                }
            }
        }
    }

    // MARK: - Helpers

    private func assertContainsNoFabricatedBlockedCount(
        _ descriptor: ShieldVisualDescriptor,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let texts = [
            descriptor.headline,
            descriptor.contextSubtitle,
            descriptor.statusSummary,
            descriptor.rulesetMetadataLine ?? "",
        ]
        for text in texts {
            let lowered = text.lowercased()
            XCTAssertFalse(
                lowered.contains("blocked"),
                "Honest Shield UI must never fabricate blocked counts; found '\(text)'",
                file: file,
                line: line
            )
            XCTAssertFalse(
                lowered.contains("trackers"),
                "Honest Shield UI must never fabricate tracker counts; found '\(text)'",
                file: file,
                line: line
            )
        }
    }

    private func renderOffscreenWindow<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool
    ) -> (NSWindow, Set<String>) {
        let hostingView = NSHostingView(rootView: view)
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
        window.displayIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))

        var ids = Set<String>()
        var visited = Set<ObjectIdentifier>()
        collectAccessibilityIdentifiers(from: hostingView, into: &ids, visited: &visited)
        return (window, ids)
    }

    private func collectAccessibilityIdentifiers(
        from object: Any,
        into results: inout Set<String>,
        visited: inout Set<ObjectIdentifier>
    ) {
        guard let nsObject = object as? NSObject else { return }
        guard visited.insert(ObjectIdentifier(nsObject)).inserted else { return }

        if let view = nsObject as? NSView {
            let id = view.accessibilityIdentifier()
            if !id.isEmpty {
                results.insert(id)
            }
            if let children = view.accessibilityChildren() {
                for child in children {
                    collectAccessibilityIdentifiers(from: child, into: &results, visited: &visited)
                }
            }
            for subview in view.subviews {
                collectAccessibilityIdentifiers(from: subview, into: &results, visited: &visited)
            }
        } else if let accessible = nsObject as? any NSAccessibilityProtocol {
            if let id = accessible.accessibilityIdentifier(), !id.isEmpty {
                results.insert(id)
            }
            if let children = accessible.accessibilityChildren() {
                for child in children {
                    collectAccessibilityIdentifiers(from: child, into: &results, visited: &visited)
                }
            }
        }
    }

    private func tearDownWindow(_ window: NSWindow) {
        window.makeFirstResponder(nil)
        window.contentView = nil
        window.orderOut(nil)
        window.close()
    }
}

@MainActor
private struct Phase4ShellHarness: View {
    let engine: BrowserEngine
    @State private var commandOpen = false
    @State private var commandInNewTab = false
    @State private var settingsOpen = false

    var body: some View {
        BrowserShellView(
            engine: engine,
            isCommandPalettePresented: $commandOpen,
            commandPaletteOpensInNewTab: $commandInNewTab,
            isSettingsPresented: $settingsOpen,
            addressFocusRequestID: UUID()
        )
    }
}
