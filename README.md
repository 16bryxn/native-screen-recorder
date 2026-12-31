<p align="center">
  <img src="docs/icon.png" width="128" alt="Native Screen Recorder icon">
</p>

<h1 align="center">Native Screen Recorder</h1>

<p align="center">
  A small, native macOS screen recorder with real system audio.<br>
  No BlackHole, no virtual audio devices, no setup.
</p>

<p align="center">
  <img alt="macOS 26+" src="https://img.shields.io/badge/macOS-26%2B-black?logo=apple">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-arm64-ff2d6f">
  <img alt="Swift" src="https://img.shields.io/badge/Swift-SwiftUI-orange?logo=swift&logoColor=white">
  <img alt="GPL-3.0 License" src="https://img.shields.io/badge/license-GPL--3.0-blue">
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/window-dark.png">
    <img src="docs/window-light.png" width="440" alt="Native Screen Recorder with two finished recordings">
  </picture>
</p>

Built on Apple's ScreenCaptureKit, it records your whole screen with system audio. Finished recordings wait
in the app, so you can trim them, drag them straight into another app, or save the ones worth keeping.

## Features

- **Records the main display at 60 FPS** (H.264, SDR) with **stereo system audio at 48 kHz**, captured
  directly by macOS. Your speaker and headphone setup is left alone.
- **Recordings wait in the app until you save them.** Nothing lands in your folders unless you press
  **Save…**. Unsaved recordings are deleted when you quit, and the app asks first.
- **Drag a recording anywhere:** drag its thumbnail into Finder, Messages, Mail, a chat app or an editor.
  The drop gets the real file, not a temporary copy.
- **Share** with the standard macOS share menu.
- **Rename** a recording in place. The file carries the new name when you drag or share it.
- **Edit:** play it back, trim it with QuickTime-style handles, remove the audio, and preview the result
  before you apply it. If you edit a recording you already saved, the saved file isn't touched; the edited
  copy waits in the app until you save it.
- **Remove** takes a recording off the list. An unsaved one goes to the Trash; a saved one stays where you saved it.
- **Save…** opens a save panel that starts in `~/Movies`, and you can pick any folder. Once saved, click
  **Saved in …** under the name to show the file in Finder.

## Requirements

- An Apple Silicon Mac
- macOS 26 (Tahoe) or newer
- Xcode or the Xcode Command Line Tools, only if you build it yourself

## Download

Grab **NativeScreenRecorder-1.0.1.dmg** from the [latest release](https://github.com/16bryxn/native-screen-recorder/releases/latest),
open it, and drag the app into **Applications**.

The app isn't notarized by Apple (that needs a paid developer account), so the first time you open it macOS
says it can't check it for malware. To open it anyway:

1. Try to open the app once, then click **Done**.
2. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to
   *Native Screen Recorder*.
3. Confirm with your password or Touch ID. After that it opens normally.

Only do this if you trust the download. If you'd rather not, build it yourself from the source below:
it's one Swift file you can read first.

## Build it yourself

You need Xcode or the Xcode Command Line Tools (`xcode-select --install`). Then:

```sh
git clone https://github.com/16bryxn/native-screen-recorder.git
cd native-screen-recorder
./build.sh
```

`build.sh` compiles the app into `build/Native Screen Recorder.app` and opens it. To keep it, drag the app
into `/Applications`.

### Screen recording permission

The first time you start a recording, macOS asks for permission. If it doesn't, or recording fails, go to:

**System Settings → Privacy & Security → Screen & System Audio Recording**

Turn on **Native Screen Recorder**, then quit and reopen the app.

The build is signed ad hoc, so macOS treats every rebuild as a new app. After rebuilding, you may need to turn
the permission off and on again. To clear an old entry:

```sh
tccutil reset ScreenCapture io.github.16bryxn.NativeScreenRecorder
```

## Where recordings live

| State | Location |
|---|---|
| Not saved yet | `~/Library/Caches/Native Screen Recorder/Recordings/` (cleared when the app quits) |
| Saved | Wherever you saved it (`~/Movies` by default) |

## How it works

Everything is in one Swift file, [`NativeScreenRecorder.swift`](NativeScreenRecorder.swift):

- `SCStream` with `capturesAudio = true` and `excludesCurrentProcessAudio = true` captures the screen and
  system audio. `SCRecordingOutput` writes the MP4 directly, with no manual sample-buffer plumbing.
- The holder is plain SwiftUI. Dragging goes through a small AppKit `NSDraggingSource` that hands over the
  file URL itself, so receiving apps get the original file at its real path.
- The editor uses AppKit's `AVPlayerView`, which has the built-in trim UI. `AVMutableComposition` and a
  passthrough `AVAssetExportSession` cut the clip without re-encoding.

## License

Copyright (c) 2026 16bryxn. Licensed under the GNU General Public License v3.0. See [LICENSE](LICENSE).
Releases before this change were MIT-licensed.

---

<p align="center"><sub>Made with the help of Claude.</sub></p>
