# Sequoia Browser

A personal browser for one Apple Silicon Mac. The first milestone is an app you can open from Finder, use for real websites, quit and reopen without losing your normal tabs.

**Status** — This repository contains a React design prototype, brand assets and the native build plan. The Swift app starts in Phase 0. The prototype simulates websites. Never enter credentials in it.

## Reuse proven work

Start each feature with [the reuse policy](AGENTS.md#reuse-before-implementation) and [the project shortlist](THIRD_PARTY_NOTICES.md#project-shortlist). Prefer maintained, well-tested free open-source software for common browser tasks. Keep the native WebKit foundation and the original Sequoia design. Use a library for its behavior and render the result in our controls. Evaluate compatibility before adding a dependency.

For example, Phase 2 can test an existing fuzzy search library while keeping the command palette identical. Phase 3 uses GRDB and SQLite FTS5 for local persistence. Each phase review explains what was reused, what needed custom code and why.

## Start in Antigravity

1. Open the repository root on the Mac. If you need a checkout, use `git clone https://github.com/Harshkhurdi/browser-.git` and open `browser-`. Preserve existing work in any checkout.
2. Read [the free Mac setup](OPEN_SOURCE_STACK_AND_SETUP.md). The first test needs full Xcode and XcodeGen. No npm install, API key, paid Apple account, hosted backend or paid CI is required.
3. Paste [Prompt 0](ANTIGRAVITY_PROMPTS.md#prompt-0) only. Review the result before starting another phase. The first working address bar arrives in Phase 1.
4. Use the [local launch procedure](OPEN_SOURCE_STACK_AND_SETUP.md#run-the-local-app) after Phase 0. Test with a disposable profile before using personal accounts.

| Phase | What to try |
| --- | --- |
| 0 | Launch a signed local window and run a real smoke test |
| 1 | Browse real URLs, manage tabs, switch isolated Spaces |
| 2 | Switch between sidebar, compact and classic layouts while a page stays live |
| 3 | Reopen a session, find a bookmark, save a download and verify private browsing |
| 4 | Check blocking, per-site exceptions and Space management |
| 5 | Play local music and control supported web media |
| 6 | Run a personal-use trial, check performance and reopen the local Release app |

## Project guide

- [Agent instructions](AGENTS.md) assign files and review responsibilities.
- [Browser requirements](ANTIGRAVITY_SOP_AND_REQUIREMENTS.md) define the UI, data model and phase sequence.
- [Security](SECURITY.md) and [privacy](PRIVACY.md) govern all native implementation.
- [Tests](TESTING.md), [site compatibility](COMPATIBILITY.md) and [performance](PERFORMANCE.md) define the evidence for review.
- [Third-party notices](THIRD_PARTY_NOTICES.md) distinguish free development tools from software and assets shipped in the app.

Local means profiles and settings stay on this Mac. Opening sites and submitting searches still contacts the providers you select. No cloud sync or browser telemetry. Keep installers, public downloads, updates for other users, notarization and license selection outside this milestone. Revisit them only after the owner is satisfied.
