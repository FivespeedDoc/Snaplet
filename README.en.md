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

**Snaplet 1.6.0** runs on Apple silicon with macOS 15 or later. Build with Xcode 26 or later for native Liquid Glass controls on macOS 26+.

```sh
git clone https://github.com/FivespeedDoc/Snaplet.git
cd Snaplet
./build.sh
open dist/Snaplet.app
```

On first capture, grant Snaplet access under **System Settings → Privacy & Security → Screen & System Audio Recording**. The build script signs the app locally. Editing an existing image requires no screen access.

## Capture shortcuts

Hold Control (⌃) and Shift (⇧) with the number key.

| Shortcut | Action |
| --- | --- |
| ⌃⇧1 | Toggle the menu bar panel |
| ⌃⇧2 | Select and copy text or a barcode |
| ⌃⇧3 / ⌃⇧4 / ⌃⇧5 | Capture a display, region or window |
| ⌃⇧6 | Select a scrolling area. Scroll down, then press the shortcut again to finish |
| ⌃⇧7 | Select a recording area. Press the shortcut again to stop |

Screenshots go to the clipboard by default. Click the preview to annotate or drag it into another app. For scrolling captures, leave some overlap between frames and scroll back slightly if the preview stops updating.

**Before sharing** · OCR and cutouts run on your Mac. History defaults to memory until you quit. Editable `.snaplet` projects include the original image. To redact details, cover them with an opaque shape and export a PNG.

Run `./test.sh` for functional tests and `./Tools/scroll-replay.sh` to check scrolling capture. For distribution, replace the `org.example` prefix throughout the project.
