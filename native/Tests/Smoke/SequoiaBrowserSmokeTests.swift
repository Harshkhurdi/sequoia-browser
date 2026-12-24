import Foundation
import XCTest
@testable import SequoiaBrowser

final class SequoiaBrowserSmokeTests: XCTestCase {
    func testHostedAppIdentityMatchesConfiguration() {
        let actual = AppIdentity.from(bundle: .main)

        XCTAssertEqual(actual, AppIdentity.expected)
        XCTAssertEqual(Bundle.main.bundleIdentifier, "local.sequoia.browser")
        XCTAssertNotNil(
            Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
            "Expected compiled AppIcon.icns inside the app bundle Resources"
        )
    }

    func testHostedTestEnvironmentIsDetectedAndIsolated() throws {
        let sessionID = UUID()
        let runtime = RuntimeEnvironment.detect(sessionID: sessionID)

        XCTAssertTrue(runtime.isRunningTests)
        XCTAssertEqual(runtime.mode, .hostedTest(sessionID: sessionID))

        let storageURL = runtime.storageDirectoryURL()
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        XCTAssertTrue(
            storageURL.standardizedFileURL.path.hasPrefix(tempRoot),
            "Hosted test storage path must remain inside temporaryDirectory"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: storageURL.path),
            "Detecting test runtime should not create files on disk"
        )

        let suiteName = runtime.userDefaultsSuiteName
        XCTAssertEqual(suiteName, "local.sequoia.browser.tests.\(sessionID.uuidString)")

        let prefsFileURL = try XCTUnwrap(runtime.preferencesFileURL())
        XCTAssertTrue(
            prefsFileURL.standardizedFileURL.path.hasPrefix(tempRoot),
            "Hosted test preferences file must remain strictly inside temporaryDirectory"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: prefsFileURL.path),
            "Detecting test runtime should not create preferences file on disk"
        )

        let disposableSeeds = BrowserSpace.makeDisposableTestSeeds()
        XCTAssertEqual(disposableSeeds.count, 3)
        for seed in disposableSeeds {
            XCTAssertFalse(
                BrowserSpace.productionSeedIDs.contains(seed.id),
                "Disposable test Space seeds must never reuse production Space UUIDs"
            )
        }
    }

    func testStandardModeResolvesSandboxedApplicationSupportPath() {
        let fakeAppSupport = URL(fileURLWithPath: "/tmp/sequoia-app-support-check", isDirectory: true)
        let runtime = RuntimeEnvironment.detect(
            environment: [:],
            hasXCTestClass: false
        )

        XCTAssertFalse(runtime.isRunningTests)
        XCTAssertEqual(runtime.mode, .standard)
        XCTAssertNil(runtime.userDefaultsSuiteName)
        XCTAssertNil(runtime.preferencesFileURL())

        let resolved = runtime.storageDirectoryURL(applicationSupportDirectory: fakeAppSupport)
        XCTAssertEqual(
            resolved,
            fakeAppSupport.appendingPathComponent("local.sequoia.browser", isDirectory: true)
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: resolved.path),
            "Resolving standard storage path must not create directories as a side effect"
        )
    }

    func testInitialShellWindowStateReflectsRuntimeMode() {
        let testRuntime = RuntimeEnvironment.detect()
        let testState = ShellWindowState.initial(for: testRuntime)
        XCTAssertEqual(testState.title, "Sequoia Browser")
        XCTAssertTrue(testState.isIsolatedTestHost)

        let standardRuntime = RuntimeEnvironment(mode: .standard, identity: .expected)
        let standardState = ShellWindowState.initial(for: standardRuntime)
        XCTAssertEqual(standardState.title, "Sequoia Browser")
        XCTAssertFalse(standardState.isIsolatedTestHost)

        // A85: Verify opt-in --disposable-profile isolation never touches personal container paths.
        let disposableID = UUID()
        let disposableRuntime = RuntimeEnvironment.detect(
            environment: [:],
            arguments: ["SequoiaBrowser", "--disposable-profile"],
            hasXCTestClass: false,
            sessionID: disposableID
        )
        XCTAssertEqual(disposableRuntime.mode, .isolatedProfile(sessionID: disposableID))
        XCTAssertFalse(disposableRuntime.isRunningTests)
        XCTAssertTrue(disposableRuntime.isDisposableProfile)
        let tempRoot = FileManager.default.temporaryDirectory.standardizedFileURL.path
        XCTAssertTrue(disposableRuntime.storageDirectoryURL().standardizedFileURL.path.hasPrefix(tempRoot))
        XCTAssertNotNil(disposableRuntime.preferencesFileURL())
    }

    // MARK: - A73 & A84 Bounded Application Termination Coordinator Tests

    @MainActor
    func testTerminationCoordinatorNormalQuitSucceedsFastAndClosesStorage() async {
        var flushCount = 0
        var closeCount = 0
        var promptCount = 0

        let coordinator = AppTerminationCoordinator(
            timeoutSeconds: 2.0,
            closeTimeoutSeconds: 1.0,
            flushOperation: { _ in
                flushCount += 1
                return TerminationFlushReport(outcome: .succeeded)
            },
            closeOperation: { _ in
                closeCount += 1
                return TerminationFlushReport(outcome: .succeeded)
            },
            promptOperation: { _, _ in
                promptCount += 1
                return .cancelQuit
            }
        )

        let shouldTerminate = await coordinator.runTerminationSequence()
        XCTAssertTrue(shouldTerminate)
        XCTAssertEqual(flushCount, 1)
        XCTAssertEqual(closeCount, 1)
        XCTAssertEqual(promptCount, 0)
        XCTAssertEqual(coordinator.lastReport?.outcome, .succeeded)
        XCTAssertEqual(coordinator.lastCloseReport?.outcome, .succeeded)
    }

    @MainActor
    func testTerminationCoordinatorCoalescesRepeatedQuitRequestsWithoutDuplicatePrompts() async {
        var flushCount = 0
        var closeCount = 0
        var replyResults: [Bool] = []

        let coordinator = AppTerminationCoordinator(
            timeoutSeconds: 2.0,
            closeTimeoutSeconds: 1.0,
            flushOperation: { _ in
                flushCount += 1
                try? await Task.sleep(for: .milliseconds(80))
                return TerminationFlushReport(outcome: .succeeded)
            },
            closeOperation: { _ in
                closeCount += 1
                return TerminationFlushReport(outcome: .succeeded)
            },
            promptOperation: { _, _ in .cancelQuit }
        )

        let r1 = coordinator.handleApplicationShouldTerminate { replyResults.append($0) }
        let r2 = coordinator.handleApplicationShouldTerminate { replyResults.append($0) }
        let r3 = coordinator.handleApplicationShouldTerminate { replyResults.append($0) }

        XCTAssertEqual(r1, .terminateLater)
        XCTAssertEqual(r2, .terminateLater)
        XCTAssertEqual(r3, .terminateLater)
        XCTAssertTrue(coordinator.isTerminationInProgress)

        let deadline = Date().addingTimeInterval(3.0)
        while coordinator.isTerminationInProgress && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }

        XCTAssertFalse(coordinator.isTerminationInProgress)
        XCTAssertEqual(flushCount, 1, "Repeated quit presses must coalesce into a single flush")
        XCTAssertEqual(closeCount, 1)
        XCTAssertEqual(replyResults, [true])
    }

    @MainActor
    func testTerminationCoordinatorRetriesFailedWriteAndHonorsCancelOrQuitWithoutSaving() async {
        // 1. Busy/disk error recovers on Retry Save & Quit.
        do {
            var attempts = 0
            var closeCount = 0
            var promptedAttempts: [Int] = []
            let coordinator = AppTerminationCoordinator(
                timeoutSeconds: 2.0,
                closeTimeoutSeconds: 1.0,
                flushOperation: { _ in
                    attempts += 1
                    if attempts == 1 {
                        return TerminationFlushReport(
                            outcome: .failed(reasons: ["SQLITE_BUSY: database is locked"]),
                            pendingOperationsRemaining: 1
                        )
                    }
                    return TerminationFlushReport(outcome: .succeeded)
                },
                closeOperation: { _ in
                    closeCount += 1
                    return TerminationFlushReport(outcome: .succeeded)
                },
                promptOperation: { report, retryAttempt in
                    promptedAttempts.append(retryAttempt)
                    XCTAssertTrue(report.userFacingMessage.contains("SQLITE_BUSY"))
                    return .retrySaveAndQuit
                }
            )
            let result = await coordinator.runTerminationSequence()
            XCTAssertTrue(result)
            XCTAssertEqual(attempts, 2)
            XCTAssertEqual(promptedAttempts, [0])
            XCTAssertEqual(closeCount, 1)
        }

        // 2. Cancel keeps app open without closing storage.
        do {
            var closeCount = 0
            let coordinator = AppTerminationCoordinator(
                timeoutSeconds: 2.0,
                closeTimeoutSeconds: 1.0,
                flushOperation: { _ in
                    TerminationFlushReport(outcome: .timedOut(pendingCount: 2), pendingOperationsRemaining: 2)
                },
                closeOperation: { _ in
                    closeCount += 1
                    return TerminationFlushReport(outcome: .succeeded)
                },
                promptOperation: { report, _ in
                    XCTAssertTrue(report.userFacingMessage.contains("timed out"))
                    return .cancelQuit
                }
            )
            let result = await coordinator.runTerminationSequence()
            XCTAssertFalse(result)
            XCTAssertEqual(closeCount, 0, "Cancelling quit must keep storage open")
        }

        // 3. Degraded storage with Quit Without Saving discards pending failures, closes cleanly, and exits.
        do {
            var closeCount = 0
            var discardCount = 0
            let coordinator = AppTerminationCoordinator(
                timeoutSeconds: 2.0,
                closeTimeoutSeconds: 1.0,
                flushOperation: { _ in
                    TerminationFlushReport(
                        outcome: .degradedStorage(reason: "Read-only filesystem"),
                        pendingOperationsRemaining: 1
                    )
                },
                closeOperation: { _ in
                    closeCount += 1
                    return TerminationFlushReport(outcome: .succeeded)
                },
                discardOperation: { discardCount += 1 },
                promptOperation: { report, _ in
                    XCTAssertTrue(report.userFacingMessage.contains("Read-only filesystem"))
                    return .quitWithoutSaving
                }
            )
            let result = await coordinator.runTerminationSequence()
            XCTAssertTrue(result)
            XCTAssertEqual(discardCount, 1)
            XCTAssertEqual(closeCount, 1)
        }

        // 4. A84: Explicit close failure surfaces prompt and recovers on Retry Save & Quit.
        do {
            var closeAttempts = 0
            var promptedReasons: [String] = []
            let coordinator = AppTerminationCoordinator(
                timeoutSeconds: 2.0,
                closeTimeoutSeconds: 1.0,
                flushOperation: { _ in TerminationFlushReport(outcome: .succeeded) },
                closeOperation: { _ in
                    closeAttempts += 1
                    if closeAttempts == 1 {
                        return TerminationFlushReport(
                            outcome: .failed(reasons: ["SQLITE_BUSY during close"]),
                            pendingOperationsRemaining: 1
                        )
                    }
                    return TerminationFlushReport(outcome: .succeeded)
                },
                promptOperation: { report, _ in
                    promptedReasons.append(report.userFacingMessage)
                    return .retrySaveAndQuit
                }
            )
            let result = await coordinator.runTerminationSequence()
            XCTAssertTrue(result)
            XCTAssertEqual(closeAttempts, 2)
            XCTAssertEqual(promptedReasons.count, 1)
            XCTAssertTrue(promptedReasons[0].contains("SQLITE_BUSY during close"))
        }

        // 5. Permanent failures cannot spin into an infinite retry loop.
        do {
            var flushAttempts = 0
            var promptCalls = 0
            let coordinator = AppTerminationCoordinator(
                timeoutSeconds: 2.0,
                closeTimeoutSeconds: 1.0,
                flushOperation: { _ in
                    flushAttempts += 1
                    return TerminationFlushReport(
                        outcome: .failed(reasons: ["Simulated permanent I/O error"]),
                        pendingOperationsRemaining: 1
                    )
                },
                closeOperation: { _ in TerminationFlushReport(outcome: .succeeded) },
                promptOperation: { _, retryAttempt in
                    promptCalls += 1
                    return retryAttempt <= AppTerminationCoordinator.maxRetryAttempts ? .retrySaveAndQuit : .cancelQuit
                }
            )
            let result = await coordinator.runTerminationSequence()
            XCTAssertFalse(result)
            XCTAssertEqual(flushAttempts, AppTerminationCoordinator.maxRetryAttempts + 1)
            XCTAssertEqual(promptCalls, AppTerminationCoordinator.maxRetryAttempts + 2)
        }
    }
}
