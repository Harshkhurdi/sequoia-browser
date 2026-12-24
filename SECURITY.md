# Security policy

## Reporting a vulnerability

If you suspect a private browsing leak, a permissions bypass or another security flaw, avoid posting details in public issues, discussions or pull requests.

1. Open the [repository security page](https://github.com/Harshkhurdi/sequoia-browser/security). If **Report a vulnerability** is available, use it to send a private report.
2. If private reporting is unavailable, [open an issue](https://github.com/Harshkhurdi/sequoia-browser/issues/new) titled **Request for a private security contact**. Include only the contact request. Wait for a private channel before sending details.
3. In the private report, include the affected revision, macOS version, expected behavior, observed impact and minimal steps using synthetic data. Omit account credentials, browsing history, cookies and personal files.

The current development branch is the focus for security fixes. There is no published schedule for patches or backports. For ordinary bugs and setup questions, see [Support](SUPPORT.md).

## Security requirements for contributors

Treat every website, downloaded file, script message and page-provided title as untrusted. Use a patched macOS and system WebKit. Test on an isolated profile.

## Boundaries

- Keep the [App Sandbox](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox), hardened runtime and signing enabled. Allow outgoing connections. Add only file permissions the implemented workflow needs. Handle normal URL loading without a default-browser registration. If explicitly requested later, declare supported HTTP(S) URL types and handle cold and warm AppKit URL events with the same validation. Never require full disk access, accessibility control, a local server in the shipped app or Gatekeeper changes.
- Keep [App Transport Security](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity) defaults for native networking. No global arbitrary-load exception, ignored trust errors, user-agent spoofing or certificate bypass. Surface errors and offer retry. Distinguish HTTP from HTTPS and show the actual host after redirects. Treat deceptive names and unexpected port changes carefully.
- Route typed, pasted, dragged, restored and externally opened URLs through the same validation. Only HTTP(S) enters ordinary top-level browsing. Start Page is a separate native route. Reject javascript, data and arbitrary file input. Require a user gesture and explicit confirmation for supported external apps. Handle forms, redirects, subresources and valid same-document navigation without handing them to search.
- Keep native controls distinguishable from page content, including during fullscreen transitions. Support Escape. Show requesting origin in dialogs. Complete each delegate callback exactly once, including cancellation and closure. Suppress unsolicited popup storms. For permitted windows preserve WebKit's supplied configuration and opener identity. Do not recreate a popup with the default data store.
- Start with camera, microphone, screen capture, location and notifications denied. Before supporting any permission, implement the corresponding platform requirements, usage descriptions, scoped approval, revocation and tests for origin changes. Never grant trust across Spaces or based on a page title.
- Use NSOpenPanel and NSSavePanel for explicit file choices. Strip path components and unsafe names from suggestions. Never overwrite silently or launch a download automatically. Preserve platform quarantine behavior and verify it with a benign test file. Disable automatic execution, archive extraction and automatic application handoff.
- Use [WKContentWorld](https://developer.apple.com/documentation/webkit/wkcontentworld) isolation. A shared DOM remains untrusted. Verify frame, document lifetime, origin, expected web view and bounded message schema. Keep native file, shell, network and credential operations outside the media bridge. Reject late messages after navigation or tab closure.
- Optional local scripts require explicit per-site approval, restricted origins, isolated execution, a disable switch and no access to native bridges. No fetched scripts, automatic updates, private-session scripts or wildcard activation. Defer this feature if enforcement cannot be verified.
- Use the system browser or an appropriate system authentication session for app-owned OAuth when required. Respect [provider policies](https://developers.google.com/identity/protocols/oauth2/policies) for sites that reject embedded browsing. Never work around login restrictions.

## Third-party code

Apply the [reuse policy](AGENTS.md#reuse-before-implementation) before integrating software, build tools, scripts, lists or fixtures. Verify the official owner, release and exact commit. Review licensing, supported platforms, advisories, issue responses, dependency changes, new entitlements and network defaults. Inspect any code that executes during package resolution, compilation or installation. Prefer a verifiable release from the upstream project. Avoid binary-only packages with no reviewable source or reproducible provenance.

Run the first integration against disposable data. Expose only the inputs the feature needs. Never pass a library the complete browsing profile for a single search. Reject public builds that require private entitlements, unsafe WebKit internals, protection bypasses, analytics or unreviewed remote code. For fixes, check upstream patches first, validate the regression locally and keep a path back to a known working revision.

## Offline blocking

First evaluate a maintained, licensed WebKit list or reproducible offline conversion of existing filters. Check [the source and converter inventory](THIRD_PARTY_NOTICES.md#project-shortlist) before importing data. Review filter exceptions and unsupported syntax, and record dropped rules. Reject executable scriptlets and unexpected remote resources in this declarative path. Keep a small, verified, project-owned list for offline fallback if the candidate fails review or compilation. Compile the selected JSON through [WKContentRuleListStore](https://developer.apple.com/documentation/webkit/wkcontentruleliststore). Include synthetic fixtures and document exactly which real requests the list covers. Use a versioned identifier, validate on the target OS, keep the last known good version and show unavailable status on failure. Never advertise full EasyList coverage for starter rules.

Prepare rules asynchronously while the local shell opens. When enabled, attach before the first protected request. On a cold cache failure show a retry or explicit continue choice. Scope exceptions to the intended site and Space. Re-evaluate redirects and subsequent navigations. Never leave the entire view unprotected after an exception. Test actual network requests with a controlled fixture.

## Defects

Record reproduction steps with synthetic data. Remove credentials, browsing history, URLs with tokens and personal screenshots from published logs. A failed trust, private-storage or isolation test blocks personal use until corrected.
