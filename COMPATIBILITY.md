# Website compatibility

## Known limitations

In a manual test on 23 December 2026, a user signed in to Google, used Gmail and opened Gemini. Gmail displayed a browser-version warning. The exact build and the cause of the warning were not established. Session persistence, third-party sign-in and other Google services still need separate verification.

If you see a warning, report the affected workflow and whether it still works. Do not post account details, mailbox screenshots or sign-in links. See [Support](SUPPORT.md).

## Test matrix

Rows cover complete workflows. A partial observation does not verify the whole row. Record date, macOS build, WebKit version, app commit, observed result and any workaround with each trial. Use pass, partial, failed, blocked or untested. Change one variable at a time and compare the same task in Safari on the same Mac when a site fails.

| Workflow | Test | Status |
| --- | --- | --- |
| Local development | Loopback host with port, redirects, back/forward, refresh | Untested |
| Documentation | Apple Developer and Swift docs, selection, find and zoom | Untested |
| GitHub | This repository, deep links, anchors, new tabs, file navigation | Untested |
| Public video | YouTube playback, seeking, fullscreen, escape and layout change | Untested |
| Web media | SoundCloud or Bandcamp controls where supported | Untested |
| Login | User-operated Google and Microsoft login, popup return, cancellation and logout | Partial · Google sign-in observed |
| Web messaging | WhatsApp Web session isolation and logout, if desired | Untested |
| Meetings | Google Meet permission denial, then mic and camera only if deliberately implemented | Untested |
| Files | Upload and download harmless fixtures, cancel and retry | Untested |
| Passkeys | User-operated test account, cancellation and fallback | Untested |
| Protected video | Only content the owner may access, report restrictions | Untested |
| Financial sites | Public navigation only, no credentials or transactions during development | Untested |
| Extensions | No Safari or Chrome extension compatibility promised | Outside initial scope |

## Component compatibility

For every new runtime candidate, pick the affected rows above and compare the same fixtures before and after integration. Record the upstream revision, deployment target, Xcode and Swift versions, sandbox permissions, local signing, optional features disabled and results in the phase report. Verify launch on Apple Silicon with the owner's installed macOS. Confirm no mandatory paid service, private dependency or unrequested system upgrade. Repeat after upstream changes.

A third-party browser's feature list is a research lead. Its screenshots and passing tests cannot establish compatibility in Sequoia Browser. Use [the component shortlist](THIRD_PARTY_NOTICES.md#project-shortlist) to find reusable implementations and test their behavior inside our shell.

First prove navigation, persistence, private isolation and downloads with controlled fixtures. Use real sites as separate evidence. Never ask the owner to supply passwords to the agent. Do not automate sensitive actions, defeat provider restrictions or imply Safari parity. Offer an explicit handoff to an installed browser when a site is unsupported, explaining that its session is separate.
