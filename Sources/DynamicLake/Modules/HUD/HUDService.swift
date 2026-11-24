import AppKit
import ApplicationServices
import Combine
import CoreAudio
import SwiftUI

enum HUDKind: Equatable {
    case volume, brightness, keyboard
}

/// What the level belongs to: the current output device or display.
struct HUDTarget: Equatable {
    let name: String
    let symbol: String
    /// The device's own artwork (AirPods, a speaker, a display), shown in
    /// place of the level glyph. Nil for the Mac itself.
    var art: DeviceArt? = nil
}

/// View model for the volume / brightness / keyboard-backlight HUD. Owns the
/// event tap, applies each key press itself (since the key is swallowed),
/// and shows the level in the island.
@MainActor
final class HUDService: ObservableObject {
    @Published private(set) var kind: HUDKind = .volume
    @Published private(set) var level: Float = 0
    @Published private(set) var muted = false
    /// The speaker, headphones or display being adjusted.
    @Published private(set) var target: HUDTarget?
    /// Bumped when a key is pressed at the end of the range (icon bounces).
    @Published private(set) var limitBump = 0
    /// Accessibility is missing, so the system HUD is still showing.
    @Published private(set) var needsPermission = false

    private let controller: IslandController
    private let prefs = Preferences.shared
    private var tap: MediaKeyTap?
    private var permissionTimer: Timer?
    private var brightnessAnim: Timer?
    private var brightnessTarget: Float?
    private var brightnessFrom: Float = 0
    private var brightnessStep = 0
    private var promptWindow: NSWindow?
    private var changeObservers: [(NotificationCenter, NSObjectProtocol)] = []

    static let lifetime: TimeInterval = 1.6

    init(controller: IslandController) {
        self.controller = controller
    }

    // MARK: Lifecycle

    func start() {
        guard prefs.hudEnabled else { return }
        if AXIsProcessTrusted() {
            needsPermission = false
            startTap()
        } else {
            needsPermission = true
            islandLog.info("HUD: waiting for Accessibility permission")
            if !prefs.accessibilityPromptShown { showPermissionPrompt() }
            pollPermission()
        }
    }

    func stop() {
        tap?.stop()
        tap = nil
        permissionTimer?.invalidate()
        permissionTimer = nil
        brightnessAnim?.invalidate()
        brightnessAnim = nil
        controller.remove(.hud)
    }

    private func startTap() {
        guard tap == nil else { return }
        ControlAvailability.shared.load()
        observeChanges()
        let t = MediaKeyTap(shouldHandle: { Self.shouldHandle($0, $1) }) { [weak self] key, mods in
            self?.handle(key, mods)
        }
        if t.start() {
            tap = t
            islandLog.info("HUD: media key tap running")
        } else {
            // Trusted but the tap still failed (stale signature): keep waiting.
            needsPermission = true
            pollPermission()
        }
    }

    /// Keeps the cached availability current and the tap alive: macOS can
    /// leave a tap disabled across sleep, and an output or display change
    /// can make a key uncontrollable (it then goes to macOS on purpose).
    private func observeChanges() {
        guard changeObservers.isEmpty else { return }
        let wnc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            changeObservers.append((wnc, wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    ControlAvailability.shared.refresh()
                    self?.tap?.ensureEnabled()
                }
            }))
        }
        let nc = NotificationCenter.default
        changeObservers.append((nc, nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                   object: nil, queue: .main) { _ in
            ControlAvailability.shared.refresh()
        }))
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, nil) { _, _ in
            ControlAvailability.shared.refresh()
        }
    }

    /// Cheap (one syscall); runs only while permission is missing.
    private func pollPermission() {
        guard permissionTimer == nil else { return }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AXIsProcessTrusted() else { return }
                self.permissionTimer?.invalidate()
                self.permissionTimer = nil
                self.needsPermission = false
                self.promptWindow?.close()
                self.startTap()
            }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        permissionTimer = t
    }

    /// Opens System Settings › Privacy & Security › Accessibility, after
    /// asking macOS to list the app there.
    func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        pollPermission()
    }

    func showPermissionPrompt() {
        prefs.accessibilityPromptShown = true
        if let promptWindow {
            promptWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = AccessibilityPromptView(
            grant: { [weak self] in
                self?.promptWindow?.close()
                self?.requestPermission()
            },
            keepSystem: { [weak self] in
                self?.promptWindow?.close()
                self?.prefs.hudEnabled = false
                self?.stop()
            })
        promptWindow = PromptWindow.make(view: view, title: "Volume & Brightness")
        promptWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Keys

    /// Runs on the tap thread; everything it touches is thread-safe.
    nonisolated private static func shouldHandle(_ key: MediaKey, _ mods: NSEvent.ModifierFlags) -> Bool {
        // ⌥ alone: let macOS open Sound / Displays settings, as usual.
        if mods.contains(.option) && !mods.contains(.shift) { return false }
        return ControlAvailability.shared.can(key.kind)
    }

    private func handle(_ key: MediaKey, _ mods: NSEvent.ModifierFlags) {
        ControlAvailability.shared.refresh()
        // ⌥⇧ + key: quarter steps, like macOS.
        let step: Float = mods.contains([.option, .shift]) ? 1 / 64 : 1 / 16
        var hitLimit = false

        func stepped(_ value: Float, _ dir: Float) -> Float {
            let snapped = (value / step).rounded() * step
            let next = min(1, max(0, snapped + dir * step))
            hitLimit = next == value && (next == 0 || next == 1)
            return next
        }

        switch key {
        case .volumeUp, .volumeDown:
            let wasMuted = VolumeControl.isMuted
            if wasMuted && key == .volumeUp { VolumeControl.isMuted = false }
            let v = stepped(VolumeControl.volume, key == .volumeUp ? 1 : -1)
            VolumeControl.volume = v
            let m = key == .volumeDown && wasMuted
            show(.volume, level: v, muted: m)
            // ⇧ flips the "play feedback" setting for this press, as in macOS.
            let shiftOnly = mods.contains(.shift) && !mods.contains(.option)
            if !m, VolumeFeedback.enabled != shiftOnly { VolumeFeedback.play() }
        case .mute:
            let m: Bool
            if VolumeControl.hasMute {
                m = !VolumeControl.isMuted
                VolumeControl.isMuted = m
            } else {
                m = VolumeControl.volume > 0
                if m { VolumeControl.volume = 0 }
            }
            show(.volume, level: VolumeControl.volume, muted: m)
        case .brightnessUp, .brightnessDown:
            let base = brightnessTarget ?? BrightnessControl.brightness
            let b = stepped(base, key == .brightnessUp ? 1 : -1)
            animateBrightness(to: b)
            show(.brightness, level: b, muted: false)
        case .keyboardUp, .keyboardDown:
            let kb = KeyboardBacklightControl.shared
            let b = stepped(kb.brightness, key == .keyboardUp ? 1 : -1)
            kb.set(b)
            show(.keyboard, level: b, muted: false)
        case .keyboardToggle:
            let b = KeyboardBacklightControl.shared.toggle()
            show(.keyboard, level: b, muted: false)
        }
        if hitLimit { limitBump &+= 1 }
    }

    private func show(_ kind: HUDKind, level: Float, muted: Bool) {
        let target = Self.target(for: kind)
        withAnimation(Motion.small) {
            self.target = target
            self.kind = kind
            self.level = level
            self.muted = muted
        }
        controller.register(Activity(id: .hud, priority: .hud, lifetime: Self.lifetime, wideWings: true))
        // Grow into a peek with the full level bar rather than retargeting
        // the wings (which dipped and showed the notch over music).
        controller.peek(.hud, duration: Self.lifetime + 0.4)
    }

    /// Sets the level from the peek's slider (dragged with the pointer).
    func setLevel(_ value: Float) {
        let v = min(1, max(0, value))
        switch kind {
        case .volume:
            if VolumeControl.isMuted { VolumeControl.isMuted = false }
            VolumeControl.volume = v
        case .brightness:
            brightnessAnim?.invalidate()
            brightnessAnim = nil
            brightnessTarget = nil
            BrightnessControl.set(v)
        case .keyboard:
            KeyboardBacklightControl.shared.set(v)
        }
        muted = false
        level = v
        // Keep the HUD alive while it's being dragged.
        controller.register(Activity(id: .hud, priority: .hud, lifetime: Self.lifetime, wideWings: true))
    }

    /// Slider let go: one feedback blip at the new volume, like Control Centre.
    func endDrag() {
        if kind == .volume, !muted, level > 0, VolumeFeedback.enabled { VolumeFeedback.play() }
    }

    private static func target(for kind: HUDKind) -> HUDTarget? {
        switch kind {
        case .volume:
            return VolumeControl.outputDevice
        case .brightness:
            let name = BrightnessControl.builtInDisplay.flatMap { id in
                NSScreen.screens.first {
                    ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
                }?.localizedName
            }
            return HUDTarget(name: name ?? "Built-in Display", symbol: "laptopcomputer")
        case .keyboard:
            return HUDTarget(name: "Keyboard", symbol: "keyboard")
        }
    }

    /// Brightness glides to the new step (~120 ms) the way macOS does.
    private func animateBrightness(to target: Float) {
        brightnessAnim?.invalidate()
        brightnessTarget = target
        brightnessFrom = BrightnessControl.brightness
        brightnessStep = 0
        let t = Timer(timeInterval: 0.015, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let target = self.brightnessTarget else { timer.invalidate(); return }
                self.brightnessStep += 1
                let p = Float(self.brightnessStep) / 8
                let eased = 1 - (1 - p) * (1 - p)
                BrightnessControl.set(self.brightnessFrom + (target - self.brightnessFrom) * eased)
                if self.brightnessStep >= 8 {
                    timer.invalidate()
                    self.brightnessAnim = nil
                    self.brightnessTarget = nil
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        brightnessAnim = t
    }
}
