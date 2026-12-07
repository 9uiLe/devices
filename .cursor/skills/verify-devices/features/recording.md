# Screen recording

Start and stop a recording of the selected virtual device.

## Sub-features

- `record-start` starts recording immediately from the toolbar.
- `record-stop` stops the recording and opens the save dialog.
- `record-output` saves an Android MP4 or an iOS MOV.

## How to get to it (user POV)

Select a running device. Press 録画を開始, then 録画を停止 in the same location. Choose where to save the video.

## Driving it with CUA

Preconditions:

- A running device screen is visible and the artifact directory is writable.

- Click `/button (?:Description: )?録画を開始(?:, ID: record.circle)?$/`. Wait for 録画を停止 and capture the running state.
- Use Home or another device action during the recording so playback shows a screen change.
- Click `/button (?:Description: )?録画を停止(?:, ID: stop.circle.fill)?$/`. Confirm that the save dialog appears only after the recorder finishes.
- Choose a writable directory and click the enabled Save button with identifier `OKButton`. Confirm that the actual output has a video track, plays, and that the toolbar returns to 録画を開始.
- Repeat and cancel the save dialog. Confirm that cancel returns to 録画を開始 and produces no file at the canceled destination.

## Gotchas

- If Save is disabled, expand the dialog and explicitly select a writable location in the sidebar. Downloads worked on macOS 27. Use a unique filename and move the output into the evidence directory.
- Older versions of Android screenrecord stop at their platform limit. Verify the UI exits the recording state when that happens.
- A static Android launcher can yield a zero-duration clip. Exercise a changing screen and verify the saved video rather than counting any file as a pass.
