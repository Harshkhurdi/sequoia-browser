# Local verification

Run [the documented build and test commands](OPEN_SOURCE_STACK_AND_SETUP.md#build-and-test) after each integration. Use a dedicated test bundle identity or injected disposable database, preferences directory and WebKit stores. Never automate personal logins. Keep test runs and private diagnostics off GitHub. Report the commit, OS, SDK, architecture, commands, exit codes, tests executed, failures, skips, warnings and manual observations.

**Evidence rule** — Each required check needs an observed result. Mark blocked or untested items explicitly. A compiler error, concurrency warning, missing test suite, security failure or loss of user data stops advancement. A temporary website outage is separate from a failing local fixture. Review outstanding risks with the owner before the next phase.

## Quick check · Independent fixture origins (Python only)

Before installing Xcode, use this five-minute smoke check from the repository
root with Python 3 and Bash. The synthetic fixture server starts two independent
HTTP origins on `127.0.0.1`, using ports allocated by the operating system.
The ready file contains their actual URLs; do not hard-code ports. This command
uses only the Python standard library and shell utilities and starts no external
service.

```bash
(
  set -eu
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/sequoia-fixtures.XXXXXX")
  ready="$tmp/ready.json"
  pid=
  cleanup() {
    if [ -n "$pid" ]; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
    rm -rf -- "$tmp"
  }
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  python3 native/Tests/Fixtures/fixture_server.py --ready-file "$ready" \
    > "$tmp/server.log" 2>&1 &
  pid=$!

  for _ in {1..50}; do
    [ -s "$ready" ] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  if [ ! -s "$ready" ]; then
    echo "Fixture server did not become ready; local diagnostics:" >&2
    cat "$tmp/server.log" >&2
    exit 1
  fi

  python3 - "$ready" <<'PY'
import json
import sys
from urllib.parse import urlsplit
from urllib.request import ProxyHandler, build_opener

with open(sys.argv[1], encoding="utf-8") as ready:
    origins = json.load(ready)
a, b = origins["originA"], origins["originB"]
if a == b or any(
    urlsplit(url).scheme != "http" or urlsplit(url).hostname != "127.0.0.1"
    for url in (a, b)
):
    raise SystemExit("Expected two distinct loopback origins")

opener = build_opener(ProxyHandler({}))
def fetch(origin, path):
    with opener.open(origin + path, timeout=5) as response:
        return response.read()

fetch(a, "/page-a")
for _ in range(2):
    stats_a = json.loads(fetch(a, "/__stats"))
    stats_b = json.loads(fetch(b, "/__stats"))
    if (stats_a["totalRequests"], stats_a["requests"]) != (1, {"/page-a": 1}):
        raise SystemExit("Unexpected request counts on A")
    if (stats_b["totalRequests"], stats_b["requests"]) != (0, {}):
        raise SystemExit("Unexpected request counts on B")
print("A /page-a: 1; B /page-a: 0 (both stats reads agree)")
PY
)
```

Expected counts after one request to A (both reads of `/__stats` should agree):

| Counter | Origin A | Origin B |
| --- | ---: | ---: |
| `/page-a` requests | 1 | 0 |
| Total requests | 1 | 0 |

Control requests to `/__stats` do not increment the counters. Run the
entire block twice, allowing each run to start a fresh server and read a new
ready file. The EXIT trap stops and waits for only the process this block
started, then removes its temporary directory, including on failure.

If the ready file is missing, the check times out or the child exits early.
Read its local diagnostics before retrying. If startup reports an occupied
port or another bind error, retry with a fresh server; port allocation is
automatic. Do not stop unrelated processes or substitute a fixed port.
In a review, report the platform, commands and count results; redact paths
and keep raw diagnostics local.

Passing this check verifies only independent fixture request counters. It
does not exercise the native browser, WebKit filtering or real site sign-in.
For native changes, still run `./native/Scripts/run-tests.sh` on an Apple
Silicon Mac with Xcode as described in the
[Mac setup guide](OPEN_SOURCE_STACK_AND_SETUP.md#build-and-test).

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

### Phase 6.2 verification snapshot (`2026-12-30`)

- **Unfiltered full macOS suite (`./native/Scripts/run-tests.sh`):** **315/315 passed** across **two consecutive runs** (`G21`: `200.81 s`; `G22`: `212.73 s`) on the frozen 87-file manifest (`c674b556...`), with `0` failures, `0` skips, `0` Swift warnings, `0` SQLite vnode warnings, `0` AttributeGraph cycles, and `0` host restarts.
- **Standalone scripts:** `node native/Scripts/test-media-energy.mjs` (`TEST_MEDIA_ENERGY_ALL_ASSERTIONS=PASS`) and `python3 native/Scripts/validate-content-rules.py --self-test` (`6/6 PASS`, `v1.1.0`, `180` primary + `16` fallback rules).
- **Signed Release verification:** `A141` fail-closed isolation CLI (`8/8` malformed/conflicting cases exited `2`), `A145` 6-process cross-restart loopback `HttpOnly` cookie / `localStorage` / `IndexedDB` / Space-isolation / logout lifecycle (`PASS`), `G29` direct & LaunchServices launch/quit (`PASS`), and `600 s` qualification soak `R8` (`660` cycles, `264` motion checks, `0` black/frozen frames, `0` leaked WebViews).
- **Owner-deferred checks (Option 1 finish, `2026-12-30`):** Optional 1-hour Debug soak (`G24`), 1-hour Release soak (`B28`), and 25-minute Release `B02`–`B26` micro-benchmark sweep were skipped per explicit owner instruction; live-site owner verification (YouTube, Google/Gmail/Gemini, Meet hardware, Finder/offline/next-day relaunch) remains owner-operated.

## Review handoff

For each phase provide a short result table with check, expected behavior, actual behavior and evidence. Include the reuse decision, exact upstream revision, license and notice paths for new imports, alternatives ruled out, remaining custom work, changed files, build and test totals, exact remaining blockers, how to reproduce, and where to launch the app. Share only redacted evidence.
