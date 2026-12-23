<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="ComBeGone icon">
</p>

<h1 align="center">ComBeGone</h1>

<p align="center">
  <b>Commercials, be gone.</b><br>
  Drop a TV recording on the window and get it back without the ads. Free, open source, and made for the Mac.
</p>

<p align="center">
  <a href="https://github.com/ceadd/combegone/releases/latest"><b>⬇︎ Download for Mac</b></a>
  &nbsp;·&nbsp; Apple Silicon · macOS 14+
  &nbsp;·&nbsp; Made by CEADD (Chad L)
  &nbsp;·&nbsp; <a href="#-support-combegone">☕ Donate</a>
</p>

## ☕ Support ComBeGone

> **ComBeGone is free, with no ads (obviously), no tracking, and no subscription. It's built and maintained by one person in their spare time.**
>
> If it's saved you from sitting through hours of commercials, consider sending a few bucks in Bitcoin. Every donation, however small, keeps updates coming: new fixes, better detection, and support for more channels.
>
> **Bitcoin:** `bc1qcz9j8l67glnq72xmxn82gctz2pc2wapq05cnyw`
>
> <details><summary>Show QR code</summary><br><img src="docs/images/bitcoin-qr.png" width="200" alt="Bitcoin QR code for bc1qcz9j8l67glnq72xmxn82gctz2pc2wapq05cnyw"></details>
>
> Not into crypto? A ⭐ on this repo helps more people find it, and that's free.

<p align="center">
  <img src="docs/images/main-working.png" width="720" alt="ComBeGone removing commercials from a batch of recordings">
</p>

## Why

[Comskip](https://github.com/erikkaashoek/Comskip) is the best free tool for finding commercials in recordings, but it's a command-line program with hundreds of settings. ComBeGone wraps it, and [FFmpeg](https://ffmpeg.org) for the cutting, in a simple app. There's nothing to install and no Terminal involved.

## Features

- **Drag and drop:** drop one file or a whole stack on the window, the Dock icon, or use **Open With → ComBeGone**. Each file gets its own progress bar.
- **Your original stays safe:** the cleaned copy is saved next to it as `Name (no ads)`. Prefer one file? Switch on *Replace the original file* in Settings; the original goes to the Trash.
- **Clean cuts:** the video is copied without quality loss when that gives clean cuts, as it does for most broadcast recordings. When it would leave ads behind, the video is re-encoded so the cuts are exact.
- **Tuned for cable TV:** uses the channel logo, silence, and scene changes, not just black frames, so breaks on channels that skip black frames are still caught.
- **Protect the credits:** *Never cut the last N seconds* keeps end credits from being trimmed.
- **Everything built in:** Comskip and FFmpeg are bundled inside the app. Nothing else to install.
- **Automatic updates:** new versions install themselves, no re-downloading.

## Getting started

1. Download **ComBeGone.zip** from [Releases](https://github.com/ceadd/combegone/releases/latest), unzip it, and drag **ComBeGone** into your **Applications** folder.
2. Open it. The first time, macOS will warn that it "can't verify" the app. That's because ComBeGone isn't signed with a paid Apple developer certificate, not because anything is wrong. Get past it **once** with either option:

   **Option A: Terminal (quickest).** Paste this and press Return:
   ```bash
   xattr -cr /Applications/ComBeGone.app
   ```
   Then open ComBeGone normally.

   **Option B: System Settings (no Terminal).** Try to open ComBeGone and click **Done** on the warning. Go to **System Settings → Privacy & Security**, scroll down, click **Open Anyway** next to ComBeGone, and confirm.

3. Drop a recording on the window. That's it.

### Updates

ComBeGone updates itself. When a new version comes out, it downloads in the background and a banner appears. Click **Restart Now**, or just keep working and it installs the next time you quit. Updates are signed, and ComBeGone refuses any that weren't made with the project's key. They also clear the security flag automatically, so you won't see the warning again. You can turn this off in **Settings → General → Updates**.

> Upgrading from 1.0.2 or older? Those versions can't update themselves. Download the latest version once by hand (and run the command above again); after that it's automatic.

## Settings

Click the ⚙︎ in the top-right corner. The defaults work well, so you only need these if a recording comes out wrong.

<p align="center">
  <img src="docs/images/settings-general.png" width="420" alt="General settings">
  &nbsp;
  <img src="docs/images/settings-detection.png" width="420" alt="Detection settings">
</p>

| Problem | Try this |
|---|---|
| End credits get cut | **Never cut the last**: about the length of the credits (e.g. 60 s) |
| The show's opening gets cut | **Never cut the first**: e.g. 60–90 s |
| Some ads slip through | **Use custom detection settings**, then turn on more cues under **Look for** |
| You have your own tuned `~/.comskip.ini` | General → **Use my ~/.comskip.ini** |

**About cut accuracy:** video can only be copied from certain frames (keyframes), and some recordings have them many seconds apart. *Automatic* re-encodes the video when copying would leave more than about a second of ads at a cut. Choose *Always lossless* or *Always exact* under **Settings → General → Cutting** to override that.

## About and licenses

<p align="center">
  <img src="docs/images/about.png" width="420" alt="About ComBeGone, with licenses for every bundled component">
</p>

ComBeGone is free software under the **GNU GPL v2 or later**. It bundles Comskip (GPL-2.0), FFmpeg 6.1.7 (GPL build) and Argtable 2.13 (LGPL). The full license text of each is in the app under **ComBeGone → About ComBeGone** and in [`THIRD_PARTY.md`](THIRD_PARTY.md).

## Building from source

You need Xcode, plus `autoconf`, `automake`, `libtool` and `pkg-config` (e.g. from Homebrew). These are only needed to build; the app doesn't use them.

```bash
make        # builds ffmpeg + comskip (first time ~10–20 min), then build/ComBeGone.app and build/ComBeGone.zip
make test   # unit tests; see scripts/make-samples.sh for the slower tests with real video
```

To refresh the screenshots in this README: `scripts/screenshots.sh demo1.ts demo2.ts …`
