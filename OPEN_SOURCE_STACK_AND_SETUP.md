# Building Sequoia Browser on macOS

The native target is an Apple Silicon macOS app with a macOS 15.0 deployment target and Swift 6 concurrency checks. The reference environment uses macOS 15.6, Xcode 26.3 and XcodeGen 2.49.1. The deployment target and the minimum macOS version for running Xcode can differ.

## Get the source

```bash
git clone https://github.com/Harshkhurdi/sequoia-browser.git sequoia-browser
cd sequoia-browser
```

If you already have a checkout, open its root instead. Confirm that it contains `native/project.yml` and `native/Sources/`. A prototype-only revision cannot produce the native app. The React prototype is a visual reference and requires no setup for native development.

## Prerequisites

1. Apply available compatible macOS and Safari security updates before unrestricted browsing. This app uses the system WebKit.
2. Choose full [Xcode from Apple](https://developer.apple.com/download/all/?q=Xcode%2026.3). [Apple's compatibility table](https://developer.apple.com/xcode/system-requirements) lists Xcode 26.3 for Sequoia 15.6. A newer App Store build may require a newer OS. Use the compatible Apple download, open Xcode once and complete first launch. A free Apple Account may be needed for the download.
3. The project generator is [XcodeGen](https://formulae.brew.sh/formula/xcodegen). Run `brew install xcodegen` if missing. The test fixtures also require Python 3. Swift comes with Xcode and the app uses the system SQLite library.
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
  python3 --version
  test -f native/project.yml
  test -f design-assets/logo-prism-slash.png || test -f design-assets/logo-prism-slash.svg
  echo "Prerequisite check passed"
)
```

A successful `swift --version` alone cannot establish that Xcode works. If preflight fails, identify the failing tool, fix the prerequisite and repeat. Do not spend money or change signing policy to work around it.

## Project structure

The checked-in `native/project.yml` defines both targets, the shared scheme, signing and the GRDB dependency. Regenerate the project with XcodeGen after changing the specification. Avoid editing the generated Xcode project by hand.

## Build and test

Run these commands from the repository root in the same shell as the prerequisite check. The first build needs network access to fetch the pinned Swift package. Keep the checked-in package lockfile, generated project metadata and shared scheme under version control. Exclude DerivedData, profiles, signing material, logs and application bundles.

```bash
./native/Scripts/run-tests.sh
```

The test runner generates the Xcode project, starts local HTTP fixtures and invokes the Debug test action. A direct test action without the fixture addresses can miss integration coverage. Look for a nonzero test count, review failures and skips, and check the process exit status. The [test guide](TESTING.md) covers additional manual checks.

## Run the local app

After testing, build and verify a locally signed Release app from the repository root. This opens the app in its normal browsing profile. If you already use Sequoia, quit it first and preserve your existing build and data before trying another revision.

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
  codesign -d --entitlements - "$app"
  open "$app"
)
```

The app is at `native/build/DerivedData/Build/Products/Release/SequoiaBrowser.app`. Verify a harmless page, quit normally and reopen from Finder. This build uses local signing. Keep the sandbox, hardened runtime and system security settings enabled.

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
- Phase 3 uses [GRDB v7.12.1](https://github.com/groue/GRDB.swift/releases/tag/v7.12.1) for local storage and full-text search. Verify the version and revision in `Package.resolved` before changing the dependency.
- Phase 4 evaluates maintained filter sources and offline conversion under [the blocking requirements](SECURITY.md#offline-blocking). Phase 5 checks AudioKit alongside AVFoundation and MediaPlayer. Phase 6 reuses Instruments and proven test tools. SwiftLint and SwiftFormat are optional local checks. Restrict them to the native sources and tests, and report which checks ran.
- If distribution is requested later, plan it separately. Do not package a DMG, provision Developer ID, build an updater or enable external releases for personal testing.
