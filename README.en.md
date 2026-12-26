<p align="center">
  <img src="docs/assets/icon.png" width="88" height="88" alt="">
</p>
<h1 align="center">Snaplet</h1>
<p align="center">A native macOS menu bar app for scrolling screenshots, on-device OCR, cutouts, annotations and screen recording.</p>
<p align="center">
  <a href="README.md">简体中文</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="docs/guide.en.md">User guide</a> ·
  <a href="docs/guide.en.md#reproducing-checks">Tests</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/menu-en-dark.png">
    <img src="docs/assets/menu-en.png" width="330" alt="Snaplet panel with area, window, full-screen and scrolling capture controls">
  </picture>
</p>

## Quick start

**Snaplet 1.6.0** runs on Apple silicon Macs with macOS 15 or later. Install Xcode first. Xcode 26 or later is recommended to enable native Liquid Glass controls on macOS 26 and newer.

```sh
git clone https://github.com/FivespeedDoc/Snaplet.git
cd Snaplet
./build.sh
open dist/Snaplet.app
```

You can also [download the source ZIP](https://github.com/FivespeedDoc/Snaplet/archive/refs/heads/main.zip). Extract it and run the last two commands in the folder containing `build.sh`. The script builds against Apple frameworks with no third-party dependencies. It signs the app locally with an ad hoc signature. The build is not notarized by Apple.

Click the viewfinder in the menu bar or press **⌃⇧1**. The first time you capture the screen, allow Snaplet in **System Settings → Privacy & Security → Screen & System Audio Recording**. You can work with an existing image without screen access.

**Try it** — Press **⌃⇧4** and drag over part of the screen. Release to copy the image. Click the preview in the lower-right corner to annotate it, or drag it straight into a chat or document.

## Default shortcuts

⌃ means Control and ⇧ means Shift. Change these under **Settings → Shortcuts**. You can also assign shortcuts for cutouts, the color picker and pinned images.

| Shortcut | Action |
| --- | --- |
| ⌃⇧1 | Show or hide the panel |
| ⌃⇧2 | Copy text or scan a QR code or barcode |
| ⌃⇧3 | Capture the display under the pointer |
| ⌃⇧4 | Freeze the screen and select an area |
| ⌃⇧5 | Select and capture a window |
| ⌃⇧6 | Start a vertical scrolling capture or finish it |
| ⌃⇧7 | Select an area to record or stop recording |

## Workflows

**Capture a whole article.** Press ⌃⇧6, select the body of the page and scroll down inside the highlighted region. Click the live preview to inspect the latest frame. If stitching stops, scroll back until you see content from the preview, then continue. For a wide table, choose **More Tools → Horizontal Capture** and scroll right.

**Extract text or isolate a subject.** Quick OCR checks for barcodes first. Use **More Tools → Capture & Review Text** to change languages or check code indentation. With **Capture & Cut Out**, Shift-click subjects in the original image to adjust the selection, then save a transparent PNG. Both tools use Apple Vision on your Mac.

**Compare and annotate.** Pin a reference above other windows and scroll to zoom. Click a capture preview to add arrows, numbered steps, text or opaque covers. Select images in order in History to combine them horizontally or vertically.

**Keep HDR highlights.** Highlight detection is on by default. Save the original HEIC to retain the ISO gain map when a capture contains highlights above SDR white. Ordinary captures use your chosen format. Scrolling captures, annotations, cutouts and collages use SDR.

**Record a walkthrough.** Choose an area, a window or a display under **Record Screen**. Enable system audio or the microphone if needed. Trim the recording and export MP4 or a silent GIF. MP4 defaults to H.265, with H.264 available in settings.

## Privacy and sharing

- Area selection freezes the displays in memory. Text recognition and subject extraction run locally. Snaplet requests microphone access only when you enable microphone recording.
- Auto-save is off by default. History keeps up to 30 captures and 120 MB in memory until you quit. Choosing 1, 7 or 30 days writes unencrypted originals to the app’s sandbox.
- Ordinary captures go to the system clipboard by default. To limit cross-device copying, enable **Settings → Privacy → Keep copied items on this Mac**. Other clipboard managers can still retain copies.

> **Before capturing sensitive content**, turn off history and auto-save and select **Annotate** as the default action. Cover private details with opaque shapes, then press ⌘S to export a flat PNG. Editable `.snaplet` projects contain the entire original image and edit history.

## Development

```sh
./test.sh
./Tools/scroll-replay.sh
```

The first command runs functional tests. The second checks stitched pixels against synthetic pages at several scrolling speeds. See the [test guide](docs/guide.en.md#reproducing-checks) for on-device checks. Before distributing your own build, replace the sample `org.example` prefix consistently in the resources, Swift files and tool scripts.

[User guide](docs/guide.en.md) · [Benchmarks in Chinese](PERFORMANCE.md) · [Design references](docs/guide.md#设计参考)
