# Displayit 1.1 for Mac

Preview your edit on a phone while you work in Premiere Pro, After Effects or DaVinci Resolve. Check captions, framing and sound in a simulated social feed before exporting.

**[Download Displayit.zip for Apple silicon](https://github.com/Maxrur/Displayit/releases/latest/download/Displayit.zip)** · [Release notes](https://github.com/Maxrur/Displayit/releases/latest) · [Masrur Artworks](https://masrurart.com/tool-displayit.html)

> **Opening it for the first time?** Apps from outside the App Store can show a warning the first time you open them. On a Mac, go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**. This is normal for independent apps, and you only need to do it once.

![Displayit preview on a phone](Brand/Marketing/Displayit-Marketing.png)

## Install on your Mac

1. Use an Apple silicon Mac with macOS 14 or later. Download **Displayit.zip** from the release assets. The automatically generated source archives are for developers.
2. If updating, quit Displayit with **⌘Q**. Unzip the download, move **Displayit.app** to Applications, replace the previous copy if prompted and open it.
3. This build is ad hoc signed and has no Apple notarization. If macOS cannot verify the developer, first check that the ZIP came from the official release and matches the SHA-256 listed there. Follow [Apple’s first-open guidance](https://support.apple.com/en-us/102445) only if you trust the download. Stop if macOS reports malware or damage.
4. Allow Displayit to record the screen and system audio in **System Settings → Privacy & Security**. Quit with **⌘Q** and open Displayit again. Keep it running.

## Connect your phone

Connect both devices to the same trusted Wi-Fi. Displayit sends video and audio over unencrypted local HTTP. Keep the QR code and the full link private. Quit Displayit to stop sharing.

- **iPhone or iPad** — Scan the Mac’s QR code with Camera. Open the link in **Safari or Chrome**. To switch browsers, copy the entire link into the browser you prefer.
- **Android** — Scan with Camera or Google Lens and open the link in **Chrome**.

Allow local network access if asked. Tap **Start preview**, then play your timeline. You only install Displayit on the Mac. There is no phone app to renew.

For a shortcut in Safari or Chrome on iPhone, use **Share → Add to Home Screen** if offered. In Chrome on Android, use **⋮ → Add to Home screen**. Rescan the current QR code if your Mac changes networks.

## Send just the video

Leave **Find the video automatically** on. Play a well-lit frame and check **Now sending** on the Mac. For a dedicated video feed, select the Displayit screen in your editor.

| Editor | Where to choose Displayit |
| --- | --- |
| Premiere Pro | Settings → Playback → Enable Mercury Transmit → Displayit |
| After Effects | Settings → Video Preview → Enable Mercury Transmit → Displayit |
| DaVinci Resolve | Workspace → Video Clean Feed → Displayit, where available |

If rulers, panels or a timecode appear, click **Select by hand**, drag around the picture inside the viewer and press **Return**. Repeat after resizing your editor. **Whole screen** includes the desktop.

## Check the result

Swipe the frame names to choose Reel, Story, Post, Carousel, Shorts, YouTube, Facebook or Clean. Tap the picture to hide or show the controls. Use **Fit** to keep the whole frame visible. **Fill** crops the picture to cover the preview. A landscape video can have empty space above and below in a portrait Reel.

Keep **Editors only** selected for the timeline. **All Mac audio** also shares other apps and alerts. In Carousel, tap **Save frame** at each playhead position and swipe to compare. Reloading clears these temporary frames.

## Troubleshooting

- **Page won’t open** — Scan the current code or use **Copy link** on the Mac. Guest Wi-Fi, a VPN or a firewall may block local connections.
- **Black or frozen picture** — Check screen recording permission, quit and reopen Displayit, then play a bright frame. Check whether you froze the preview. Use **Select by hand** if needed.
- **No sound** — Play a section with audio, turn up the phone’s media volume and tap **Muted** or **Enable audio**. If **No signal** persists, check Mac audio permissions and the selected audio source.

## Build from source

With Xcode installed and selected on Apple silicon, run `./build-mac.sh` to build the Mac app. Run `./make-share.sh` to produce `build/Displayit.zip`. The optional `./install.sh` replaces the app in your user Applications folder and installs the Resolve launcher.

© 2026 Masrur Ahmed. All rights reserved. See [LICENSE.txt](LICENSE.txt).
