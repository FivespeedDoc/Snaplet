# Snaplet user guide

[Overview](../README.en.md) · [简体中文](guide.md) · [Benchmarks](../PERFORMANCE.md)

## Scrolling capture

Press **Control–Shift–6** and select a region. A teal frame stays around the selection, with the rest of that screen slightly dimmed. Scroll down inside the frame at your normal pace. Quick swipes work too. For horizontal captures, choose the corresponding command in **More Tools** and scroll right. Capture runs independently of the preview. Consecutive frames still need shared visual detail. Dragging the scrollbar past an entire screen, large blank areas or identical rows may interrupt stitching.

The preview shows the entire stitched image and its dimensions, with a marker around the most recent accepted frame. Click the preview to inspect that frame and click again to return to the overview. Drag the header to reposition the panel or use the chevron to collapse it. The highlight lets mouse and scrolling events pass through.

Pause keeps the current image and turns the frame orange. If the frames fail to line up, scroll back slightly. Click Finish to keep the image. The display filter excludes Snaplet windows even when the panel must sit over part of a large selection.

## HDR screenshots

**Settings → Capture → Files → HDR Screenshots · HEIC Gain Map** is on by default. Area, window, full-screen, repeat and pin captures check the selected pixels for highlights above SDR white. Snaplet saves those highlights in a HEIC file with an ISO gain map. Ordinary captures keep your selected format. A source that supplies only SDR pixels cannot recover its original highlights. If gain-map encoding fails, Snaplet keeps an SDR image and shows a warning.

Use Auto-Save or save the original as HEIC to keep HDR. History retains the original, and the preview offers it for drag and share. Copy also supplies a PNG for compatibility. The receiving app chooses the format. Previews, annotations, scrolling captures, collages and cutouts use SDR. Video settings are independent.

## Cutout

Choose **Capture & Cut Out** on the main panel or go to **More Tools → Cut Out Image** or **Cut Out Clipboard**. Images from files and the clipboard require no screen access. The preview, history and pinned image context menus, and annotation editor also offer Cutout. The editor uses the current rendered image, including crops and privacy masks. Assign a shortcut under Settings if desired.

The initial selection includes every detected subject. Choose Original and click a subject to isolate it. Shift-click or use the subjects menu to change the selection. Turn off Trim Edges to retain the full canvas. The checkerboard, white and black backgrounds affect the preview only. Copy, drag or save a transparent PNG, or pin or annotate the cutout. Closing the window discards the selection.

Snaplet prepares OCR with synthetic text after launch and prepares subject extraction when you start selecting an area or file for a cutout. Neither warm-up reads personal content. Quick OCR and cutout skip HDR encoding. Large cutouts show an early preview and use the full result for export. Vision works on this Mac in the background. Cropping reuses the most recently computed mask. Maximum input size is 64 megapixels and 16,384 pixels per side. Vision can group overlapping subjects together. If it cannot find a subject, try a tighter crop or a picture with better contrast against the background.

On macOS 26 or later, Snaplet uses native Liquid Glass for floating controls and key actions. It supports Reduce Transparency and falls back to standard materials on macOS 15. Use Xcode 26 or newer to build with the new controls.

## First steps

Snaplet starts quietly in the menu bar. Click the viewfinder or press **Control–Shift–1** to toggle the panel directly below the icon. If the icon is hidden, the panel can open in the upper-right corner of the available screen. Click the gear, open **Capture → Language** and choose **System Default**, **English** or **简体中文**. The choice takes effect immediately and is saved on this Mac. Only the language picker shows both language names. macOS owns system dialogs and permission prompts. OCR language is set separately in the review window.

Allow Screen & System Audio Recording when you first capture the screen. Microphone access is requested only if you enable it. You can open a file to annotate it or recognize text without granting screen access. Click **Quit** on the main panel or right-click the menu bar icon and choose **Quit Snaplet**. Press Escape to dismiss the menu bar panel.

| Shortcut | Action |
| --- | --- |
| ⌃⇧1 | Toggle the panel |
| ⌃⇧2 | Extract text or scan a code and copy the result |
| ⌃⇧3 | Capture the display containing the pointer |
| ⌃⇧4 | Freeze the screen and select an area |
| ⌃⇧5 | Select a window |
| ⌃⇧6 | Start or finish a vertical scrolling capture |
| ⌃⇧7 | Record an area or stop the recording |

Change assignments under **Settings → Shortcuts**. More Tools contains the color picker, pinning, image import, OCR review, horizontal scrolling, and repeat capture. Before dragging in a still capture, press Space to switch between areas and windows. Press R to cycle aspect ratios, hold Shift for a square or press Esc to cancel. Pressing C copies the pixel color and ends the capture. Try to exclude fixed panels or animations. A paused scroll session sleeps until you resume it.

The quick preview can be pinned, dragged, copied, shared, or opened for annotation. Use the history selection circles in the order you want images combined. Text search builds a temporary index on demand. For recordings, use the red menu bar button to stop. Trim the result and choose MP4 or GIF. Starting in GIF mode disables audio and still creates a temporary MP4. GIF export samples at up to 10 fps, reducing the rate for longer clips to stay within 600 frames. Muting playback only affects the preview. MP4 defaults to **H.265 (HEVC)**. Switch to H.264 under **Settings → Recording → Video codec**, or change the codec for a single export. Saving the whole MP4 with the same codec preserves the original file. Trimming or switching codecs re-encodes the video and checks the output track before saving.

## Privacy and performance

The default is session-only history. The dedicated OCR, text review, cutout and Capture & Pin commands skip history and auto-save. Selecting annotate or pin as the default action for ordinary captures still respects your history and auto-save settings. Timed retention stores original PNG or HDR HEIC files in the app container, up to 30 captures and 120 MB of image payload. Private thumbnails are attached to the history files and disappear with them. Selecting Off or Until Quit removes history from disk. Clipboard managers and separately saved files have their own retention policies. For sensitive captures choose Annotate, disable history and auto-save, cover sensitive areas with opaque shapes and export a flattened image. A .snaplet project retains the original image.

Recognition runs in Vision on this Mac. For supported accurate text requests Snaplet selects the Neural Engine for the main computation stage, with automatic fallback. Detection of barcodes and postprocessing have separate scheduling.

Snaplet checks for native H.265 recording in ScreenCaptureKit. If unavailable, it can write HEVC directly using a hardware encoder for silent recordings or a single audio source. If both audio sources are needed without native HEVC, or if encoder setup fails, Snaplet records H.264 and converts to the selected codec at export. Where supported, area and display recording use native bi-planar YCbCr. Window capture and click highlighting use BGRA.

## Reproducing checks

Run `./Tools/fast-scroll-checks.sh`, open `.build/SnapletFastScrollChecks.app` and click Run Both to check continuous capture, pause and resume, and both axes at about five viewports per second. It captures only its own window. Run `./Tools/scroll-replay.sh` for pixel comparisons at different step sizes. Add `--v150 path/to/1.5.0/Sources` to compare with the previous version.

Run `./test.sh` for functional tests and `./Tools/checks.sh` to build the separate SnapletChecks app. Launch that test app for on-device OCR, subject extraction, transparent PNG round trips, H.265 and H.264 encoding, conversion in both directions, trimming, synthetic audio, GIF and HEIC tests. Its hardware encoder check uses synthetic frames and a separate VideoToolbox session. Run `./Tools/scroll-window-checks.sh`, open `.build/SnapletScrollChecks.app` and click Run Both for the vertical and horizontal preview tests. To time PNG processing and scrolling, run `./Tools/benchmark.sh` and `./Tools/screen-bench.sh`. Use `./Tools/hdr-window-checks.sh` to build SnapletHDRWindowChecks and `./Tools/latency-checks.sh` to build SnapletLatency. Launch each app from `.build` to verify highlight recovery from a synthetic Metal window or measure OCR and cutout speed. See [the benchmark guide](../PERFORMANCE.md) for inputs and limitations.

Run `./Tools/window-checks.sh` and open `.build/SnapletWindowChecks.app` to test the automatic and hardware recording paths. It records only its own window for about two seconds each time, with all audio and the pointer off. It checks the video codec, duration and decoded frames, then removes each test clip.
