# Dependency and rights inventory

The [MIT License](LICENSE) applies to Sequoia’s original code and documentation except where a file specifies different terms. Dependencies, platform frameworks and third-party assets retain their own terms.

## React prototype and artwork

The [native target](native/project.yml) uses sources and resources under `native/`. The [web prototype](package.json) has a separate dependency graph.

| Material | Provenance and terms |
| --- | --- |
| [src/App.tsx](src/App.tsx) | The prototype entry point carries the [Apache License 2.0](LICENSES/Apache-2.0.txt). Its header was present when the file first entered the project. Subsequent Sequoia edits integrated music playback, settings and tab layout switching. Preserve the file notice and include the license with redistributions of this file. |
| [Lucide React](https://github.com/lucide-icons/lucide/tree/0.546.0) | The React components import `lucide-react`. The declared range starts at 0.546.0. See the [Lucide and Feather notices](#lucide-and-feather-notices) for the ISC and MIT terms. |
| [Web dependencies](package.json) | React, React DOM, Tailwind CSS, Vite and other declared packages are separate from the Swift package resolution. There is no committed JavaScript lockfile. Before distributing a web build, verify the actual resolved packages, bundled code and applicable notices. A manifest entry alone does not establish inclusion. |
| [Design assets](design-assets/) and [prototype images](src/assets/images/) | See the [artwork inventory](ARTWORK.md) for the owner’s statement, Google AI metadata, verified image matches, logo sources, UI previews and outstanding checks. |

## Native components and development tools

| Component | Role and terms |
| --- | --- |
| [Swift](https://www.swift.org/about/) | Open-source language and compiler |
| [Xcode and the Apple SDKs](https://www.apple.com/legal/sla/docs/xcode.pdf) | Apple-licensed tools and system frameworks. Use local signing. No paid membership for this workflow |
| [WebKit](https://webkit.org/licensing-webkit/) | System WKWebView, WebKit includes LGPL and BSD components. Do not bundle a separate engine |
| [SQLite](https://www.sqlite.org/copyright.html) | Public-domain system SQLite with FTS5 |
| [GRDB.swift](https://github.com/groue/GRDB.swift/tree/v7.12.1) | Native runtime dependency, MIT. See the [full notice](#grdbswift-license) below |
| [XcodeGen](https://github.com/yonaskolb/XcodeGen) | MIT, build tool only |
| [SwiftLint](https://github.com/realm/SwiftLint), [SwiftFormat](https://github.com/nicklockwood/SwiftFormat) | Optional MIT development tools |
| [resvg](https://github.com/linebender/resvg) | Optional MPL-2.0 icon rendering tool |

Keep a record of source URL, pinned version, license, copyright, required notices, usage and local modifications for each new dependency or asset. Do not bundle the React demo, node_modules, secrets, third-party fonts, screenshots or demo content in the executable. Verify brand, wallpaper and album artwork rights separately. Use system fonts through system APIs.

## Project shortlist

Use this list to start the [reuse evaluation](AGENTS.md#reuse-before-implementation). These are evaluation candidates. Listing a project here does not add it to the app. The version links identify examples for inspection. Recheck maintenance, unresolved issues, security advisories, the exact source license and target compatibility when adopting or upgrading. A newer release or a better-supported alternative can win on current evidence.

| Phase | Upstream candidate | What to evaluate |
| --- | --- | --- |
| 0 | [XcodeGen](https://github.com/yonaskolb/XcodeGen) · MIT | Generate the project, shared scheme and test target from the existing template. Record the installed version. |
| 1 | [Swift Collections](https://github.com/apple/swift-collections/tree/1.7.8) · Apache 2.0 with Swift runtime exception | OrderedCollections for stable tab order when standard types become unwieldy. Inspect the [Swift 6.2 manifest](https://github.com/apple/swift-collections/blob/1.7.8/Package@swift-6.2.swift) and confirm actual resolution under Xcode 26.3. |
| 2 | [Fuse](https://github.com/krisk/fuse-swift) | Test local fuzzy matching, Unicode, ranking and latency. The [legacy 1.4.0 license](https://github.com/krisk/fuse-swift/blob/1.4.0/LICENSE) is MIT. The rewritten main line lists Apache 2.0. Check the exact stable tag, API and maintenance before selection. |
| 2 and 6 | [SnapshotTesting](https://github.com/pointfreeco/swift-snapshot-testing/tree/1.19.7) · MIT | Test-only comparison of deterministic chrome in light and dark mode. Inspect build cost and keep testing libraries out of the app. |
| 3 | [GRDB.swift](https://github.com/groue/GRDB.swift/tree/v7.12.1) · MIT | Use the existing migration, transaction and full-text search facilities. Test on the system SQLite build. |
| 4 | [AdGuard SafariConverterLib](https://github.com/AdguardTeam/SafariConverterLib/tree/v4.3.4) · GPLv3 and [EasyList / EasyPrivacy terms](https://easylist.to/pages/licence.html) | Evaluate the official offline converter and properly licensed lists for WKContentRuleList. Inspect converter, source lists, exceptions and generated data separately. Keep build tools outside the app. |
| 5 | [AudioKit](https://github.com/AudioKit/AudioKit/tree/5.7.2) · MIT | Evaluate only the audio processing the built-in frameworks do not already cover. Check each additional DSP module's license, CPU and real-time behavior. |
| 6 | [SwiftLint](https://github.com/realm/SwiftLint) and [SwiftFormat](https://github.com/nicklockwood/SwiftFormat) · MIT | Optional native checks. Reuse mature tools for analysis and formatting without changing the prototype. |

### Browser implementations worth studying

- [Zigzag](https://github.com/ZigaoWang/zigzag) includes [tab algorithms](https://github.com/ZigaoWang/zigzag/blob/main/Zigzag/Tabs/TabTree.swift), sleep policy and command search. Its full build specifies Xcode 27. Evaluate individual compatible modules and tests under their exact licenses. Retain applicable Apache 2.0 attribution and NOTICE material. Exclude its name, logo and app icon.
- [Crest](https://github.com/crest-browser/Crest) is useful for Spaces and session behavior. Its WebKit configuration also embeds a .NET core. Inspect MPL 2.0 obligations before any file reuse. Avoid adding another runtime or Chromium for these features.
- [DuckDuckGo Apple Browsers](https://github.com/duckduckgo/apple-browsers) provides examples of WebKit integration, permissions and privacy tests. Review individual Apache 2.0 sources. Exclude the private Duck Sans dependency, proprietary assets, production services and team signing configuration.

## Filter candidates

Evaluation only. This inventory grants no permission to import lists. Follow [the filter checks](AGENTS.md#ad-blocking-and-tracking-protection) for every revision.

| Candidate | Evidence and decision still required |
| --- | --- |
| EasyList and EasyPrivacy | The [upstream policy](https://easylist.to/pages/licence.html) offers GPL version 3 or later **or** CC BY-SA 3.0 Unported or later by default, subject to exceptions. Upstream identifies “The EasyList authors (https://easylist.to/)” for attribution. Check the selected files, all includes and any external subscriptions separately. Document the chosen route, modifications, notices and downstream obligations before use. |
| AdGuard SafariConverterLib v4.3.4 | The [tagged license](https://github.com/AdguardTeam/SafariConverterLib/blob/v4.3.4/LICENSE) is GPLv3. Review the [dependencies](https://github.com/AdguardTeam/SafariConverterLib/blob/v4.3.4/Package.swift) at their resolved revisions. Evaluate offline use separately from embedding or distributing the tool. |
| Converted WebKit rules | Review the content of the result under the input terms and [GPLv3 section 2](https://opensource.org/license/gpl-3-0) where relevant. Inspect any copied converter material. Document the basis for redistribution of the actual output. No list or output license has been selected here. |

For each batch record the input URLs, revisions, SHA-256 values, exceptions, license choices, transformation steps, output paths and hashes, notices, source availability, tests, reviewer, date and rollback in the adoption records or a linked manifest.

## Adoption records

The [Swift package lockfile](native/SequoiaBrowser.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) pins GRDB.swift as the sole external Swift package. Its MIT notice appears below. Include that notice with any distributed app that incorporates GRDB. Add a record for each adopted tool, package, copied module, test fixture, asset or data set when it enters the project.

### Phase 0 · XcodeGen (Build Tool Only)

- **Identity:** Phase 0; project, shared scheme, Info.plist, and entitlements generation from `native/project.yml`; upstream [https://github.com/yonaskolb/XcodeGen](https://github.com/yonaskolb/XcodeGen); exact installed tag/version `2.49.1` (Homebrew formula `xcodegen` from `https://github.com/yonaskolb/XcodeGen/archive/refs/tags/2.49.1.tar.gz`); affected paths `native/project.yml`, `native/SequoiaBrowser.xcodeproj/`, `native/Config/Info.plist`, `native/Config/SequoiaBrowser.entitlements`; owner: Lead.
- **Scope:** Build tool only (not linked or bundled into `SequoiaBrowser.app` or `SequoiaBrowserTests.xctest`); no runtime transitive packages and no Xcode build plugins.
- **Rights:** MIT License (copyright Yonas Kolb and contributors at tag `2.49.1`); build-time invocation only, no upstream source copied into the repository.
- **Verification:** Evaluated against hand-maintained `.xcodeproj` files and SwiftPM-only executables (SwiftPM cannot natively bundle a macOS `.app` with `Info.plist`, `AppIcon.icns`, sandbox entitlements, and hosted `XCTest` targets cleanly without Xcode project metadata). Free local Homebrew installation; verified on Apple Silicon (`arm64`), macOS 15.6, Xcode 26.3 (`17C529`), macOS SDK 26.2, Swift 6.2.4; zero runtime bundle cost (`SequoiaBrowser.app` is 708 KiB allocated / 712,767 logical bytes) and zero network access during generation, build, test, or launch.
- **Maintenance:** Homebrew `xcodegen` / GitHub releases; reviewed `2026-12-22`; rollback: retain or regenerate `native/SequoiaBrowser.xcodeproj` from `native/project.yml` or revert the Phase 0 scaffold commit.

### Phase 0 · Finder App Icon Provenance

- **Identity:** Phase 0; Finder/Dock application icon `native/Resources/AppIcon.icns`; generated locally from the project image `design-assets/logo-prism-slash.png` (`1024×1024` RGBA PNG) using Apple system tools `sips` and `iconutil`; owner: Lead.
- **Scope:** App bundle resource (`SequoiaBrowser.app/Contents/Resources/AppIcon.icns`, referenced by `CFBundleIconFile = AppIcon`).
- **Rights:** The owner confirms a project design. The [artwork inventory](ARTWORK.md) documents the source match and limits of this review. The icon build uses no third-party icon pack or `resvg` dependency.
- **Intentional mark comparison (`16pt`, `52pt`, `512pt`):** `design-assets/logo-prism-slash.svg` (`M44 26L76 26L56 76L24 76Z` + `M59 42L82 42L68 76L45 76Z`, rim stops `0.28/0.04/0.24`) is slightly more inset than the in-app `BrandLogo.tsx` mark (`M44 24L77 24L56 76L23 76Z` + `M59 41L83 41L69 76L45 76Z`, rim stops `0.32/0.06/0.28`) to maintain optical balance inside the macOS Finder squircle at 512pt while keeping 16pt/52pt in-app legibility sharp.

### Phase 3 · GRDB.swift (Runtime Persistence & SQLite FTS5)

- **Identity:** Phase 3 (re-verified in Phase 3.1); local SQLite persistence, WAL DatabasePool, DatabaseMigrator (`v1`–`v3`), transactional FTS5 search indexes, and crash-safe session storage; upstream [https://github.com/groue/GRDB.swift](https://github.com/groue/GRDB.swift); exact tag `v7.12.1`, resolved commit `ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d`; affected paths `native/project.yml`, `native/SequoiaBrowser.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`, `native/Sources/Storage/`; owner: Lead (dependency & integration), Storage-Privacy (schema & queries).
- **Scope:** Runtime library (`GRDB` product attached to `SequoiaBrowser` target only); zero transitive external Swift packages and zero build plugins. Uses Apple's system SQLite with FTS5.
- **Rights:** MIT License (`Copyright (C) 2015-2025 Gwendal Roué`); upstream `LICENSE` verified in resolved checkout `GRDB.swift/LICENSE`; no source modifications.
- **Verification:** Selected per `OPEN_SOURCE_STACK_AND_SETUP.md` and Storage Contract B over raw C `sqlite3` wrappers or SwiftData/CoreData (which lack direct SQLite FTS5 control, explicit WAL/FK connection hooks, and deterministic corrupt-DB handling). Verified free local resolution under Xcode 26.3 (`17C529`), macOS 15.6 arm64, Swift 6.2.4 strict concurrency, and App Sandbox; lockfile preserved across `xcodegen generate`; zero runtime network calls.
- **Maintenance:** GitHub releases `groue/GRDB.swift`; reviewed `2026-12-22`; rollback: revert `native/project.yml`, `Package.resolved`, and `native/Sources/Storage/` to `checkpoint/phase-2` (`a7d4a22`).

### Phase 3.1 · Open-Source Reuse & Upstream Browser Audit (No Additional Runtime Packages Adopted)

The following shortlist and browser-compatibility candidates were evaluated on this Mac (`arm64`, macOS 15.6, Xcode 26.3, Swift 6.2.4) during Phase 3.1 (A38 & A39) and **retained as evaluated/not imported** so the Release bundle stays minimal (`13.19 MiB`) with zero test frameworks or prerelease runtime packages:

- **Fuzzy matching (`krisk/fuse-swift`):** Audited tag `1.4.0` (`26ba868691b2d8b7bf2b1322951eb591be70ccca`, MIT, legacy Swift 4/5 without Swift 6 strict concurrency) and prerelease `2.0.0-rc.1` (`b64bad5521e6332269b87b593af318d0ef7207bc`, Apache-2.0, Swift 6.0 clean — built and verified locally in a disposable checkout: 253/253 tests passed, 4 skipped). **Decision:** Retain system SQLite FTS5 (`unicode61` via GRDB.swift `v7.12.1`) + custom `CommandSearchEngine` because `2.0.0-rc.1` is still an unreleased RC and our existing pipeline already hits sub-millisecond in-memory ranking (`0.99 ms` median) and meets the 10k-history/1k-bookmark search budget with zero additional runtime dependency or Apache-2.0 NOTICE obligation. Re-evaluate after `2.0.0` stable GA.
- **Ordered collections (`apple/swift-collections`):** Audited tag `1.7.8` (`c423e344e9d88520855da70b8e51c38624895e8b`, Apache-2.0 with Swift runtime exception). **Decision:** Retain Swift standard library collections (`[BrowserTab]`, `Set<UUID>`, dictionaries) because `TabStore` operates cleanly on bounded tab arrays with deterministic pin-group normalization and zero measurable bottleneck.
- **Visual snapshot testing (`pointfreeco/swift-snapshot-testing`):** Audited tags up to `1.9.0` / `main` (`0c6380dd46cd45e00f2bf87cf6002f3478e84452`, MIT). **Decision:** Retain zero-dependency AppKit `NSBitmapImageRep` 2x Retina capture + verified PNG IHDR + `capture-manifest.json` harness in `SequoiaBrowserTests` so zero third-party test packages enter `Package.resolved` or the Release bundle (`TEST_ARTIFACTS_IN_APP = []`).
- **Upstream WebKit browsers (behavioral reference only — zero source imported):** Studied `duckduckgo/apple-browsers` (`1c4aee2a5a3f`, Apache-2.0 — `WKWebViewConfigurationExtensions.swift`, `UserAgent.swift`, `PopupBlockingConfiguration.swift`), `mozilla-mobile/firefox-ios` (`26b2082df1dd`, MPL-2.0), Orion release notes & feedback `#5395`/`#7103` (proprietary behavioral reference only), `ZigaoWang/zigzag` (Apache-2.0, requires Xcode 27), and `crest-browser/Crest` (MPL-2.0, embeds .NET Core). Applied public Apple WebKit configuration patterns (`applicationNameForUserAgent`, `isElementFullscreenEnabled`, `allowsAirPlayForMediaPlayback`, blank popup lifecycle, opener focus return) directly in `Sources/WebKit/` without importing third-party branding, UI, private dependencies, or browser-spoofing code.

### Browser source comparison

A targeted review of [Sequoia at 0b47279](https://github.com/Harshkhurdi/sequoia-browser/tree/0b47279d44db8b5b22bb91aa41718efbe5258883/native) compared 45 native Swift source and test files with 18 selected upstream Swift files. The overlaps reviewed were WebKit delegate signatures, standard initializer boilerplate and common Swift expressions. The comparison found no distinctive copied implementation in this sample. It cannot establish the origin of every line.

| Reference | Files sampled | Area |
| --- | ---: | --- |
| [duckduckgo/apple-browsers](https://github.com/duckduckgo/apple-browsers/tree/1c4aee2a5a3f43c643f32f83b6259f238e8a8f16) | 5 | WebKit configuration, user agent, UI delegation and popups |
| [mozilla-mobile/firefox-ios](https://github.com/mozilla-mobile/firefox-ios/tree/26b2082df1ddcf0ac4b02ca57708baebf7b71e93) | 4 | Web view delegates, tabs and user agent |
| [ZigaoWang/zigzag](https://github.com/ZigaoWang/zigzag/tree/edc0975662545dbd5ff1f297a8984512fbc12f51) | 5 | Tab management, sleep policy, tree storage and web view |
| [crest-browser/Crest](https://github.com/crest-browser/Crest/tree/025bf702947968fe27d8f8a3fe2329b63ad673e5) | 4 | Spaces, session recovery, popups and website store cleanup |

Orion was a behavioral reference only. The comparison did not cover its implementation.

### Recording future reuse

| Field | Required evidence |
| --- | --- |
| Identity | Phase, purpose, upstream URL, exact tag and resolved commit, affected paths and owner |
| Scope | Runtime, build, test or data only, plus transitive packages and any build plugins |
| Rights | License and copyright at that revision, attribution, NOTICE and license file locations, modifications, source or share-alike requirements if applicable |
| Verification | Alternatives considered, reason chosen, no-cost local path, Mac test results, package footprint and any network access |
| Maintenance | Update source, review date, upstream changes, regression test and rollback steps |

For blocking data, record the input revision, checksum, conversion command, converter revision, output checksum and license assessment. EasyList's general terms allow a choice of GPL or Creative Commons Attribution-ShareAlike subject to exceptions. Check each list and external inclusion individually. If rights or usage are unclear, keep the data out of the public repository and use the reviewed fallback. Never assume that a public repository or a high star count grants permission.

## Lucide and Feather notices

Reproduced from the [Lucide 0.546.0 license](https://github.com/lucide-icons/lucide/blob/0.546.0/LICENSE). Confirm the version used in any distributed web build.

```text
ISC License

Copyright (c) for portions of Lucide are held by Cole Bemis 2013-2023 as part of Feather (MIT). All other copyright (c) for Lucide are held by Lucide Contributors 2025.

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

---

The MIT License (MIT) (for portions derived from Feather)

Copyright (c) 2013-2023 Cole Bemis

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## GRDB.swift license

The following notice is reproduced from [GRDB.swift v7.12.1](https://github.com/groue/GRDB.swift/blob/v7.12.1/LICENSE).

> Copyright (C) 2015-2025 Gwendal Roué

> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

> The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
