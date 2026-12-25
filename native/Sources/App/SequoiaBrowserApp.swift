import AppKit
import os
import SwiftUI
import WebKit

private enum SequoiaLifecycleSignpost {
    static let log = OSLog(subsystem: "local.sequoia.browser", category: "Lifecycle")
    static let signposter = OSSignposter(logHandle: log)
}

@MainActor
private final class SequoiaAppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var engine: BrowserEngine?
    weak var musicController: MusicController?
    var preferencesStore: PreferencesStore?
    var runtime: RuntimeEnvironment?
    var isRunningTests = false
    private var terminationCoordinator: AppTerminationCoordinator?

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        !(runtime?.isDisposableProfile ?? RuntimeEnvironment.detect().isDisposableProfile)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isRunningTests, let engine else {
            return .terminateNow
        }

        let coordinator: AppTerminationCoordinator
        if let existing = terminationCoordinator {
            coordinator = existing
        } else {
            let prefs = preferencesStore
            let currentRuntime = runtime
            coordinator = AppTerminationCoordinator(
                flushOperation: { [weak engine] timeout in
                    guard let engine else {
                        return TerminationFlushReport(outcome: .succeeded)
                    }
                    return await engine.prepareForTermination(timeoutSeconds: timeout)
                },
                closeOperation: { [weak engine, weak musicController] timeout in
                    musicController?.shutdown()
                    guard let engine else {
                        return TerminationFlushReport(outcome: .succeeded)
                    }
                    let report = await engine.closeStorageForTermination(timeoutSeconds: timeout)
                    if let currentRuntime, case .isolatedProfile = currentRuntime.mode {
                        prefs?.removeIsolatedSuite()
                        let dir = currentRuntime.storageDirectoryURL()
                        try? FileManager.default.removeItem(at: dir)
                    }
                    return report
                },
                discardOperation: { [weak engine] in
                    engine?.discardUnresolvedPersistenceFailures()
                }
            )
            terminationCoordinator = coordinator
        }

        return coordinator.handleApplicationShouldTerminate { shouldTerminate in
            sender.reply(toApplicationShouldTerminate: shouldTerminate)
        }
    }
}

@main
struct SequoiaBrowserApp: App {
    @NSApplicationDelegateAdaptor(SequoiaAppLifecycleDelegate.self)
    private var appDelegate

    @State private var engine: BrowserEngine
    @State private var musicController: MusicController
    @State private var addressFocusRequestID = UUID()
    @State private var isCommandPalettePresented = false
    @State private var commandPaletteOpensInNewTab = false
    @State private var isSettingsPresented = false
    @State private var isDownloadsPresented = false
    @State private var isBookmarksPresented = false
    @State private var isMusicPresented = false

    private let runtime: RuntimeEnvironment
    private let windowState: ShellWindowState
    private let preferencesStore: PreferencesStore?

    init() {
        let initInterval = SequoiaLifecycleSignpost.signposter.beginInterval("AppInit")
        let detected = RuntimeEnvironment.detect()
        self.runtime = detected
        self.windowState = ShellWindowState.initial(for: detected)

        if detected.isRunningTests {
            self.preferencesStore = nil
            let testEngine = BrowserEngine(runtime: detected)
            let testMusic = MusicController(runtime: detected, commandDispatcher: testEngine, enableSystemNowPlaying: false)
            _engine = State(initialValue: testEngine)
            _musicController = State(initialValue: testMusic)
        } else {
            let prefs = PreferencesStore(runtime: detected)
            self.preferencesStore = prefs
            let savedSettings = prefs.loadSettings()

            // A03 & A30: Never block @MainActor with synchronous SQLite I/O at launch,
            // and never silently substitute NoOpBrowserStorage in production.
            let dbURL = BrowserDatabase.defaultDatabaseURL(for: detected)
            let storage = ManagedBrowserStorage(databaseURL: dbURL)
            let contentBlocker = ContentBlockerStore(runtime: detected)

            let createdEngine = BrowserEngine(
                runtime: detected,
                storage: storage,
                contentBlocker: contentBlocker,
                settings: savedSettings
            )
            createdEngine.onSettingsChanged = { updated in
                prefs.saveSettings(updated)
            }
            let createdMusic = MusicController(
                runtime: detected,
                commandDispatcher: createdEngine
            )
            createdEngine.onWebMediaSnapshot = { [weak createdMusic] snapshot in
                createdMusic?.handleWebMediaSnapshot(snapshot)
            }
            createdEngine.onWebMediaCleared = { [weak createdMusic] tabID in
                createdMusic?.clearWebMedia(for: tabID)
            }
            _engine = State(initialValue: createdEngine)
            _musicController = State(initialValue: createdMusic)
        }
        SequoiaLifecycleSignpost.signposter.endInterval("AppInit", initInterval)
    }

    var body: some Scene {
        WindowGroup(windowState.title) {
            SequoiaAppRootView(
                runtime: runtime,
                windowState: windowState,
                engine: engine,
                musicController: musicController,
                isCommandPalettePresented: $isCommandPalettePresented,
                commandPaletteOpensInNewTab: $commandPaletteOpensInNewTab,
                isSettingsPresented: $isSettingsPresented,
                isDownloadsPresented: $isDownloadsPresented,
                isBookmarksPresented: $isBookmarksPresented,
                isMusicPresented: $isMusicPresented,
                addressFocusRequestID: addressFocusRequestID
            )
            .onAppear {
                if !runtime.isRunningTests {
                    SequoiaLifecycleSignpost.signposter.emitEvent("FirstWindowAppear")
                }
            }
            .task {
                appDelegate.isRunningTests = runtime.isRunningTests
                appDelegate.runtime = runtime
                appDelegate.preferencesStore = preferencesStore
                appDelegate.engine = engine
                appDelegate.musicController = musicController
                guard !runtime.isRunningTests else { return }
                let bootInterval = SequoiaLifecycleSignpost.signposter.beginInterval("StorageBootstrap")
                // Phase 4: Prepare native WKContentRuleList BEFORE first restored page load.
                await engine.prepareContentBlockerIfNeeded()
                // A21, A30 & A70: Idempotent one-shot async startup bootstrap & restore
                // (reopening a closed window never overwrites active live tabs).
                await engine.bootstrapStorageAndRestoreSession()
                SequoiaLifecycleSignpost.signposter.endInterval("StorageBootstrap", bootInterval)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .defaultLaunchBehavior(runtime.isRunningTests ? .suppressed : .presented)
        .commands {
            SequoiaBrowserCommands(
                engine: engine,
                onTriggerNewTab: handleNewTabTrigger,
                onToggleCommandPalette: {
                    isSettingsPresented = false
                    isDownloadsPresented = false
                    isBookmarksPresented = false
                    isMusicPresented = false
                    commandPaletteOpensInNewTab = false
                    isCommandPalettePresented.toggle()
                },
                onToggleSettings: {
                    isCommandPalettePresented = false
                    isDownloadsPresented = false
                    isBookmarksPresented = false
                    isMusicPresented = false
                    isSettingsPresented.toggle()
                },
                onToggleDownloads: {
                    isCommandPalettePresented = false
                    isSettingsPresented = false
                    isBookmarksPresented = false
                    isMusicPresented = false
                    isDownloadsPresented.toggle()
                },
                onToggleBookmarks: {
                    isCommandPalettePresented = false
                    isSettingsPresented = false
                    isDownloadsPresented = false
                    isMusicPresented = false
                    isBookmarksPresented.toggle()
                },
                onToggleMusic: {
                    isCommandPalettePresented = false
                    isSettingsPresented = false
                    isDownloadsPresented = false
                    isBookmarksPresented = false
                    isMusicPresented.toggle()
                },
                onFocusAddressBar: {
                    isCommandPalettePresented = false
                    isSettingsPresented = false
                    isDownloadsPresented = false
                    isBookmarksPresented = false
                    isMusicPresented = false
                    addressFocusRequestID = UUID()
                }
            )
        }
    }

    private func handleNewTabTrigger() {
        switch engine.settings.newTabMode {
        case .startPage:
            engine.openNewTab()
        case .commandBar:
            isSettingsPresented = false
            isDownloadsPresented = false
            isBookmarksPresented = false
            isMusicPresented = false
            commandPaletteOpensInNewTab = true
            isCommandPalettePresented = true
        }
    }
}

// MARK: - Native Menu Bar & Keyboard Commands (Contract D, preserving ⌘M Minimize & wiring ⇧⌘M Music)

private struct SequoiaBrowserCommands: Commands {
    let engine: BrowserEngine
    let onTriggerNewTab: () -> Void
    let onToggleCommandPalette: () -> Void
    let onToggleSettings: () -> Void
    let onToggleDownloads: () -> Void
    let onToggleBookmarks: () -> Void
    let onToggleMusic: () -> Void
    let onFocusAddressBar: () -> Void

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                onToggleSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button("New Tab") {
                onTriggerNewTab()
            }
            .keyboardShortcut("t", modifiers: .command)

            Button("New Private Tab") {
                engine.openNewPrivateTab()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            Button("Reopen Closed Tab") {
                engine.reopenClosedTab()
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!engine.canReopenClosedTab)

            Divider()

            Button("Open Command Bar") {
                onToggleCommandPalette()
            }
            .keyboardShortcut("k", modifiers: .command)

            Button("Focus Address Bar") {
                onFocusAddressBar()
            }
            .keyboardShortcut("l", modifiers: .command)

            Divider()

            Button("Close Tab") {
                engine.closeTab()
            }
            .keyboardShortcut("w", modifiers: .command)

            Divider()

            Button("Open Page in Safari") {
                engine.openActivePageInExternalBrowser(preferSafari: true)
            }
            .disabled(!engine.canOpenActivePageExternally)

            Button("Open Page in Default Browser") {
                engine.openActivePageInExternalBrowser(preferSafari: false)
            }
            .disabled(!engine.canOpenActivePageExternally)
        }

        CommandGroup(after: .textEditing) {
            Divider()

            Button("Find…") {
                engine.presentFindBar()
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(engine.activeTab.isStartPage)

            Button("Find Next") {
                engine.findNext()
            }
            .keyboardShortcut("g", modifiers: .command)
            .disabled(!engine.findState.isPresented || engine.findState.query.isEmpty)

            Button("Find Previous") {
                engine.findPrevious()
            }
            .keyboardShortcut("g", modifiers: [.command, .shift])
            .disabled(!engine.findState.isPresented || engine.findState.query.isEmpty)
        }

        CommandMenu("History") {
            Button("Back") {
                engine.goBack()
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!engine.activeTab.effectiveCanGoBack)

            Button("Forward") {
                engine.goForward()
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!engine.activeTab.effectiveCanGoForward)

            Divider()

            Button("Reload Page") {
                engine.reload()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(engine.activeTab.isStartPage)

            Button("Reload Page From Origin") {
                engine.hardReload()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(engine.activeTab.isStartPage)

            Button("Stop Loading") {
                engine.stopLoading()
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(!engine.activeTab.isLoading)

            Divider()

            Button("Bookmarks & History") {
                onToggleBookmarks()
            }
            .keyboardShortcut("b", modifiers: [.command, .option])

            Button("Downloads") {
                onToggleDownloads()
            }
            .keyboardShortcut("l", modifiers: [.command, .option])
        }

        CommandMenu("Bookmarks") {
            Button(engine.isCurrentTabBookmarked ? "Remove Bookmark" : "Bookmark This Page") {
                engine.toggleBookmarkForCurrentTab()
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(engine.activeTab.isStartPage || engine.activeTab.isPrivate || engine.activeTab.url == nil)

            Button("Show Bookmarks & History") {
                onToggleBookmarks()
            }
        }

        CommandMenu("View") {
            Button(engine.settings.sidebarCollapsed ? "Show Sidebar" : "Hide Sidebar") {
                engine.toggleSidebarCollapsed()
            }
            .keyboardShortcut("b", modifiers: .command)

            Button(engine.settings.isTabsOnTop ? "Move Tabs to Side" : "Move Tabs to Top") {
                engine.toggleTabPosition()
            }

            Button("Music Player") {
                onToggleMusic()
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])

            Divider()

            Button("Zoom In") {
                engine.zoomIn()
            }
            .keyboardShortcut("+", modifiers: .command)

            Button("Zoom Out") {
                engine.zoomOut()
            }
            .keyboardShortcut("-", modifiers: .command)

            Button("Actual Size") {
                engine.resetZoom()
            }
            .keyboardShortcut("0", modifiers: .command)
        }

        CommandMenu("Tabs") {
            Button("Duplicate Tab") {
                engine.duplicateTab()
            }

            Button(engine.activeTab.isPinned ? "Unpin Tab" : "Pin Tab") {
                engine.togglePin()
            }
            .disabled(engine.activeTab.isPrivate)

            if let pinID = engine.activeTab.pinID {
                Button("Unshare Pin Across Spaces") {
                    engine.unshareGlobalPin(pinID: pinID)
                }
            } else {
                Button("Share Pin Across Spaces…") {
                    engine.requestSharePinAcrossSpaces(tabID: engine.activeTabID)
                }
                .disabled(!engine.canSharePinAcrossSpaces())
            }

            if engine.hasActivePrivateSession {
                Divider()

                if !engine.activeTab.isPrivate {
                    Button("Return to Private Session (\(engine.privateTabCount))") {
                        engine.switchToActivePrivateSession()
                    }
                }

                Button("Close Private Session") {
                    engine.closeActivePrivateSession()
                }
            }

            Divider()

            Button("Next Tab") {
                engine.selectNextTab()
            }
            .keyboardShortcut(.tab, modifiers: .control)

            Button("Previous Tab") {
                engine.selectPreviousTab()
            }
            .keyboardShortcut(.tab, modifiers: [.control, .shift])

            Divider()

            ForEach(1...9, id: \.self) { index in
                Button(index == 9 ? "Last Tab" : "Tab \(index)") {
                    engine.selectTabAtNumberKey(index)
                }
                .keyboardShortcut(KeyEquivalent(Character("\(index)")), modifiers: .command)
            }
        }
    }
}

// MARK: - Root Container

private struct SequoiaAppRootView: View {
    let runtime: RuntimeEnvironment
    let windowState: ShellWindowState
    let engine: BrowserEngine
    let musicController: MusicController
    @Binding var isCommandPalettePresented: Bool
    @Binding var commandPaletteOpensInNewTab: Bool
    @Binding var isSettingsPresented: Bool
    @Binding var isDownloadsPresented: Bool
    @Binding var isBookmarksPresented: Bool
    @Binding var isMusicPresented: Bool
    let addressFocusRequestID: UUID

    var body: some View {
        if runtime.isRunningTests {
            HostedTestPlaceholderView(state: windowState)
        } else {
            BrowserShellView(
                engine: engine,
                isCommandPalettePresented: $isCommandPalettePresented,
                commandPaletteOpensInNewTab: $commandPaletteOpensInNewTab,
                isSettingsPresented: $isSettingsPresented,
                isDownloadsPresented: $isDownloadsPresented,
                isBookmarksPresented: $isBookmarksPresented,
                musicController: musicController,
                isMusicPresented: $isMusicPresented,
                onToggleMusic: {
                    isCommandPalettePresented = false
                    isSettingsPresented = false
                    isDownloadsPresented = false
                    isBookmarksPresented = false
                    isMusicPresented.toggle()
                },
                addressFocusRequestID: addressFocusRequestID
            )
            .frame(minWidth: 680, minHeight: 500)
        }
    }
}

private struct HostedTestPlaceholderView: View {
    let state: ShellWindowState

    var body: some View {
        Text(state.subtitle)
            .font(.system(size: 12, design: .monospaced))
            .padding(24)
            .frame(minWidth: 320, minHeight: 200)
    }
}
