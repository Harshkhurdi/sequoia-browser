# What stays on this Mac

This is an implementation contract. Verify the behavior before describing it as delivered. No analytics, telemetry, background suggestions, profile upload or cloud sync. A site receives requests the user makes. A submitted search goes to the chosen provider. Private browsing cannot hide traffic from sites, networks or the operating system.

| Data | Normal browsing | Private browsing |
| --- | --- | --- |
| Cookies, caches, local storage, IndexedDB | One persistent WebKit store per stable Space UUID | One new nonpersistent store per private session, shared only within that session |
| Session, history, search indexes, recent tabs | Scoped to active Space, normal tabs only | No writes or normal-profile suggestions |
| Pins and bookmarks | Per-Space bookmarks and explicitly shared pin shortcuts | No persistent pin, bookmark or favorite changes |
| Downloads | Only user-selected files and minimal scoped metadata | Warn that saved files remain, no stored download record or recent-file entry by the app |
| Media, titles, artwork, favicons | Keep scoped and clear on removal | No persistent caches, external artwork requests or app-published Now Playing metadata |
| Site exceptions and permissions | Persist only deliberate choices by origin and Space | Session memory only, start with no inherited approvals |

## Reused components

Screen every [candidate](THIRD_PARTY_NOTICES.md#project-shortlist) for network calls, analytics, cloud defaults, disk caches, log files and shared state. Run it with synthetic data in two normal Spaces and a fresh private session. Compare filesystem writes, app-owned preferences and outbound requests with a run that omits the component. Include background tasks and late callbacks after closing the session.

Prefer on-device processing. Pass scoped values through an adapter, clear private state on disposal and keep remote suggestions disabled. Reject components whose required telemetry, global cache or retention behavior violates this table. Never send personal browsing data to an upstream issue tracker, hosted test service or package author.

## Lifecycle

Decide the browsing context before creating a WebKit configuration or starting navigation. Use [identified stores](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/init(foridentifier:)) for normal Spaces and [nonpersistent stores](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/nonpersistent()) for private sessions. Popups inherit context. Never convert a private tab into a normal tab by moving the view.

Keep private state out of every persistence route, including app state restoration, crash recovery, reopening, clipboard history maintained by the app, UserDefaults, FTS, logs, previews, reports and background queues. Do not serialize an entire mixed tab array. Cancel late tasks and release private references when the last private tab closes. The next session must start empty. Never auto-load a hidden private page after relaunch.

Offer controls for clearing current-Space history, site data, permissions, download records and all local browsing data. Explain scope and ask before destructive clearing. Close affected views, cancel delayed writes, clear app records and matching FTS rows transactionally, then complete WebKit data removal. Report partial failures. Never delete user-downloaded files as a side effect. Remove a Space's persistent store only after its views close and deletion is confirmed. Do not promise forensic erasure.

Keep profile storage in the user sandbox. Protect database snapshots and any backups as private data. Never log sensitive URLs, form content, cookie values, authentication tokens or local file paths. Do not implement password storage in the initial browser.
