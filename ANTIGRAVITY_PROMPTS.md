# Antigravity prompts for one Mac

Paste one block at a time at the repository root. Use Neon xhigh for the lead and Neon high for specialists. Keep the current subscription and model settings. Read [AGENTS.md](AGENTS.md) for ownership. Start with a clean understanding of current changes. Each prompt includes a stop for review. Never assume that an earlier phase passed.

Each block stands alone. The [reuse policy](AGENTS.md#reuse-before-implementation) and [shortlist](THIRD_PARTY_NOTICES.md#project-shortlist) apply to every task. Include the reuse decision in the review before stopping.

## Prompt 0

```text
Phase 0 only. Work solo as Neon (xhigh). Read AGENTS.md, OPEN_SOURCE_STACK_AND_SETUP.md, ANTIGRAVITY_SOP_AND_REQUIREMENTS.md, SECURITY.md, PRIVACY.md and TESTING.md. Protect all prototype files and pre-existing changes. Keep the current models. No paid services, API keys, Apple membership, publication or distribution.

Before new code, apply AGENTS.md and THIRD_PARTY_NOTICES.md. Search for and reuse the best maintained free open-source solution that passes the Mac, license, privacy and cost checks. Preserve the Sequoia design and Neon (xhigh) lead and Neon (high) specialist assignments. Report what you reused, the evidence and why any custom code is needed.
Use XcodeGen and the existing project template. Inspect upstream examples for macOS schemes, hosted tests and local signing. Record the installed tool version. Keep this first smoke build independent of optional packages. Identify high-value modules worth evaluating in Phase 1 without importing another browser.

Run the setup preflight before scaffolding. Check for a compatible full Xcode using a per-shell DEVELOPER_DIR, the selected SDK, Swift, xctrace, XcodeGen and existing artwork. If a prerequisite is missing, report the exact failure and free remedy. Do not change system settings or claim a build.

With preflight green, create the app only under native/ using the documented project template. Add the main entry point, local window, smallest shared model needed for the smoke test, explicit shared scheme, test host, isolated test setup, icon and local build ignores. Keep GRDB for Phase 3. Build, run a real smoke test, verify app signature and entitlements, launch a local Release app, quit and reopen. Report the actual paths, versions, test totals, warning count and what was observed. Stop before Phase 1.
```

## Prompt 1

```text
Phase 1 only. Follow AGENTS.md, the browser requirements, security, privacy and Phase 1 tests. Check the prior gate. Confirm the actual Neon xhigh lead and Neon high specialists before dispatch. Lead owns the window, shared interfaces, menus and wiring. WebKit-Core owns real URL resolution, delegates, tab store, stable WebKit host and tests. QA-Perf verifies after integration.

Before new code, apply AGENTS.md and THIRD_PARTY_NOTICES.md. Search for and reuse the best maintained free open-source solution that passes the Mac, license, privacy and cost checks. Preserve the Sequoia design and Neon (xhigh) lead and Neon (high) specialist assignments. Report what you reused, the evidence and why any custom code is needed.
Compare public WebKit and Foundation APIs, Swift Collections and compatible modules or tests from Zigzag, Crest and DuckDuckGo. Reuse proven navigation and tab behavior where it fits. Check the exact module in isolation, including required licenses and notices. Keep the stable host and Space boundaries. No upstream branding, extra browser engine, private package or paid signing.

Build the minimal usable browser first. Include full URL editing, back/forward, reload, new, close, reopen, pin, reorder, switching, per-Space stores, keyboard navigation, popup handling and process recovery. Preserve valid GitHub links exactly. Skip all mock destinations and redirects. Keep automatic hibernation off until protected-page checks pass. Exercise the local fixtures and real public pages in COMPATIBILITY.md. Build, test, launch, report actual evidence and stop.
```

## Prompt 2

```text
Phase 2 only. Read AGENTS.md, requirements section 2, contracts A and D, and TESTING.md. Preserve Phase 1. Sequoia-UI builds the sidebar, compact and classic bars, settings, all design tokens and brand marks, Start Page and command palette. WebKit-Core builds in-memory fuzzy search and deduplication. Lead wires the app. QA-Perf checks the live layout change.

Before new code, apply AGENTS.md and THIRD_PARTY_NOTICES.md. Search for and reuse the best maintained free open-source solution that passes the Mac, license, privacy and cost checks. Preserve the Sequoia design and Neon (xhigh) lead and Neon (high) specialist assignments. Report what you reused, the evidence and why any custom code is needed.
Evaluate a maintained local fuzzy matcher such as Fuse before writing a scorer. Verify the selected tag and license. Test Unicode, relevance, deduplication and response time. Evaluate SnapshotTesting for the test target. Use our existing visual tokens, control geometry, layouts and animations for every state.

Match the prototype including Move Tabs to Top, preferred top style, sidebar expansion, keyboard controls and both themes. Preserve real URLs, tab identity, form values, scroll and playing media. Do not add database work yet. Build, test and record reload counts, screenshots with synthetic data and accessibility checks. Stop.
```

## Prompt 3

```text
Phase 3 only. Follow AGENTS.md, storage contract B, SECURITY.md, PRIVACY.md and TESTING.md. Lead adds the exact GRDB release, records its resolved revision and integrates. Storage-Privacy owns migrations, transactional indexes, backups and restore. WebKit-Core owns private sessions, WKDownloadDelegate, find and zoom. Sequoia-UI owns visible controls. QA-Perf verifies after integration.

Before new code, apply AGENTS.md and THIRD_PARTY_NOTICES.md. Search for and reuse the best maintained free open-source solution that passes the Mac, license, privacy and cost checks. Preserve the Sequoia design and Neon (xhigh) lead and Neon (high) specialist assignments. Report what you reused, the evidence and why any custom code is needed.
Use GRDB migrations, transactions and SQLite FTS5 instead of designing another database layer. Check upstream helpers and tests for literal search, concurrency and recovery. Prefer WebKit download and find APIs. Verify the pinned version, private exclusions and both search indexes on the target Mac.

Implement history, editable favorites, bookmarks, selected tabs, active Space, private exclusions and downloads using system save panels. Find needs next, previous and found/no-match. Never invent a count. Test quoted URL queries, Space separation, relaunch, migrations, rollback, private canaries and download handling. Show evidence from the real app and the tests. Stop for the owner's everyday-browsing review.
```

## Prompt 4

```text
Phase 4 only. Follow AGENTS.md, SECURITY.md, PRIVACY.md, THIRD_PARTY_NOTICES.md and TESTING.md. Storage-Privacy selects and validates reusable rules, maintains a small offline fallback and caches WebKit compilation results. WebKit-Core attaches rules before navigation. Sequoia-UI adds shield status, per-site exceptions and Space creation, rename, switch and deletion. Lead integrates. QA-Perf verifies local request counts and actual cookie and storage isolation.

Before new code, apply AGENTS.md and THIRD_PARTY_NOTICES.md. Search for and reuse the best maintained free open-source solution that passes the Mac, license, privacy and cost checks. Preserve the Sequoia design and Neon (xhigh) lead and Neon (high) specialist assignments. Report what you reused, the evidence and why any custom code is needed.
Check an existing licensed WebKit list and compare offline conversion using the official AdGuard SafariConverterLib tool with eligible EasyList and EasyPrivacy inputs. Review the converter, data and generated output separately. Record versions, checksums, notices and lost coverage. If no safe candidate qualifies, document why and retain the tested fallback. Never write a new general-purpose filter parser by default.

Keep the blocker honest about coverage. Use reviewed, pinned filter inputs and offline conversion only. Keep unclear or unlicensed material out of the public repository. No runtime downloads. Test invalid rules and exception reset on navigation. Optional user scripts remain disabled unless explicitly enabled and safety tests pass. Build, test, demonstrate and stop.
```

## Prompt 5

```text
Phase 5 only. Follow AGENTS.md, contracts C and D, SECURITY.md, PRIVACY.md and TESTING.md. Audio-Media owns the four ambient presets, local playback, script and player views. WebKit-Core owns the weak native handler, validation and teardown. Sequoia-UI owns chrome placement. Lead wires commands and source arbitration. QA-Perf checks media playback, private metadata exclusion and cleanup.

Before new code, apply AGENTS.md and THIRD_PARTY_NOTICES.md. Search for and reuse the best maintained free open-source solution that passes the Mac, license, privacy and cost checks. Preserve the Sequoia design and Neon (xhigh) lead and Neon (high) specialist assignments. Report what you reused, the evidence and why any custom code is needed.
Start with existing AVFoundation, MediaPlayer and WebKit capabilities. Compare AudioKit or a focused open-source audio component for any missing DSP before implementing a custom engine. Check real-time safety, local playback, bundle cost and private media handling. Keep the original player visuals and all four presets.

Preserve Command-M for Minimize and use Shift-Command-M for Music. Test actual local files, synthetic web media, unsupported controls and navigation during playback. Revisit safe hibernation only after activity checks are reliable. Build, test, describe unsupported sites and stop.
```

## Prompt 6

```text
Phase 6 only. Follow AGENTS.md, TESTING.md, PERFORMANCE.md and COMPATIBILITY.md. QA-Perf runs local Release benchmarks, 30-tab lifetime checks, offline startup and relaunch tests using a disposable profile. Lead reviews dependencies, storage integrity, permissions, build diagnostics and previous regressions. Route fixes to each file owner, rerun affected checks and the full suite.

Before new code, apply AGENTS.md and THIRD_PARTY_NOTICES.md. Search for and reuse the best maintained free open-source solution that passes the Mac, license, privacy and cost checks. Preserve the Sequoia design and Neon (xhigh) lead and Neon (high) specialist assignments. Report what you reused, the evidence and why any custom code is needed.
Reuse Instruments and established test and lint tools. Audit the actual lockfile, source imports, build scripts, generated filter data and bundled notices against the inventory. Remove unused trial dependencies. Compare measured results with the baseline and confirm local launch without paid services or runtime package downloads.

Produce a signed local .app and verify it opens from Finder on this Mac. Preserve previous builds and personal data. Give the owner the exact app path, a short trial checklist, test totals, measured values, limitations and recovery steps. No DMG, published release, notarization, auto-updater or paid service. Stop for the owner's decision.
```

## Recheck a failed phase

```text
Stay in the current phase. Follow AGENTS.md and preserve all model choices. Reproduce the reported issue with synthetic data, identify the cause and assign the smallest safe fix to its file owner. Add a regression test, rerun build, suite and manual reproduction, report the diff and remaining limits, then stop.

Before new code, apply AGENTS.md and THIRD_PARTY_NOTICES.md. Search for and reuse the best maintained free open-source solution that passes the Mac, license, privacy and cost checks. Preserve the Sequoia design and Neon (xhigh) lead and Neon (high) specialist assignments. Report what you reused, the evidence and why any custom code is needed.
Check the selected upstream version, issues, release notes and tests for an existing fix. Prefer a verified compatible update or an isolated adapter fix. Reproduce before and after, check license and lockfile changes, and document how to roll back.
```
