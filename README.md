# Lagoon

A native macOS menu bar app that turns the MacBook notch into an interactive Dynamic Island.
Swift + SwiftUI/AppKit, macOS 26+, Apple Silicon, no third-party dependencies.

## Install

Lagoon needs a Mac with a notch, Apple silicon and macOS 26 or later.

1. Download `Lagoon-<version>.zip` from [Releases](https://github.com/imdarrenk/dynamic-lake/releases/latest) and open it.
2. Drag **Lagoon** to your Applications folder.
3. Lagoon isn't notarized by Apple yet, so macOS blocks it the first time. To allow it, run this once in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Lagoon.app
   ```

   Or open it, click **Done**, then go to **System Settings › Privacy & Security** and click **Open Anyway**.
4. Open Lagoon. The first-launch tour asks for the permissions each feature needs.

## Share a build

```bash
scripts/package.sh
```

This makes `dist/Lagoon-<version>.zip`. Attach it to a new release on GitHub (**Releases › Draft a new release**). Raise `CFBundleShortVersionString` in `Support/Info.plist` for each release.

With an Apple Developer account, set `LAGOON_DEVELOPER_ID` and `LAGOON_NOTARY_PROFILE` to sign and notarize it, so it opens without step 3. The top of `scripts/package.sh` shows how.

## Build & run (no Xcode needed)

```bash
scripts/build-app.sh release --run
```

- Output: `build/Lagoon.app`
- Build cache: `~/Library/Caches/Lagoon/.build`. It lives there because SwiftPM's build database breaks inside `~/Documents`.
- `scripts/build-app.sh debug --run` makes a debug build.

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
               ArtworkPalette, Visualiser (Core Animation), NowPlayingViews, AirPlayPicker
  Modules/Shelf/
               ShelfModels, ShelfStore (persistence), ClipboardMonitor, ThumbnailCache,
               DropCoordinator (drag → drop → absorb), Views/ (DropTargetView, ShelfView,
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
- [ ] Phase 7: Lock screen (experimental), polish
