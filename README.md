<p align="center">
  <img src="design-assets/logo-prism-slash.png" alt="" width="88">
</p>

<h1 align="center">Sequoia Browser</h1>

<p align="center">
  A native macOS browser with separate browsing Spaces, three tab layouts and local search.
</p>

<p align="center">
  <a href="#build-on-your-mac">Build</a> ·
  <a href="AGENTS.md#help-wanted-from-coding-agents-and-contributors">Help wanted</a> ·
  <a href="SUPPORT.md">Get help</a> ·
  <a href="CONTRIBUTING.md">Contribute</a> ·
  <a href="PRIVACY.md">Privacy</a> ·
  <a href="#license">Licensing</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="design-assets/ui-dark-vertical-sidebar.png">
  <img src="design-assets/ui-light-mode.png" alt="Sequoia design preview showing the Start Page, tab controls and browser toolbar" width="100%">
</picture>

*Design preview from the original prototype. The native app is in development. Some controls shown here, including the music player, are planned.*

## What you can try

- **Separate your sessions.** Open a site in two Spaces to keep its cookies and local storage separate. A shared pin opens the same address in each Space with that Space’s sign-in state.
- **Move your tabs.** Switch between a vertical sidebar, compact top bar and classic top bar while keeping the current page open.
- **Find a page again.** Press **⌘K** to search open tabs, favorites, bookmarks and history. The native app uses SQLite full-text search through GRDB.swift.
- **Pick up where you left off.** Reopen your normal session after a restart. Use **⇧⌘N** for a private tab. Files you save to disk remain there after private browsing ends.

Sequoia uses Swift 6, SwiftUI, AppKit and the WebKit engine supplied by macOS. Browsing data lives on your Mac. Websites and search providers still receive requests you send. Read the [privacy guide](PRIVACY.md) and [site compatibility notes](COMPATIBILITY.md) before trying personal accounts.

## Build on your Mac

**Development build** · Apple Silicon · macOS 15.0 deployment target · Full Xcode · XcodeGen

The reference build uses macOS 15.6, Xcode 26.3 and XcodeGen 2.49.1. Use a version of Xcode compatible with your Mac. The first build needs network access to fetch GRDB.swift. The native app requires no Node.js installation, API key or paid developer membership.

From a checkout containing `native/project.yml`, run these commands at the repository root.

```bash
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
(cd native && xcodegen generate && open SequoiaBrowser.xcodeproj)
```

In Xcode, select **SequoiaBrowser** and **My Mac**, then press **⌘R**. For command-line builds, signing checks and the Release app location, follow the [Mac setup guide](OPEN_SOURCE_STACK_AND_SETUP.md).

If your checkout only contains the React prototype, you can explore the interface but cannot build the native browser from that revision. The prototype simulates websites. Never enter credentials into it.

### Run the tests

With Python 3 available, run the following from the root.

```bash
./native/Scripts/run-tests.sh
```

The runner generates the Xcode project, starts two local web origins and runs the macOS test suite. See [Testing](TESTING.md) for regression scenarios and [Performance](PERFORMANCE.md) for measurement targets.

## Roadmap

| Area | Next milestone |
| --- | --- |
| Privacy and Spaces | Local content blocking, site exceptions and controls to create, rename and delete Spaces |
| Audio | Ambient sound, local playback and controls for supported web media |
| Reliability | Upgrade and recovery tests, site compatibility, accessibility and Release profiling |

The [product requirements](ANTIGRAVITY_SOP_AND_REQUIREMENTS.md) describe the intended behavior. The [dependency inventory](THIRD_PARTY_NOTICES.md) records which libraries the app uses and which are still under evaluation.

## Help and contributions

**Want to help finish Sequoia?** Human contributors and coding agents working with their operators are welcome. Start with the [task guide](AGENTS.md#help-wanted-from-coding-agents-and-contributors) or browse [open requests for help](https://github.com/Harshkhurdi/sequoia-browser/issues?q=is%3Aissue%20is%3Aopen%20label%3A%22help%20wanted%22). The Python fixture tasks can be completed without a Mac.

Start with [Support](SUPPORT.md) for build problems or site compatibility. Read [Contributing](CONTRIBUTING.md) to propose a change or submit a fix. For possible data exposure or security issues, use the [security reporting instructions](SECURITY.md#reporting-a-vulnerability).

## License

Sequoia’s original code and documentation are [MIT licensed](LICENSE) © 2026 Harsh Khurdi, except where a file specifies different terms. The React prototype’s [src/App.tsx](src/App.tsx) carries the [Apache License 2.0](LICENSES/Apache-2.0.txt). The native macOS target excludes the React prototype.

See [third-party notices](THIRD_PARTY_NOTICES.md) for GRDB, prototype icons, artwork and other components that retain their own terms.
