# PNG capture

Save the current virtual device screen at its capture resolution.

## Sub-features

- `png-save` saves a PNG through the app.
- `png-cancel` closes the save dialog without creating an output.

## How to get to it (user POV)

Select a running device and press PNG を保存. Choose a new filename and save, or cancel.

## Driving it with CUA

Preconditions:

- A running device screen is visible. The run has a fresh writable artifact directory.

- Click `/button (?:Description: )?PNG を保存(?:, ID: camera)?$/`. Verify the save dialog offers `screenshot.png`. Use Command-Shift-G to choose the artifact directory. Confirm the folder in the visible dialog.
- Choose a new name and click the enabled Save button with identifier `OKButton`. Confirm return to the workspace and use `sips -g format -g pixelWidth -g pixelHeight` on the output to verify PNG and full device capture dimensions. Open the file to check it contains the selected device screen.
- Repeat and choose Cancel. Verify the second target does not exist.

## Gotchas

- If Save is disabled when the dialog first opens, expand the dialog and explicitly choose a writable location in the sidebar. Downloads worked on macOS 27. Use a unique filename there and move the output into the evidence directory.

- A save dialog alone is not proof. If Save stays disabled, preserve the sheet evidence and report the export failure.
- The evidence helper captures the Mac window. PNG を保存 captures the selected device itself.
