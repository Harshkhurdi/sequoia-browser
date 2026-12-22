# Sequoia Browser product requirements

## 1. First milestone

Deliver a personal, locally signed arm64 macOS app. The React project is the visual reference. Native navigation, sandboxing and privacy follow the contracts below even when the prototype differs. See [setup](OPEN_SOURCE_STACK_AND_SETUP.md), [agent ownership](AGENTS.md) and [acceptance tests](TESTING.md). No commercial release work.

### Implementation choices

Apply [reuse before implementation](AGENTS.md#reuse-before-implementation) to each engineering contract. Check the [phase candidates](THIRD_PARTY_NOTICES.md#project-shortlist) and current upstream alternatives. The contracts specify observable behavior, safety and platform boundaries. A compatible open-source implementation can satisfy a contract through a small adapter. Use upstream tests and add cases for this browser's requirements.

| Contract | Reuse first | Sequoia-specific work |
| --- | --- | --- |
| A · Navigation | WebKit delegates, Foundation parsing, tested tab algorithms and URL test cases | Identity per Space, exact URL policy, pinned groups and the stable view host |
| B · Storage | GRDB migrations, pool and transactions, SQLite FTS5 and supported query helpers | Schema, active Space, private exclusions, merge order and restore rules |
| C · Media | AVPlayer, AVAudioEngine, WebKit playback APIs and proven audio components for remaining gaps | Presets, command ownership, privacy checks and the existing player design |
| D · Commands | AppKit menus, SwiftUI commands and a tested matcher | Focus rules, keyboard bindings, ranking and all visual controls |

Compare against the reference below before accepting any new library. Do not replace our layout or branding with a dependency's sample UI.

## 2. Visual reference

Keep the original palettes, geometry, music presets and interaction styles. Read `src/lib/designSpec.ts` for both themes and `src/components/BrandLogo.tsx` for in-app paths. Use the checked-in Prism Slash artwork for the Finder icon. The exported SVG and rendered mark have slightly different control points. Compare them at 16, 52 and 512 points and record the intentional difference. Keep the system font stack and 135 ms timing curve (0.16, 1, 0.3, 1). Respect Reduce Motion, Reduce Transparency, keyboard focus, VoiceOver and sufficient contrast on both light and dark backgrounds.

### 2.1 Visual Design Tokens (Exact Parity with `src/lib/designSpec.ts`)

- **Window Shell:** Let AppKit manage native outer corners. Target the following interior styling with public APIs only. `12pt` continuous corner radius (`NSWindow.StyleMask.fullSizeContentView`, `titlebarAppearsTransparent = true`), crisp `1px` hairline border (`rgba(255,255,255,0.13)` Dark / `rgba(0,0,0,0.14)` Light) + subtle inner top highlight.
- **Typography:**
  - UI Body: SF Pro Text (`12pt–14.5pt`, medium weight for tabs & buttons)
  - Display Headings & Start Page Clock: SF Pro Display (`36pt` Light `.monospacedDigit()` for clock)
  - URLs, Shortcut Hints (`⌘K`, `⌘,`, `⇧⌘M`), Timestamps, Durations: SF Mono (`10.5pt–12pt`, `.monospacedDigit()`)
- **Glass Vibrancy Presets:**

| Preset | SwiftUI Material | AppKit `NSVisualEffectView.Material` | Dark Chrome Tint | Light Chrome Tint |
| :--- | :--- | :--- | :--- | :--- |
| `ultra-thin` *(Default)* | `.ultraThinMaterial` | `.hudWindow` | `rgba(18, 19, 24, 0.48)` | `rgba(246, 247, 250, 0.56)` |
| `thin` | `.thinMaterial` | `.sidebar` | `rgba(20, 21, 26, 0.68)` | `rgba(242, 244, 247, 0.74)` |
| `solid-minimal` | `.regularMaterial` | `.windowBackground` | `rgba(20, 21, 25, 0.92)` | `rgba(242, 243, 246, 0.94)` |

> **Compositing Rule:** Apply vibrancy **only** to the browser chrome (sidebar / top bar) and the Start Page viewport—never double-stack blur over opaque `WKWebView` web pages.

- **5 Curated Color Palettes:**

| Palette ID | Name | Dark Accent | Dark Soft Tint | Light Accent | Light Soft Tint | Dark Squircle Gradient |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `monochrome` *(Default)* | Pure Monochrome | `#E4E4E7` | `rgba(255,255,255,0.12)` | `#18181B` | `rgba(24,24,27,0.08)` | `#27272A` → `#111113` |
| `macos-blue` | macOS Blue | `#0A84FF` | `rgba(10,132,255,0.18)` | `#007AFF` | `rgba(0,122,255,0.12)` | `#1D6FF2` → `#0A47B5` |
| `obsidian-cyan` | Obsidian Cyan | `#22D3EE` | `rgba(34,211,238,0.16)` | `#0891B2` | `rgba(8,145,178,0.12)` | `#111827` → `#090D16` |
| `warm-titanium` | Warm Titanium | `#D6C7B8` | `rgba(214,199,184,0.16)` | `#736254` | `rgba(115,98,84,0.12)` | `#5C5248` → `#332D27` |
| `emerald` | Forest Emerald | `#34D399` | `rgba(52,211,153,0.16)` | `#059669` | `rgba(5,150,105,0.12)` | `#106B52` → `#083D2E` |

- **3 Corner Precision Presets (Nested Radius Math: `inner = outer - padding`):**
  - `crisp`: Outer `6pt`, Inner `4pt`
  - `native` *(Default)*: Outer `10pt`, Inner `7pt`
  - `soft`: Outer `14pt`, Inner `10pt`

- **4 Original Vector Brand Marks (`viewBox="0 0 100 100"`, `src/components/BrandLogo.tsx`):**
  1. **Prism Slash (`prism-slash`):** Two crisp diagonal light-glass planes (`M44 24L77 24L56 76L23 76Z` @ 96% opacity + `M59 41L83 41L69 76L45 76Z` @ 38% opacity).
  2. **Kinetic Arc (`kinetic-arc`):** Open geometric ring (`M68.5 31.5 A26 26 0 1 0 76 50`, stroke `9.5`, round cap) + sharp forward notch (`M56 30L77 30L66.5 49Z` @ 94%).
  3. **Velo Monolith (`velo-monolith`):** Folded chevron ribbon (`M25 28L46 28L58 73L37 73Z` @ 96% + `M54 28L75 28L58 73L46 50Z` @ 44%).
  4. **Pure Aperture (`pure-aperture`):** Minimal optical lens (`circle(50,50,r=24)` stroke `8.5` + `M50 26L61 44H39Z` @ 28% + center `circle(50,50,r=7)`).
  - Rendered in 3 variants: **macOS Squircle** (App Icon + Start Page `52pt`), **Mark**, and **16pt Monochrome** (toolbar/sidebar/menu bar).

### 2.2 Layout and interaction requirements

1. **Settings Sheet (`src/components/BrowserSettingsModal.tsx`) — Signature "Move Tabs to Top" Feature:**
   - Width `440pt`, frosted glass sheet centered inside the window (also accessible via `⌘,`, chrome Settings gear icon, and macOS Menu Bar `Settings…`).
   - **Primary Control:** **"Move Tabs to Top"** toggle switch + side-by-side **Side Bar** / **Top Bar** visual selector buttons.
   - Tracks `preferredTopLayout: 'compact-top' | 'classic-top'` (default `'compact-top'`).
   - When toggled **ON**, immediately moves all live open & pinned tabs from `vertical-sidebar` to `preferredTopLayout` and reveals the **Top Bar Style (`Compact` / `Classic`)** segmented control.
   - When toggled **OFF**, immediately restores `vertical-sidebar` (`sidebarCollapsed = false`) with every open tab, scroll position, and audio state intact.
   - Secondary sections inside Settings: **New Tab Opens** (`Start Page` / `Command Bar`), **Appearance** (`System` / `Light` / `Dark`), **Start Page Clock** toggle, **Palette / Vibrancy / Corner Precision / Brand Icon**, **Default Search Engine**, and **Content Blocker**.

2. **Three Tab Architectures (`src/components/BrowserChrome.tsx`):**
   - **Auto-Slim Vertical Sidebar (`216pt`, Default):**
     - Top bar: macOS traffic lights + Back / Forward / Reload + Collapse Sidebar (`⌘B`).
     - Inline editable URL bar (`30pt` tall, lock/search icon, displays clean domain when unfocused, full URL selected on focus, `⌘K` trigger button on right).
     - Adaptive Pinned Tabs grid (`1-col` if 1 pinned, `2-col` if 2 pinned, `3-col` if 3+ pinned; drag-reorderable; right-click or hover unpin button).
     - Hairline divider → scrollable Open Tabs list (`32pt` row height, favicon, truncated title, live animated 3-bar audio equalizer/mute toggle, hover Pin & Close `×`, drag-and-drop reorder within pin group) → `+ New Tab` row.
     - Compact frosted **Sidebar Mini Music Player** card right above the footer.
     - Bottom bar: 15pt monochrome logo + active Space name on left; **Spaces** colored switcher dots + Settings gear icon on right.
     - When collapsed (`⌘B`): transforms cleanly into a slim `40pt` top bar (traffic lights, expand sidebar icon, 15pt mono logo, centered URL bar, `+`, Music button, Settings gear).
   - **Compact Top Bar (`42pt` single row):**
     - Traffic lights + 15pt mono logo + Back/Forward + inline `220–270pt` compact URL pill + horizontal scrollable tabs strip (pinned tabs render as compact `34pt` icon chips; unpinned up to `156pt` with audio bar & hover `×`) + `+` + Music icon + Settings gear.
   - **Classic Top Tabs (`74pt` two rows):**
     - Row 1 (`36pt`): Traffic lights + traditional horizontal tab strip + `+`.
     - Row 2 (`38pt`): 15pt mono logo + Back/Forward/Reload + centered `460pt` max-width Address Bar + Pin active tab + Music icon + Settings gear.

3. **Tab Engine & Edge-Case Rules (`src/lib/browserEngine.ts`):**
   - **Closing Active Tab:** Selects `remaining[min(closedIndex, remaining.count - 1)]`. Closing the **last** open tab automatically creates a clean Start Page tab (never leaves an empty broken window).
   - **Pinning:** Pinned tabs are always kept grouped before unpinned tabs while preserving relative order, and appear across normal Spaces as shared shortcuts. Each Space opens its own instance. Private tabs cannot become shared pins.
   - **Drag-and-Drop Reordering:** Reordering is permitted within the pinned group or within the unpinned group; dragging across the pin boundary is safely ignored (unless explicitly pinned/unpinned).
   - **Per-Tab History:** Use `WKWebView.backForwardList` for live pages. Maintain the native Start Page boundary separately and test back and forward across it.

4. **Start Page (`src/components/StartPageView.tsx`):**
   - Centered `600pt` container over frosted desktop vibrancy.
   - `52pt` active brand squircle icon + optional `36pt` Light `tabular-nums` clock + subtle greeting (`Good morning/afternoon/evening · <BrandName>`).
   - Instant-focus glass URL/search bar (`⌘K` chip when empty, accented arrow submit button when typing).
   - Single row of **6 minimalist pinned favorite tiles** (`grid-cols-6` desktop), hover subtle `-2pt` lift. Zero news feeds, ads, or clutter.

5. **Spotlight Command Bar (`src/components/CommandPalette.tsx`, `⌘K`):**
   - Centered `560pt` frosted glass dialog with `11%` top offset.
   - Fuzzy matches open tabs + SQLite FTS5 history/bookmarks + direct URL/search + quick browser commands.
   - **Deduplication Rule:** Never show a duplicate Favorite row if an Open Tab with the exact same URL already matches.
   - Keyboard: `↑` / `↓` wraparound selection, `Enter` executes, `Esc` dismisses.
   - Respects **New Tab Trigger Mode** (`Command Bar` mode opens the modal with `openInNewTab = true` when pressing `⌘T` or `+`).

6. **Integrated Frosted Music Player (`src/components/MusicPlayerPopover.tsx`, `⇧⌘M`):**
   - **Sidebar Mini-Player:** Compact frosted card (`28pt` square art, title, artist, circular Play/Pause, `2pt` accented progress hairline). Clicking opens full popover.
   - **Full Frosted Popover (`380pt`):**
     - Header: `Now Playing` + live 3-bar equalizer when playing + close `×`.
     - Hero row: `84pt` square album art + bold title + `Artist · Album` + source label (`Ambient Focus` / `Local Audio` / `Tab Media`).
     - Interactive timeline scrubber + `tabular-nums` elapsed (`0:46`) & remaining (`-2:56`).
     - Transport row: Mute + volume slider on left; Previous, `40pt` circular accented Play/Pause (high-contrast foreground guaranteed across all 5 palettes!), Next in center; `⇧⌘M` hint on right.
     - **Up Next Queue:** Clickable tracks with `26pt` square art, title, artist, and `tabular-nums` duration + "+ Add Local Music" action.
     - Ships the 4 offline ambient synth presets (*Glass Horizon* Dmaj9 `[146.83, 220.0, 277.18, 329.63] Hz`, *Alabaster Light* Gmaj7 `[196.0, 246.94, 293.66, 369.99] Hz`, *Optical Drift* Cmaj9 `[130.81, 196.0, 246.94, 293.66] Hz`, *Midnight Silk* Fm7 `[174.61, 207.65, 261.63, 311.13] Hz`) and controls supported WebKit media.

## 3. Engineering contracts

### A. Navigation, Spaces and lifetime

The default Space and every new Space get a stable UUID from the first implementation. Engineering, Design and Reading are seed names. Reuse `WKWebsiteDataStore(forIdentifier:)` per persistent UUID. Construct the configuration before the first navigation. Never move a live view between browsing identities. Keep the UUID mapping stable when Phase 3 migrates seed metadata to SQLite.

Use a main-actor registry keyed by immutable tab identity with an owning Space or private session. Keep one stable host where practical. If SwiftUI recreates the host, reattach the same view, replace constraints once and preserve first responder. Never call load during a layout update. An old host must not detach a view already moved elsewhere. Closing removes observers, delegates, handlers, pending work and registry entries. Recover from WebKit process termination with a visible reload choice. Never resubmit forms automatically.

Use Foundation URL components for navigation. Accept valid HTTP(S) URLs, preserve ports, paths, queries and fragments, recognize bare multilevel domains, IPv4, bracketed IPv6 and localhost with ports. Prefer HTTPS for bare Internet hosts. For an explicit bare loopback host and port, default to HTTP unless the user specifies HTTPS. Keep explicit loopback URLs local. Treat ordinary free text as a search only on submit. Reject malformed explicit URLs, credential-bearing URLs and disallowed schemes without forwarding them to search. Do not implement the demo keyword routes or demo favorites. Supply six editable slots. Default search uses https://duckduckgo.com/ with a single encoded q query item. Optional Startpage, Brave, Ecosia, Google and user-defined HTTPS templates must be user-selected and locally validated. Never upload keystrokes.

Only consider hibernating unpinned background tabs after 15 minutes. Defer automatic eviction until tests demonstrate protection for media, capture, downloads, unsaved forms and active authentication. When activity is uncertain retain the tab. Restore interaction state on a best-effort basis within the same identity. Explicitly identify reloads. No eviction as a side effect of layout switching.

### B. Storage and search

Use GRDB DatabaseMigrator and a DatabasePool in the sandbox's Application Support directory. Verify WAL and enable foreign keys on every connection before transactions. Use async reads and writes away from the main actor. The following initial schema applies only to normal browsing. A NULL saved URL means the native Start Page. A linked pin uses its global order. A shared shortcut carries no cookies or page state. Prompt before sharing a pin across normal Spaces. Store the intended clean destination only and never share sign-in callbacks or session links.

```sql
PRAGMA foreign_keys = ON;
CREATE TABLE spaces (
  id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL,
  dotColorHexDark TEXT NOT NULL, dotColorHexLight TEXT NOT NULL,
  sortOrder INTEGER NOT NULL
);
CREATE TABLE global_pins (
  id TEXT PRIMARY KEY NOT NULL, url TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL, sortOrder INTEGER NOT NULL
);
CREATE TABLE saved_tabs (
  id TEXT PRIMARY KEY NOT NULL,
  spaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
  pinId TEXT REFERENCES global_pins(id) ON DELETE SET NULL,
  title TEXT NOT NULL, url TEXT, sortOrder INTEGER NOT NULL,
  lastActiveAt REAL NOT NULL, UNIQUE(spaceId, id), UNIQUE(spaceId, pinId)
);
CREATE TABLE selected_tabs (
  spaceId TEXT PRIMARY KEY NOT NULL, tabId TEXT NOT NULL,
  FOREIGN KEY(spaceId, tabId) REFERENCES saved_tabs(spaceId, id) ON DELETE CASCADE
);
CREATE TABLE session_state (
  singleton INTEGER PRIMARY KEY CHECK(singleton = 1),
  activeSpaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE
);
CREATE TABLE history_entries (
  id INTEGER PRIMARY KEY, spaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
  url TEXT NOT NULL, title TEXT NOT NULL, visitCount INTEGER NOT NULL DEFAULT 1,
  lastVisitedAt REAL NOT NULL, UNIQUE(spaceId, url)
);
CREATE TABLE bookmarks (
  id INTEGER PRIMARY KEY, spaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
  title TEXT NOT NULL, url TEXT NOT NULL, isStartFavorite INTEGER NOT NULL DEFAULT 0,
  sortOrder INTEGER NOT NULL DEFAULT 0, createdAt REAL NOT NULL, UNIQUE(spaceId, url)
);
CREATE TABLE downloads (
  id TEXT PRIMARY KEY NOT NULL, spaceId TEXT NOT NULL REFERENCES spaces(id) ON DELETE CASCADE,
  filename TEXT NOT NULL, sourceOrigin TEXT, destinationBookmark BLOB,
  totalBytes INTEGER, receivedBytes INTEGER NOT NULL DEFAULT 0, startedAt REAL NOT NULL,
  state TEXT NOT NULL CHECK(state IN ('inProgress','completed','failed','cancelled'))
);
CREATE VIRTUAL TABLE history_fts USING fts5(title, url, tokenize='unicode61');
CREATE VIRTUAL TABLE bookmark_fts USING fts5(title, url, tokenize='unicode61');
```

**Index maintenance is part of every write.** Keep table and index mutations in the same GRDB writer transaction. After inserting or updating a history entry or bookmark, obtain the actual integer id, delete its previous FTS row, then insert (rowid, title, url) with the same id. Delete index entries before deleting their source rows, including Space deletion, retention cleanup and privacy clearing. Avoid trigger-dependent virtual table writes. Never globally enable trusted schema to repair a failure. Rebuild each index from its own base table on initial backfill or recovery, within a transaction.

Use two fixed, parameterized MATCH queries. Join each FTS rowid to the matching source id and filter by active spaceId **before** ordering and limiting. Build literal prefix patterns from bounded tokens, escape embedded double quotes by doubling them and bind the finished pattern as one SQL parameter. Put the prefix star outside each quoted token. Never pass raw address-bar text to MATCH. For empty or punctuation-only input skip FTS. Cancel stale results. Merge, prefer matching open tabs over bookmarks and history, and deduplicate exact URLs within the current identity. Private queries bypass persistent indexes.

Persist normal tab order, pins, selected tabs and active Space atomically. Upsert by stable id, clean obsolete rows, restore selected tabs last, and validate all references. Load only the foreground page immediately. Preserve settings in local preferences. Do not persist POST bodies, page scripts or authentication callback secrets. For corrupt data preserve the original database and offer recovery or an empty temporary session. Test failed migrations and rollback.

### C. Media

Use AVAudioEngine and AVAudioSourceNode with preallocated render state and safe parameter transfer. Use AVPlayer for selected local audio and async AVURLAsset metadata. Filter with `UTType.audio` or `UTType(filenameExtension: "flac", conformingTo: .audio)` and test real playback. Support mp3, m4a, wav and flac when decodable. Report unsupported or protected files clearly. Own system remote commands only while appropriate and remove them on teardown.

Prefer public WebKit playback APIs. For supported HTML media use an isolated WKContentWorld and a weak, main-actor script handler per view. Validate the originating frame, security origin, active document, identity, payload types, bounded text, finite times and duration before accepting events. Rate-limit progress to 1 Hz. Use typed arguments for play, pause, mute and seek. Remove the handler in the same content world on teardown. Never expose privileged page globals. No automatic artwork fetch from arbitrary URLs. Cross-origin frames, protected content, Web Audio and unsupported metadata need honest unavailable controls. See [privacy](PRIVACY.md).

### D. Keyboard commands

Install commands at the window or menu level. Preserve native text input, system shortcuts and accessibility. Test focus inside webpages, sheets and address fields.


| Shortcut | Action | Notes |
| :--- | :--- | :--- |
| `⌘T` | New Tab | Opens Start Page OR Spotlight Command Bar depending on `newTabMode` |
| `⌘W` | Close Active Tab | Selects nearest neighbor; last tab spawns clean Start Page |
| `⇧⌘T` | Reopen Last Closed Tab | Up to 25 normal tabs per Space, in memory only |
| `⇧⌘N` | New Private Tab | Isolated private session, nonpersistent store |
| `⌘K` | Toggle Command Bar | Fuzzy open tabs + FTS5 history/bookmarks + URL + actions |
| `⌘L` | Focus Address Bar | Selects full URL cleanly |
| `⌘B` | Toggle Sidebar Collapse | Collapses/expands 216pt Vertical Sidebar |
| `⌘,` | Toggle Settings Sheet | Houses the flagship **"Move Tabs to Top"** toggle |
| `⇧⌘M` | Toggle Music Player | Opens/closes frosted Now Playing popover |
| `⌘R` / `⇧⌘R` | Reload / Hard Reload | `reload()` / `reloadFromOrigin()` |
| `⌘[` / `⌘]` | Back / Forward | Also supported via native 2-finger trackpad swipe |
| `⌘F` | Find in Page | Native `WKWebView.find(_:configuration:)` bar |
| `⌘+` / `⌘-` / `⌘0` | Page Zoom In / Out / Reset | Adjusts `WKWebView.pageZoom` cleanly |
| `⌘1`–`⌘9` | Switch to Tab 1–9 | `⌘9` jumps to last tab |
| `⌃Tab` / `⌃⇧Tab` | Next / Previous Tab | Cycles tabs within active Space |
| `⌘M` | Minimize | Preserve the macOS default |
| `⌘D` | Bookmark | Normal tabs only |

## 4. Development sequence

Implement one phase at a time using [the matching prompt](ANTIGRAVITY_PROMPTS.md). [Testing](TESTING.md) defines the acceptance criteria.

| Phase | Deliverable |
| --- | --- |
| 0 | Solo scaffold, hosted smoke test, local signing and launch |
| 1 | Real navigation, minimal bar, stable host, tab lifecycle and isolated Space identities |
| 2 | All three layouts, settings, Start Page and in-memory commands |
| 3 | GRDB, private sessions, downloads, bookmarks, restore, zoom and find |
| 4 | Native WebKit content rules, Space management and optional domain scripts |
| 5 | Ambient, local and supported web media |
| 6 | Local Release verification, resource profiling and owner trial |

A phase ends with evidence and a review stop. Personal readiness requires safe browsing, working workflows, documented compatibility limits and owner acceptance. Distribution is a separate future decision.
