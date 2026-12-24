# Working on Sequoia Browser

Read the repository's [AGENTS.md](../AGENTS.md) and [contribution guide](../CONTRIBUTING.md) before editing. Follow the assigned issue's scope and acceptance checks. When asked to find work, use the open issues linked in the task guide.

- The macOS app uses Swift 6, SwiftUI, AppKit and system WebKit. Native changes belong in `native/`. Keep the React prototype and design assets read-only.
- Preserve Space isolation, private browsing, sandboxing and the existing design. Use synthetic fixtures and disposable profiles. Never automate real sign-ins.
- Run the issue's portable checks where available. For native tests on Apple Silicon macOS, use `./native/Scripts/run-tests.sh` from the repository root with Xcode, XcodeGen and Python 3. The runner starts the required loopback servers.
- Keep the patch limited to the assigned task. Report exact checks run, failures and any Mac checks still pending. Leave merge and release decisions to the maintainer.

Before copying, updating or publishing code, assets, dependencies or filter data, follow [licensing before reuse](../AGENTS.md#licensing-before-reuse). Check inputs, tools and generated outputs separately. Leave unresolved material out and report the gap.
