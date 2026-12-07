---
name: verify-devices
description: Exercise Devices' native macOS window against iOS simulators and Android emulators, verify device control and captures, and collect actual window evidence. Use for layout, device selection, launch, input, or capture changes.
---

# Verify Devices

The main surface is the native macOS app. It shares device discovery and control with the `devices` CLI. Treat CLI and SDK queries as corroboration for a UI journey. Read [the feature map](features/README.md) before driving the app.

Run `./scripts/dev.sh --e2e ./scripts/test-e2e.sh` with the IDs of two booted iOS simulators and two booted Android emulators. Use the IDs from `devices list`: `simulator:<UUID>` and `android:emulator-<port>`. The iOS and Android CLI suites run in parallel. Use `--four-device` to verify one CLI batch across all four guests. Use `--desktop --paired` with an iOS device ID followed by an Android device ID to verify the paired and single-platform canvas states. Repeat the pair of arguments to run separate desktop suites in parallel.

## Manual launch

1. Use a macOS GUI session with the Xcode version in the project README. Enter `./scripts/dev.sh` for iOS or `./scripts/dev.sh --android` for Android or mixed-platform checks. Run `./scripts/check-toolchain.sh --ios` for iOS. Check `"$DEVICES_ADB" devices` for Android and start the test emulator if needed. The Nix shell provides AXe.
2. Check the CUA app list for the running bundle `local.devices.workspace`. A shared foreground session or a running copy of the same bundle must be handed over before starting. Run one verification instance at a time because the GUI, device input, and recordings are shared. Create a fresh evidence directory with `out="$(mktemp -d "$PWD/.build/devices-verify.XXXXXXXX")"` after building.
3. From the repository root:

   ```sh
   ./scripts/build-app.sh
   ./scripts/run-app.sh
   ```

4. Ready means the `Devices` window has a `デバイス` heading and at least one selectable device row. A running device is ready for live checks when its screen is visible and the window shows `GPU ライブ映像` or `ライブ映像`. The app lists Android only after an emulator is running. An empty inventory with a missing fixture fails the relevant journey.

## Doctor

Run `.cursor/skills/verify-devices/scripts/evidence doctor`. It checks the signature, the running app's bundle path, and an actual main window owned by its PID. Recheck the AX readiness conditions above before sending input. Close save dialogs and bring the window onto the desktop before collecting a main-window screenshot.

## Drive

Use `mcp__cua_repl.js` and bind the absolute path of the built bundle on its first call with `let app = await cua.getApp("/absolute/repository/path/.build/Devices.app")`. Define these helpers on a later call:

```js
const state = () => app.getAXState({disableDiffing: true, emit: false});
const clickNamed = async (pattern) => {
    const row = (await state()).split("\n").find(line => pattern.test(line));
    const index = row?.trim().match(/^\d+/)?.[0];
    if (index === undefined) throw new Error(`Missing control ${pattern}`);
    await app.click(Number(index));
};
```

Use the current AX role/name or observed identifier. Read a fresh snapshot after interactions. If an AX action does not work, use a CUA screenshot and click the visible control. Use real user input for the device screen and shortcuts. For keyboard verification, start in the sidebar, press Tab repeatedly, and record the focused element and visible focus indicator. macOS keyboard navigation settings affect which controls receive Tab focus, so report the behavior observed in the current GUI session.

## Evidence

For the main window run `.cursor/skills/verify-devices/scripts/evidence screenshot "$out/feature-state.png"`. The helper requires macOS Screen Recording access. For menus and save dialogs, use `app.getAXStateAndScreenshot()` in CUA and retain the result in the run transcript. Record each action, its AX or visible result, and the run directory. A screenshot of a finished screen on its own does not establish the path taken. For export, also check the resulting file format and dimensions or duration. Report any missing fixture or uncompleted journey with the last visible state and the operation attempted.

## Cleanup

Use Command-Q through the bound app only if this run started it. Verify the recorded PID has exited with `ps -p "$pid"`. Shut down only simulator UUIDs or emulator serials this run started, apart from a preexisting session explicitly handed over for testing. Use `xcrun simctl shutdown "$verify_simulator_id"`, or `adb -s "$verify_emulator_serial" emu kill`. Remove scratch device data only if you created it. Keep evidence and any output media under the evidence directory and verify the files remain after cleanup.

## Helpers

`scripts/evidence doctor` prints the exact running process and window size. `scripts/evidence screenshot /absolute/path.png` captures the owned main window and prints its image dimensions. `scripts/window.swift` is used by the shell helper.
