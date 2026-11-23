import AppKit
import CoreGraphics

/// Hardware keys the HUD replaces.
enum MediaKey: Sendable {
    case volumeUp, volumeDown, mute
    case brightnessUp, brightnessDown
    case keyboardUp, keyboardDown, keyboardToggle

    /// NX_KEYTYPE_* codes from IOKit/hidsystem/ev_keymap.h.
    init?(nxCode: Int) {
        switch nxCode {
        case 0: self = .volumeUp
        case 1: self = .volumeDown
        case 7: self = .mute
        case 2: self = .brightnessUp
        case 3: self = .brightnessDown
        case 21: self = .keyboardUp
        case 22: self = .keyboardDown
        case 23: self = .keyboardToggle
        default: return nil
        }
    }

    var kind: HUDKind {
        switch self {
        case .volumeUp, .volumeDown, .mute: .volume
        case .brightnessUp, .brightnessDown: .brightness
        case .keyboardUp, .keyboardDown, .keyboardToggle: .keyboard
        }
    }
}

/// A session-level CGEventTap for NX_SYSDEFINED key events (volume,
/// brightness, keyboard backlight). Keys we handle are swallowed, so macOS
/// never draws its own overlay; anything else passes through untouched.
///
/// Needs Accessibility permission (an *active* tap that can drop events).
/// Runs on its own thread so a busy main thread can never make the system
/// time the tap out (which would lag every key press).
final class MediaKeyTap: @unchecked Sendable {
    /// Called on the tap thread: should this key be swallowed and handled?
    let shouldHandle: @Sendable (MediaKey, NSEvent.ModifierFlags) -> Bool
    /// Called on the main thread for every handled key-down (and repeat).
    let onKey: @MainActor (MediaKey, NSEvent.ModifierFlags) -> Void

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var thread: Thread?
    private var runLoop: CFRunLoop?

    init(shouldHandle: @escaping @Sendable (MediaKey, NSEvent.ModifierFlags) -> Bool,
         onKey: @escaping @MainActor (MediaKey, NSEvent.ModifierFlags) -> Void) {
        self.shouldHandle = shouldHandle
        self.onKey = onKey
    }

    var isRunning: Bool { tap != nil }

    /// Returns false when the tap can't be created (no Accessibility permission).
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        let mask = CGEventMask(1) << 14  // NX_SYSDEFINED
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: mediaKeyTapCallback, userInfo: me) else {
            return false
        }
        tap = port
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        source = src
        let t = Thread { [weak self] in
            guard let self else { return }
            let rl = CFRunLoopGetCurrent()
            self.runLoop = rl
            CFRunLoopAddSource(rl, src, .commonModes)
            CGEvent.tapEnable(tap: port, enable: true)
            CFRunLoopRun()
        }
        t.name = "app.dynamiclake.mediakeys"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
        return true
    }

    /// Turns the tap back on if macOS switched it off (e.g. across sleep).
    func ensureEnabled() {
        guard let tap, !CGEvent.tapIsEnabled(tap: tap) else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    func stop() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let runLoop, let source { CFRunLoopRemoveSource(runLoop, source, .commonModes) }
        if let runLoop { CFRunLoopStop(runLoop) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        source = nil
        runLoop = nil
        thread = nil
    }

    fileprivate func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }
        let data1 = ns.data1
        let code = (data1 & 0xFFFF_0000) >> 16
        let state = (data1 & 0xFF00) >> 8   // 0xA down, 0xB up
        guard let key = MediaKey(nxCode: code) else { return Unmanaged.passUnretained(event) }
        let mods = ns.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard shouldHandle(key, mods) else { return Unmanaged.passUnretained(event) }
        if state == 0xA {
            let onKey = self.onKey
            DispatchQueue.main.async { MainActor.assumeIsolated { onKey(key, mods) } }
        }
        return nil  // swallowed: no system HUD
    }
}

private func mediaKeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                 userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<MediaKeyTap>.fromOpaque(userInfo).takeUnretainedValue()
    return tap.handle(type: type, event: event)
}
