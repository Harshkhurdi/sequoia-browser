# Free setup for a personal Mac build

Build locally for Apple Silicon and macOS 15 or later. Target macOS 15.0 APIs and test on the owner's actual OS. Use Swift 6 language mode with complete concurrency checks. Xcode and macOS frameworks are Apple-licensed. Local signing and the tools here require no new paid subscription.

## Before Phase 0

1. Apply available compatible macOS and Safari security updates before unrestricted browsing. This app uses the system WebKit.
2. Choose full [Xcode from Apple](https://developer.apple.com/download/all/?q=Xcode%2026.3). [Apple's compatibility table](https://developer.apple.com/xcode/system-requirements) lists Xcode 26.3 for Sequoia 15.6. A newer App Store build may require a newer OS. Use the compatible Apple download, open Xcode once and complete first launch. A free Apple Account may be needed for the download.
3. With Homebrew already installed, the only additional command-line package needed at first is [XcodeGen](https://formulae.brew.sh/formula/xcodegen). Run `brew install xcodegen` if missing. Do not install another copy of Swift, a separate SQLite server, a package manager for JavaScript, or release tooling.
4. Use the following check in Terminal from the repository root. If Xcode has a different name, set `DEVELOPER_DIR` to its Contents/Developer directory first. Keep the same environment in the build shell. This avoids changing the system-wide developer selection.

```bash
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
(
  set -eu
  test "$(uname -m)" = arm64 || { echo "Use an Apple Silicon shell"; exit 1; }
  sw_vers -productVersion
  test -x "$DEVELOPER_DIR/usr/bin/xcodebuild" || { echo "Full Xcode missing at $DEVELOPER_DIR"; exit 1; }
  xcodebuild -version
  xcrun swift --version
  xcrun --sdk macosx --show-sdk-version
  xcrun --find xctrace
  command -v xcodegen || { echo "Install XcodeGen"; exit 1; }
  xcodegen --version
  test -f design-assets/logo-prism-slash.png || test -f design-assets/logo-prism-slash.svg
  echo "Prerequisite check passed"
)
```

A successful `swift --version` alone cannot establish that Xcode works. If preflight fails, identify the failing tool, fix the prerequisite and repeat. Do not spend money or change signing policy to work around it.

## Phase 0 project

Create `native/Sources/App/`, `native/Tests/Smoke/`, `native/Config/` and `native/Resources/`. Add a SwiftUI app entry point and a runnable XCTest or Swift Testing smoke test that exercises app code. Use this [XcodeGen specification](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md) as the starting point for `native/project.yml`. Validate it with the installed version. Configuration files live outside the resource copy phase.

```yaml
name: SequoiaBrowser
options:
  deploymentTarget:
    macOS: "15.0"
settings:
  base:
    SWIFT_VERSION: "6.0"
    SWIFT_STRICT_CONCURRENCY: complete
    ARCHS: arm64
    CODE_SIGN_IDENTITY: "-"
    CODE_SIGN_STYLE: Manual
    DEVELOPMENT_TEAM: ""
targets:
  SequoiaBrowser:
    type: application
    platform: macOS
    sources:
      - path: Sources
      - path: Resources
        buildPhase: resources
    settings:
      base:
        PRODUCT_NAME: SequoiaBrowser
        PRODUCT_BUNDLE_IDENTIFIER: local.sequoia.browser
        ENABLE_APP_SANDBOX: YES
        ENABLE_HARDENED_RUNTIME: YES
    info:
      path: Config/Info.plist
      properties:
        CFBundleDisplayName: Sequoia Browser
        CFBundleIdentifier: $(PRODUCT_BUNDLE_IDENTIFIER)
        CFBundleExecutable: $(EXECUTABLE_NAME)
        CFBundleName: $(PRODUCT_NAME)
        CFBundleShortVersionString: "0.1.0"
        CFBundleVersion: "1"
        CFBundlePackageType: APPL
        LSMinimumSystemVersion: $(MACOSX_DEPLOYMENT_TARGET)
        NSPrincipalClass: NSApplication
        NSHighResolutionCapable: true
    entitlements:
      path: Config/SequoiaBrowser.entitlements
      properties:
        com.apple.security.app-sandbox: true
        com.apple.security.network.client: true
  SequoiaBrowserTests:
    type: bundle.unit-test
    platform: macOS
    sources:
      - path: Tests
    settings:
      base:
        GENERATE_INFOPLIST_FILE: YES
        PRODUCT_BUNDLE_IDENTIFIER: local.sequoia.browser.tests
        TEST_HOST: "$(BUILT_PRODUCTS_DIR)/SequoiaBrowser.app/Contents/MacOS/SequoiaBrowser"
        BUNDLE_LOADER: "$(TEST_HOST)"
    dependencies:
      - target: SequoiaBrowser
schemes:
  SequoiaBrowser:
    build:
      targets:
        SequoiaBrowser: all
    test:
      targets:
        - SequoiaBrowserTests
```

Use Xcode's Sign to Run Locally equivalent. Check the built entitlements. Do not disable signing or use recursive re-signing. Keep the local bundle identifier stable for persistence. Before initializing services, detect test hosting and supply disposable paths and stores. Avoid opening a real browsing session during hosted tests.

**Icon.** Inspect `design-assets/logo-prism-slash.png` with `sips -g pixelWidth -g pixelHeight`. Use its existing square 1024px rendition if suitable. Generate the standard 16, 32, 128, 256 and 512 point PNGs at 1× and 2× in `build/AppIcon.iconset` with `sips -z`, then `iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns` from `native/`. Set `CFBundleIconFile` to `AppIcon` under info properties once the resource exists. If the PNG is unsuitable, render `../design-assets/logo-prism-slash.svg` with free resvg. Verify the resulting app icon. Keep any icon failure separate from the first browser launch.

## Build and test

From the repository root, after preflight and scaffold creation, run the following in Bash. Keep project metadata, lockfile and sources under version control. Exclude DerivedData, signing material, logs, private profiles, user workspace settings and build products. Regenerate after source or configuration changes.

```bash
(
  set -euo pipefail
  cd native
  xcodegen generate
  project=(-project SequoiaBrowser.xcodeproj -scheme SequoiaBrowser -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/build/DerivedData")
  xcodebuild -list -project SequoiaBrowser.xcodeproj
  xcodebuild "${project[@]}" -configuration Debug build
  xcodebuild "${project[@]}" -configuration Debug test
)
```

Check that the intended suites ran with at least one passing test and no unexpected skips. Inspect actual diagnostics. If test host loading fails, inspect the generated scheme, product path and signing before changing app behavior.

## Run the local app

Run in Bash from the repository root after a successful build and test. The following path depends on the explicit `PRODUCT_NAME` above. If it changes, resolve `TARGET_BUILD_DIR` and `FULL_PRODUCT_NAME` from `xcodebuild -showBuildSettings` for the app target.

```bash
(
  set -euo pipefail
  cd native
  xcodebuild -project SequoiaBrowser.xcodeproj -scheme SequoiaBrowser \
    -destination 'platform=macOS,arch=arm64' -configuration Release \
    -derivedDataPath "$PWD/build/DerivedData" build
  app="$PWD/build/DerivedData/Build/Products/Release/SequoiaBrowser.app"
  test -x "$app/Contents/MacOS/SequoiaBrowser"
  codesign --verify --strict --verbose=2 "$app"
  codesign -d --entitlements :- "$app"
  open "$app"
)
```

Verify the window responds, quit normally and reopen from Finder. When the owner is ready, quit the app and copy the verified bundle to a new location in `~/Applications` for stable use. Preserve any existing version. Test the copied build, then confirm relaunch and data continuity across a local rebuild. Avoid changing the default browser.

## Dependencies by phase

Follow [the reuse policy](AGENTS.md#reuse-before-implementation). The [project shortlist](THIRD_PARTY_NOTICES.md#project-shortlist) is a starting point. Keep Phase 0 reproducible with Xcode and XcodeGen alone. Starting in Phase 1, add a compatible free package whenever it solves the feature better than the existing implementation. Avoid duplicate packages that solve the same problem.

1. Compare a project's supported stable release with the built-in capability and the strongest practical alternative. Check license files, tagged manifests including version-specific manifests, release activity, tests, dependencies, advisories and cost. Use the existing toolchain without requiring a macOS upgrade.
2. For Swift packages, put the exact version or immutable revision in the XcodeGen spec. Attach only the required product to its consuming target. Keep test dependencies in SequoiaBrowserTests and tooling outside the app. Review plugins, macros and build scripts before allowing execution. Avoid manual edits to the generated project.
3. Run generation, dependency resolution, clean Debug tests and a Release build. Review the lockfile diff, record the resolved revision and keep Package.resolved in version control. A first dependency fetch can require the network. After caching, test a rebuild and app startup offline. No runtime package fetches or paid accounts.
4. Prefer a maintained package over a source copy. When an isolated source import is justified, keep the original license and required notices, document the upstream revision and local changes, and keep the adapter separate. Confirm no upstream app identifiers, team entitlements, fonts, update feeds or branding enter the build.
5. For upgrades, repeat these checks and retain the previous working revision for rollback. Update [adoption records](THIRD_PARTY_NOTICES.md#adoption-records) in the same change.

### Phase choices

- Phase 0 uses XcodeGen. Phases 1 and 2 evaluate reusable tab, matching and test modules. The design prototype requires no npm step for native development.
- In Phase 1 test HTTPS and loopback first. If a local networking ATS exception is needed, scope it to local access. If ordinary HTTP browsing is required, evaluate [NSAllowsArbitraryLoadsInWebContent](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowsarbitraryloadsinwebcontent) for web content only. Preserve URLSession defaults. Show insecure state and never bypass a TLS failure.
- For uploads, downloads and local music, add `com.apple.security.files.user-selected.read-write` when implementing user-selected files. Use open/save panels, scope access to the selection and balance security-scoped access. See [Apple's sandbox guide](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox).
- Phase 3 adds [GRDB v7.12.1](https://github.com/groue/GRDB.swift/releases/tag/v7.12.1) for persistence. The manifest uses Swift tools 6.1. Add the following top-level entry, then add `- { package: GRDB, product: GRDB }` to the app target's dependencies. Regenerate and resolve with Xcode. Commit the generated `Package.resolved` and verify the exact revision on a fresh build. First resolution needs network access. Keep native browsing functional without a DB server.

```yaml
packages:
  GRDB:
    url: https://github.com/groue/GRDB.swift.git
    exactVersion: "7.12.1"
```

- Phase 4 evaluates maintained filter sources and offline conversion under [the blocking requirements](SECURITY.md#offline-blocking). Phase 5 checks AudioKit alongside AVFoundation and MediaPlayer. Phase 6 reuses Instruments and proven test tools. SwiftLint and SwiftFormat are optional local checks. Restrict them to the native sources and tests, and report which checks ran.
- If distribution is requested later, plan it separately. Do not package a DMG, provision Developer ID, build an updater or enable external releases for personal testing.
