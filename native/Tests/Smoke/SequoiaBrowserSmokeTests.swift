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
    }
}
