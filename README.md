# Lagoon

A native macOS menu bar app that turns the MacBook notch into an interactive Dynamic Island.
Swift + SwiftUI/AppKit, macOS 26+, Apple Silicon, no third-party dependencies.

## Download & install

**You'll need** a MacBook with a notch, Apple silicon (M1 or later) and macOS 26 or later.

1. Go to [Releases](https://github.com/imdarrenk/lagoon-dynamicisland/releases/latest) and download **Lagoon-&lt;version&gt;.zip** under Assets.
2. Open the zip from your Downloads folder. Safari usually unzips it for you.
3. Drag **Lagoon** into your **Applications** folder.
4. Allow it to open. Lagoon isn't notarized by Apple yet, so macOS stops it the first time with "Apple could not verify…". Either:
   - **Terminal:** run this once, then open Lagoon normally:

     ```bash
     xattr -dr com.apple.quarantine /Applications/Lagoon.app
     ```

   - **System Settings:** open Lagoon, click **Done**, go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**, then confirm.
5. Follow the welcome tour. It turns on Open at Login and asks for each permission only when it's needed.

### Permissions

| Permission | Used for | Without it |
| --- | --- | --- |
| Accessibility | Showing volume, brightness and keyboard backlight in the island | The usual system HUD appears instead |
| Calendars | The Calendar tab and meeting heads-ups | The Calendar tab stays empty |
| Camera | Mirror, only while it's open | Mirror is unavailable |

You can change these at any time in **System Settings › Privacy & Security**.

### Updating

Lagoon checks its releases on GitHub once a day and puts a dot on the menu bar icon when there's a newer one. Click the icon › **Update to Lagoon…**, then **Update and Relaunch**. Your settings and Shelf are kept. To check yourself or turn the daily check off, go to **Settings… › General › Software Update**.

Version 1.3.0 and earlier can't update themselves. Download the newer zip, quit Lagoon (menu bar icon › **Quit Lagoon**), replace the copy in Applications and repeat step 4. You may need to allow Accessibility again, this once.

### Uninstalling

Quit Lagoon and move it to the Trash. To remove its data too, delete `~/Library/Application Support/Lagoon`.

## Using Lagoon

Lagoon lives in the notch and in the menu bar.

**The island**
- **Hover** over the notch to peek at what's happening. With several activities running, the main one first shows both its sides for a moment (Settings → General → Full View Duration).
- **Click** to open the full panel. Click outside it, or move away, to close it.
- **Swipe with two fingers** sideways on the open panel to switch tabs, or click a tab icon.
- **Right-click** an activity to hide it until it changes, hide it for an hour, or mute a music app.

**Tabs**
- **Now Playing:** artwork, playback controls, scrubbing and an AirPlay button for Music, Spotify and other players. With Music, a Save button takes AirPlay's place and adds the song to Favourites. With Spotify, connect your account in Settings → Now Playing to get a Save button that adds songs to Liked Songs and shows which are already there (you'll need a Client ID from your own app in the Spotify Dashboard, which needs Premium). Click the title to open the app that's playing. While that app is in front, the island steps aside (you can turn this off in Settings).
- **Shelf:** drag files onto the notch to hold them. Drop on **AirDrop** or **Share** to send them. The Shelf keeps its own copies, so you can eject the disk they came from. Drag them back out whenever you need them, and Lagoon asks whether to remove them.
- **Convert:** drag pictures, PDFs, video, audio or documents to the notch and choose **Convert**, then drop on a format. For pictures you can then choose a resolution, and for PDFs how far to compress them or a file size to stay under. The converted file goes on your Shelf and the original isn't changed. MP3, and opening formats such as MKV and OGG, need [ffmpeg](https://ffmpeg.org) (`brew install ffmpeg`). Converting a Word file to anything but PDF keeps the text and leaves out pictures.
- **Calendar:** today's events and a month view. Lagoon gives you a heads-up 10 minutes before a meeting.
- **Mirror:** a quick camera check before a call.
- **Claude Code:** see when your Claude Code sessions are working or waiting, and an estimate of your plan usage.
- **Teleprompter:** read a script that scrolls just under the camera, at the speed you choose. The island stays open while it plays.
- **Live tabs** such as Battery, Bluetooth, Downloads and Drives appear while they're relevant: charging, AirPods connecting, a download in progress, or a drive plugged in.

**Clipboard history.** Press **⌃⌘V** anywhere to see what you've copied recently, then click an item to copy it again. You can change the shortcut in Settings.

**Settings.** Click the menu bar icon › **Settings…** (⌘,), or open Lagoon again from Applications. You can choose which activities appear, the island's height, and more.

## Share a build

```bash
scripts/package.sh
```

This makes `dist/Lagoon-<version>.zip`. Attach it to a new release on GitHub (**Releases › Draft a new release**). Raise `CFBundleShortVersionString` in `Support/Info.plist` for each release.

Lagoon's updater needs the tag to be `v<version>`, the zip to keep its name, and the release to be marked latest. It only installs builds signed with the certificate in `LagoonUpdateCertificate` (`Support/Info.plist`), so keep a backup of your "Lagoon Local" identity.

With an Apple Developer account, set `LAGOON_DEVELOPER_ID` and `LAGOON_NOTARY_PROFILE` to sign and notarize it, so it opens without step 3. The top of `scripts/package.sh` shows how.

## Build & run (no Xcode needed)

```bash
scripts/build-app.sh release --run
```

- Output: `build/Lagoon.app`
- Build cache: `~/Library/Caches/Lagoon/.build`. It lives there because SwiftPM's build database breaks inside `~/Documents`.
- `scripts/build-app.sh debug --run` makes a debug build, which adds a **Debug** menu for simulating activities.

### Stable signing (recommended before Phase 4)

macOS ties privacy permissions such as Accessibility to the code signature. An ad-hoc signed app loses them on every rebuild. Run this once:

```bash
scripts/setup-signing.sh
```

It creates a self-signed identity called "Lagoon Local" in your login keychain. The build script uses it automatically from then on.

## Project layout

```
Sources/Lagoon/
  App/         main.swift, AppDelegate, MenuBarController
  Core/        IslandController (state machine, layout, activity priorities),
               Activity, ModuleHub
  Window/      IslandPanel, IslandWindowManager, NotchGeometry, HitTestMask
  Shapes/      NotchShape (animatable outline)
  Animations/  Springs (motion tokens), Transitions, MarqueeText
  Views/       IslandRootView, ActivityViews (wings, peek, split bubble), ExpandedView
  Modules/NowPlaying/
               NowPlayingService (view model), MediaRemoteBackend, AppleScriptBackend,
               ArtworkPalette, Visualiser (Core Animation), NowPlayingViews, LibrarySave
  Modules/Shelf/
               ShelfModels, ShelfStore (persistence), ClipboardMonitor, ThumbnailCache,
               DropCoordinator (drag → drop → absorb), Converter, Views/ (DropTargetView, ShelfView,
               ShelfInteraction)
  Modules/HUD/ MediaKeyTap (CGEventTap), SystemControls (CoreAudio volume,
               DisplayServices / CoreBrightness brightness), HUDService, HUDViews
  Modules/Battery/
               BatteryService (IOPowerSources, alerts), BatteryViews
  Modules/Bluetooth/
               BluetoothService (IOBluetooth connect/disconnect, battery), DeviceViews
  Core/HotKey  Carbon global hotkey (⌃⌘V, no Accessibility needed)
  Settings/    Preferences, PermissionPrompt (Accessibility onboarding)
Bridge/        MediaRemoteBridge.m (dylib) + mediaremote.pl (loaded by /usr/bin/perl)
Support/       Info.plist, entitlements
scripts/       build-app.sh, setup-signing.sh
```

## Toolchain notes

- The Command Line Tools ship without SwiftUI's macro plugin, so **`@State` / `@Entry` can't be used**. Use `State(initialValue:)` with `.wrappedValue` instead. `@Published`, `@ObservedObject` and `@Namespace` work fine.
- The package uses Swift 5 language mode.
- Continuous animations that would update SwiftUI every frame re-lay out the whole hosting view (~7% CPU). Loop-forever motion (the visualiser) uses CALayer animations, which the window server runs with no app CPU.
- Debug log: `/usr/bin/log stream --level info --predicate 'subsystem == "app.lagoon"'` shows state changes and Now Playing events.

## Phase status

- [x] **Phase 1:** window, notch detection, animatable NotchShape, hover/click, state machine
- [x] **Phase 2:** activity priorities, takeover squish, split bubble, peek; Now Playing (MediaRemote via perl adapter, AppleScript fallback)
- [x] **Phase 3:** drag-to-notch drop target (Share / Hold split, absorb animation), Shelf tab (thumbnails, drag out, click to copy, context menu, pin, search, expiry), clipboard history (⌃⌘V). Data: `~/Library/Application Support/Lagoon/Shelf/`
- [x] **Phase 4:** volume / brightness / keyboard-backlight HUD in the wings (CGEventTap, Accessibility onboarding, ⌥ passes through to the system HUD), battery alerts (plugged in, unplugged, 20 % / 10 %, charged) and optional battery wing, AirPods / Bluetooth connect with battery ring
- [x] **Phase 5:** Calendar tab (day column with tinted event pills, month grid, tap a day, access asked on first open) and a meeting heads-up 10 min before start; download progress from ~/Downloads (browser progress or growing `.download` / `.crdownload` / `.part` files) with a Done peek and Show in Finder
- [x] **Phase 6:** Settings window (menu bar › Settings… ⌘, or reopen the app: General, Now Playing, Shelf & Clipboard, Volume & Battery, Calendar & Downloads, About), first-launch tour with in-context Accessibility and Calendar requests, Open at Login via `SMAppService`
