# Live screen and input

Use the live screen and host controls to operate the selected virtual device.

## Sub-features

- `screen-tap` and `screen-swipe` send gestures from the live screen.
- `home` returns to the launcher.
- `text-input` sends host text to a focused device field.
- `appearance` changes the simulated device's appearance.

## How to get to it (user POV)

Select a running device. Use the mirrored screen to tap and swipe, the house button to return, and the keyboard icon to open the text field. Press the half-filled circle to switch the device appearance.

## Driving it with CUA

Preconditions:

- The screen is visible and marked live. AXe is available for iOS; Android needs ADB.
- Use a disposable device state and an ordinary writable field such as a search field where the text stays local.

- From the launcher tap a visible app icon using a fresh window screenshot, then drag to scroll that screen. Record the screen before and after each gesture.
- Click `/button .*ホーム画面に戻る/` and verify the launcher appears on the same device.
- Focus the device text field by clicking it in the mirror. Open `/button Description: 端末にテキストを入力/` in the floating layout. Click `/text field .*端末に入力するテキスト/`, enter `devices verify`, and press Return. Verify the device receives the text and the host field clears. Repeat with the 入力 button.
- If authorized to change the test device appearance, press `/button (?:Description: )?外観を切り替え/`. Check the device switches to the other appearance and press the same button to restore the initial setting.

## Gotchas

- A preview can work without the optional iOS input tool. Report input as unverified if the controls are absent.
- Click coordinates come from the current screenshot. A prior window size or selected device can change the mapping.
