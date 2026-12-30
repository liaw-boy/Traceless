<p align="center">
  <img src="docs/images/icon.png" alt="Traceless icon" width="112">
</p>

<h1 align="center">Traceless</h1>

<p align="center">
  Removes Mac apps along with the settings, caches, drivers and background services they leave behind.<br>
  Everything goes to the Trash, so you can get it back until you empty it.
</p>

<p align="center">
  <a href="https://github.com/liaw-boy/Traceless/releases/latest/download/Traceless.dmg"><b>Download Traceless.dmg</b></a> ·
  <a href="#install">Install</a> ·
  <a href="#features">Features</a> ·
  <a href="#updates-and-going-back">Updates and going back</a> ·
  <a href="README.md">繁體中文</a>
</p>

<p align="center">
  <img src="docs/images/apps.png" alt="The Applications page in Traceless: a list of apps on the left, the size and related files of the selected app on the right, and a Move to Trash button below" width="810">
</p>

<p align="center"><sub>The apps and data in the pictures are made up.</sub></p>

## Requirements

- macOS 14 or later on a Mac with Apple silicon. The download does not include an Intel version.
- The interface is in Traditional Chinese only.

## Install

1. Download `Traceless.dmg` from [Releases](https://github.com/liaw-boy/Traceless/releases/latest), open it and drag Traceless into Applications.
2. macOS blocks the first launch because the app is not notarized by Apple:
   - **macOS 15 or later**: press Done, then go to System Settings › Privacy & Security and press Open Anyway near the bottom.
   - **macOS 14**: right-click the app, choose Open, then press Open again.

   You can also remove the download quarantine flag in Terminal. This **skips the macOS (Gatekeeper) first-launch check** for this one app, so only use it on a copy from this project's Releases page:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Traceless.app
   ```
3. Grant Full Disk Access: System Settings › Privacy & Security › Full Disk Access, press +, add Traceless and turn it on. Traceless works without it, but cannot remove sandbox containers (`~/Library/Containers`).

## Quick start

1. Pick an app on the Applications page. Its related files and their sizes appear on the right.
2. Look through the ticked items and untick anything you want to keep.
3. Press Move to Trash (Cmd+Delete).

## Features

- **Applications**: lists the apps on this Mac. Filter by third-party, unused for more than 90 days, or system; sort by size, last opened, last modified or name.
- **Related files**: matches the bundle ID and name against preferences, Application Support, caches, containers, logs, launch agents and daemons, helper tools and virtual audio drivers in `~/Library` and `/Library`. Background services in your home folder that only share a name are listed but not ticked.
- **Reset**: keeps the app and clears only the personal data you tick, for when an app misbehaves.
- **Drop to remove**: drag in an `.app`, or choose one to analyse. For apps outside the Applications folders, only the data can be removed.
- **Leftovers**: finds folders left by apps that are already gone. Nothing is ticked by default.
- **Drivers and background items**: lists third-party drivers, virtual audio and camera devices, network extensions, startup services and helpers, says what each is for, and marks those whose app is gone. Items macOS only lets you turn off in System Settings get a button that takes you there.
- **Appearance**: follow the system, light or dark.

<p align="center">
  <img src="docs/images/drivers.png" alt="The Drivers and Background page: virtual audio devices, background services and network extensions grouped by vendor, marked as in use or belonging to a removed app" width="810">
</p>

## Safety

- **Items go to the Trash and are never deleted permanently.** Each path must pass `PathUtils.isSafeToDelete`, which refuses `..`, control characters, case aliases and symlinked parents that lead to protected places. Personal folders, certificates and Apple databases are never touched.
- System apps cannot be removed, and data of Apple apps is not ticked in advance.
- Traceless asks a running app to quit normally and stops if it stays open, for example because of an unsaved document. The exception is a background process of an app that is already gone: after you press the button to end it, it is force-quit if it has not responded in about 2 seconds.
- When files in system folders need administrator rights, macOS asks for the password once for the whole batch. Traceless never sees it.

## Updates and going back

Traceless checks for updates regularly and installs them in the app; you can also check from the Traceless menu. Changes in each version are listed in [`CHANGELOG.md`](CHANGELOG.md) (in Chinese).

> **Grant Full Disk Access again after each update.** The app is signed ad hoc, so macOS treats every new build as a different app.

To go back to an earlier version:

1. Quit Traceless and download the `Traceless.dmg` of the version you want from [Releases](https://github.com/liaw-boy/Traceless/releases).
2. Drag it into Applications and choose Replace.
3. Repeat steps 2 and 3 under [Install](#install).

The older version will still offer you the newer one. To stay on it, skip that version in the update window.

## Privacy and network

The only network use is checking for and downloading updates from GitHub. No data about you is sent and there are no analytics. The update list and the update file must both pass an EdDSA signature check before anything is installed.

## Known limits

- The app is not notarized, so you have to allow the first launch by hand and grant Full Disk Access again after each update.
- Some drivers and network extensions can only be turned off in System Settings.
- Leftovers are found by bundle ID and name. Files with an unrelated name can be missed, so look through the list before removing.

## Build from source

```bash
swift build          # debug build
swift run Traceless  # run it
swift test           # unit tests
./bundle.sh          # make Traceless.app and Traceless.dmg (ad-hoc signed)
```

Needs Swift 5.10 or later. To keep Full Disk Access across updates of your own builds, sign with a fixed identity: `SIGN_IDENTITY="certificate name" ./bundle.sh`.

## Licence

[MIT](LICENSE)
