# Device selection and startup

Select a virtual device and verify the active device in the workspace.

## Sub-features

- `list-refresh` refreshes discovery.
- `list-select` switches the selected screen.
- `simulator-boot` starts a stopped iOS simulator.

## How to get to it (user POV)

Open the main window. Use the refresh button beside デバイス. Select an iOS or Android row. A stopped iOS simulator offers 起動. Start Android from its emulator launcher before selecting it.

## Driving it with CUA

Preconditions:

- The doctor passes. At least one stopped iOS simulator and one running Android emulator are needed for this full journey.

- Click `/button Description: 一覧を更新/` with `clickNamed`. Check the platform groups and that the chosen device stays selected if it is still present.
- Click the row matching the exact device name from the snapshot. The selection and workspace heading must identify the same device.
- Select a stopped iOS simulator and capture 停止中 and 起動. Click `/button (?:Description: )?起動(?:, ID: power)?$/`. Confirm 起動済み, a visible screen, and capture controls. Confirm the same UUID is booted with `xcrun simctl list devices booted`.
- Select the running Android row and confirm the Android heading and a visible Android screen. Record its running emulator serial from the SDK's `adb devices` output.

## Gotchas

- Boot can take several seconds. Wait for the visible screen, not merely the button to disappear.
- A stopped Android virtual device is not listed. An absent Android fixture leaves that path unverified.
