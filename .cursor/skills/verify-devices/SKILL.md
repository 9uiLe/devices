---
name: verify-devices
description: Verify native macOS Devices behavior with managed iOS simulators and Android emulators. Use for device input, live previews, session selection, and media exports.
---

Run the [Devices app E2E](../../../docs/e2e.md#devices-アプリの操作と保存を-e2e-で確認する) for input, screenshots, recording, and session changes. Use `--desktop --doctor` to check host permissions.

For a state that the E2E cannot reach, use the built app in a macOS GUI session. Get a fresh accessibility snapshot before choosing a control. Use the live window for gestures. For keyboard behavior, observe both focus and its visible indicator. Keep other work out of the foreground until the interaction finishes. If you cancel a recording export, confirm that the recording button returns to its start state and the destination stays empty.

Run `.cursor/skills/verify-devices/scripts/evidence doctor` from the repository root to confirm the app window. Use the helper's `screenshot /absolute/path.png` command if you have Screen Recording permission. Record the action and the observed result. Close app instances and stop fixtures only when this run started them.
