# Getting help with Sequoia

Sequoia is an open-source development build for Apple Silicon Macs. Support is community-based. Reports are welcome, and response times depend on maintainer availability.

**Possible security or privacy issue?** Follow the [private reporting instructions](SECURITY.md#reporting-a-vulnerability) before sharing details.

## Before opening an issue

| What happened | What to check |
| --- | --- |
| I see a simulated website | The React project is a design prototype. Look for `native/project.yml` in your checkout and follow the [native build guide](OPEN_SOURCE_STACK_AND_SETUP.md). Never enter credentials in the prototype. |
| Xcode cannot find the SDK or scheme | Run the [toolchain checks](OPEN_SOURCE_STACK_AND_SETUP.md#prerequisites). Point `DEVELOPER_DIR` at full Xcode and generate the project from the native directory. |
| A test cannot reach a fixture | Check that Python 3 is available. Run `./native/Scripts/run-tests.sh` from the root so the tests receive the local server addresses. |
| A website behaves differently | Try the same public page in Safari on the same Mac. Record the affected action, the visible message and whether the page still works. See [compatibility notes](COMPATIBILITY.md). |
| A tab or bookmark is missing | Check the selected Space and whether the tab was private. Preserve the existing profile. Avoid clearing data or deleting the app container while investigating. |

## Ask a question or report a problem

[Search existing issues](https://github.com/Harshkhurdi/sequoia-browser/issues) first. If you find a match, add any new reproduction steps there. Otherwise, [open an issue](https://github.com/Harshkhurdi/sequoia-browser/issues/new/choose) and choose a bug report, feature request or support question.

Include your macOS version, chip, commit from `git rev-parse --short HEAD`, and whether you used the native app or the prototype. For build problems, include your Xcode and XcodeGen versions and the first relevant error.

**Issues are public.** Replace personal URLs with examples. Remove names, local paths, mail contents, tokens and account details from screenshots or logs. Never upload a browser profile, database, cookie store or full diagnostic archive.
