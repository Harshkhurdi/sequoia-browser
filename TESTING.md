# Local verification

Run [the documented build and test commands](OPEN_SOURCE_STACK_AND_SETUP.md#build-and-test) after each integration. Use a dedicated test bundle identity or injected disposable database, preferences directory and WebKit stores. Never automate personal logins. Keep test runs and private diagnostics off GitHub. Report the commit, OS, SDK, architecture, commands, exit codes, tests executed, failures, skips, warnings and manual observations.

**Evidence rule** — Each required check needs an observed result. Mark blocked or untested items explicitly. A compiler error, concurrency warning, missing test suite, security failure or loss of user data stops advancement. A temporary website outage is separate from a failing local fixture. Review outstanding risks with the owner before the next phase.

## Reuse checks in every phase

- Read [the decision rules](AGENTS.md#reuse-before-implementation). Start with upstream tests and published behavior for the exact candidate version. Review the test runner, fixtures and scripts before executing them on the Mac. Run applicable tests locally. Record which suite ran, its revision and any unsupported cases. Keep attribution when importing test code or fixtures.
- Add a small contract test through the app adapter for the actual user workflow, a failure path and a privacy boundary. Compare behavior on the same fixtures across candidates. Check the full app with the selected implementation and confirm removal or rollback is possible.
- For visual work, reuse deterministic image or view snapshot tooling when suitable. Fix the OS, scale, window size, theme, time and synthetic data. Compare against reviewed Sequoia references. Never automatically accept new snapshots or substitute an upstream theme. Check playback, keyboard behavior and view identity separately.
- Run a clean build after every dependency change. Confirm that test tools stay out of the Release bundle, no paid key is required, no unrequested network traffic starts, and no private data reaches logs. Test unavailable inputs, malformed data and offline fallback for generated rule sets.

## Phase 0 · Toolchain and window

- Generate the project from a clean checkout. Confirm the shared scheme lists the test target. Run at least one test importing the app and checking a real value. Verify a locally signed Release bundle, sandbox, icon status and window launch. Quit and reopen with no network.
- Confirm that a fresh test launch does not create or change normal history, settings or sessions.

## Phase 1 · Real browsing

Use synthetic HTML served from a separate test process bound to 127.0.0.1 on an available port. Print the actual URL and stop the server after testing. Never assume a service exists at port 80. Include two origins, redirect, scroll, form, popup, storage, media, download and request-count fixtures as needed.

| Input | Expected behavior |
| --- | --- |
| `https://github.com/Harshkhurdi/browser-` | Exact repository destination |
| `https://example.org/issues?video=1#reader` | Preserve path, query and fragment |
| `docs.swift.org` | HTTPS domain navigation |
| `localhost:3000`, `127.0.0.1:8766`, `[::1]:8080` | Recognize host and port locally, never send to search |
| `https://example.org/a%20b?a=1&b=2` | No double encoding |
| `a+b & cafés` | One search query, decodes to the original phrase |
| `javascript:alert(1)`, `file:///tmp/test`, `https://` | Reject without searching |
| Empty input | Start Page or remain idle |

Port the meaningful cases from `src/lib/browserEngine.test.ts`. Replace demo destination expectations. Test active-neighbor selection, final tab, 25-entry closed-tab bound, pin/reorder boundary, normal and private separation when supported, navigation failures, gesture history, callback cancellation, redirect display, reopening and WebKit process recovery. Confirm isolated storage on the same origin across two UUIDs.

## Phase 2 · Layout

Port the toggle and token cases from `src/lib/designSpec.test.ts`. Add separate command tests for open-tab precedence, exact URL deduplication, keyboard wrapping, Escape and new-tab mode. Exercise Side → Compact → Classic → Side in both themes. Check the same view identity, unchanged page-load counter, typed form state, scroll, playback continuity, tab selection and title. Check all palettes, narrow widths, keyboard-only navigation, contrast, Reduce Motion and Reduce Transparency.

## Phase 3 · Persistence and privacy

- Test the actual GRDB pool, migration backfill, rollback on simulated failure, UPDATE and DELETE behavior in both indexes, bookmark-only terms, identical URLs in different Spaces, quoted text and punctuation. Confirm no stale FTS rows after clearing. Test a corrupt database copy without overwriting it.
- Force-quit a disposable session mid-save and relaunch. Verify a consistent snapshot, selected tab per Space, active Space, pinned order, lazy loading, Start Page, bookmarks and favorites. Never silently replay a POST.
- Visit a synthetic unique marker privately. Exercise popup, search, closed tabs, downloads and media. Close the last private tab and restart. Inspect app-owned persistent stores, FTS, logs, snapshots and restoration files for the marker. Confirm a fresh private session has no prior cookies or site data. Check both directions of normal/private isolation.
- Test upload cancellation, download cancellation, filename collisions, invalid names, save panel, opening only on request and permission failures. Test zoom reset and find next/previous/no match using the public result. Do not require an unsupported total match count.

## Phase 4 · Blocking and Spaces

Verify cache hit and cold compilation, malformed-list recovery, blocked and allowed requests, exceptions across redirects, and the first request after relaunch. Validate cookies, local storage and IndexedDB in multiple Spaces. Rename, switch and remove disposable Spaces. Confirm shared pins create independent authenticated contexts. Test scripts on allowed and disallowed origins if enabled.

## Phase 5 · Media and lifetime

Port `src/lib/musicPlayer.test.ts` cases for duration, clamping and queue progression. Verify all four synth presets, local file formats, seek, pause, mute, keyboard controls, private exclusions, unsupported media, invalid messages and handler deallocation. Test minimized and background tabs. Simulate the 15-minute policy with an injected clock and confirm protected tabs are retained before enabling hibernation.

## Phase 6 · Personal readiness

Re-run all prior gates from a clean local build, [site checks](COMPATIBILITY.md) and [benchmarks](PERFORMANCE.md). Test a local upgrade with a disposable populated profile. Keep the prior app and a compatible backup before changing a real profile. Verify offline startup, Finder launch and next-day relaunch. Record the app location and unresolved issues. Let the owner decide when to use it for daily browsing.

## Review handoff

For each phase provide a short result table with check, expected behavior, actual behavior and evidence. Include the reuse decision, exact upstream revision, license and notice paths for new imports, alternatives ruled out, remaining custom work, changed files, build and test totals, exact remaining blockers, how to reproduce, and where to launch the app. Share only redacted evidence.
