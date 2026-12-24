# Contributing to Sequoia Browser

A useful contribution can be a reproducible site problem, a clearer setup step, an accessibility improvement or a focused fix. For broad changes to the browser engine, design, permissions or storage, [discuss the proposal](https://github.com/Harshkhurdi/sequoia-browser/issues/new/choose) before starting implementation.

Report suspected vulnerabilities through [Security](SECURITY.md#reporting-a-vulnerability). Use [Support](SUPPORT.md) for troubleshooting.

## Pick a task

Browse [good first issues](https://github.com/Harshkhurdi/sequoia-browser/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22good%20first%20issue%22) or the [task guide by environment](AGENTS.md#help-wanted-from-coding-agents-and-contributors). Check existing pull requests before starting. For a larger change, leave a short note on the issue describing your approach so others can coordinate.

AI assistance is welcome. Give your coding agent one issue and its acceptance checks. Review the diff yourself, verify any upstream licenses, and explain what you tested. If you cannot run macOS tests, list the remaining checks for a Mac reviewer. The maintainer handles integration and final acceptance.

## Find the right place

| Path | Responsibility |
| --- | --- |
| `native/Sources/App` and `Core` | App lifecycle, commands, tab state and shared models |
| `native/Sources/WebKit` | Navigation, website data stores, popups and downloads |
| `native/Sources/Chrome`, `DesignSystem` and `Views` | Browser controls, layouts, themes and accessibility |
| `native/Sources/Storage` and `Privacy` | SQLite storage, search, session restoration and privacy checks |
| `native/Tests` | Test suites and local web fixtures |
| `src` and `design-assets` | Read-only visual references for native work |

## Prepare a change

1. Fork the repository and create a branch from the latest `main`. Start with the [Mac setup guide](OPEN_SOURCE_STACK_AND_SETUP.md) for native work.
2. Keep the change focused. For a bug, describe how to reproduce it with synthetic data and add a regression test that fails before the fix.
3. Follow the [product requirements](ANTIGRAVITY_SOP_AND_REQUIREMENTS.md), [privacy contract](PRIVACY.md) and [security boundaries](SECURITY.md). Keep Swift 6 concurrency checks, sandboxing and signing enabled.
4. Make project changes in `native/project.yml` and regenerate with XcodeGen. Review any generated project or package lockfile changes before including them.
5. For a new dependency, follow the [reuse policy](AGENTS.md#reuse-before-implementation). Include the upstream URL, pinned revision, license, tests and rationale in the [dependency inventory](THIRD_PARTY_NOTICES.md).

## Verify and submit

For native changes, run `./native/Scripts/run-tests.sh` from the repository root. Follow the [test guide](TESTING.md) for relevant manual checks. Use disposable data and report what passed, failed or could not be tested. For documentation-only changes, check the links, examples and rendered formatting.

Open a pull request describing the user-visible result, the approach and the evidence. Include redacted before-and-after images for visual changes when practical. Keep build products, profiles, signing material, raw logs and unrelated formatting out of the diff.

Contribute only work you have the right to share. The default for original contributions is [MIT](LICENSE). Preserve file-specific licenses, including [Apache 2.0](LICENSES/Apache-2.0.txt) for the read-only prototype’s [src/App.tsx](src/App.tsx).

For any third-party material, record the upstream revision, affected files, terms and modifications in [third-party notices](THIRD_PARTY_NOTICES.md). Include required license texts and applicable attribution from upstream NOTICE files. Mark modified Apache-licensed files prominently. If the rights are unclear, leave the material out until verified.

Apply [licensing before reuse](AGENTS.md#licensing-before-reuse) to updates, snippets, tests, generated files and data as well as new packages. For [artwork](ARTWORK.md) and [filter lists](THIRD_PARTY_NOTICES.md#filter-candidates), trace each source through to its output. Link evidence in the pull request. If permission is unclear, share a public source link and describe the question without uploading the material.
