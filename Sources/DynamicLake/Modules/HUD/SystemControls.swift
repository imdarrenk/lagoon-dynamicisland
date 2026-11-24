import AppKit
import AVFoundation
import AudioToolbox
import CoreAudio
import CoreGraphics
import ObjectiveC

/// The three levels the HUD can change. Every method is thread-safe: the
/// event tap asks `canControl` from its own thread to decide, synchronously,
/// whether to swallow a key.

// MARK: - Volume (CoreAudio, public)

enum VolumeControl {
    private static var system: AudioObjectID { AudioObjectID(kAudioObjectSystemObject) }

    static var defaultOutput: AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let err = AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &id)
        return err == noErr && id != 0 ? id : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func isSettable(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> Bool {
        var addr = address(selector)
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable.boolValue
    }

    /// False for outputs with no software volume (HDMI, some interfaces); the
    /// key then goes to macOS, which shows its own "not adjustable" HUD.
    static var canControl: Bool {
        guard let d = defaultOutput else { return false }
        return isSettable(d, kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    }

    static var volume: Float {
        get {
            guard let d = defaultOutput else { return 0 }
            var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            var v = Float32(0)
            var size = UInt32(MemoryLayout<Float32>.size)
            return AudioObjectGetPropertyData(d, &addr, 0, nil, &size, &v) == noErr ? v : 0
        }
        set {
            guard let d = defaultOutput else { return }
            var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            var v = Float32(min(1, max(0, newValue)))
            AudioObjectSetPropertyData(d, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
        }
    }

    static var isMuted: Bool {
        get {
            guard let d = defaultOutput else { return false }
            var addr = address(kAudioDevicePropertyMute)
            guard AudioObjectHasProperty(d, &addr) else { return false }
            var m = UInt32(0)
            var size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(d, &addr, 0, nil, &size, &m) == noErr && m != 0
        }
        set {
            guard let d = defaultOutput, isSettable(d, kAudioDevicePropertyMute) else { return }
            var addr = address(kAudioDevicePropertyMute)
            var m = UInt32(newValue ? 1 : 0)
            AudioObjectSetPropertyData(d, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &m)
        }
    }

    /// Name and symbol of the default output, for the HUD peek.
    static var outputDevice: HUDTarget? {
        guard let d = defaultOutput else { return nil }
        var addr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(d, &addr, 0, nil, &size, &name) == noErr,
              let n = name?.takeRetainedValue() as String? else { return nil }
        addr.mSelector = kAudioDevicePropertyTransportType
        var transport = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioObjectGetPropertyData(d, &addr, 0, nil, &size, &transport)
        let glyph = symbol(name: n, transport: transport)
        let art: DeviceArt? = transport == kAudioDeviceTransportTypeBuiltIn
            ? nil : DeviceCatalog.art(name: n.lowercased()) ?? .symbol(glyph)
        return HUDTarget(name: n, symbol: glyph, art: art)
    }

    private static func symbol(name: String, transport: UInt32) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("beats") { return "beats.headphones" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        default: return "hifispeaker.fill"
        }
    }

    static var hasMute: Bool { defaultOutput.map { isSettable($0, kAudioDevicePropertyMute) } ?? false }
}

// MARK: - Volume feedback

/// The blip macOS plays when the volume changes, honouring the user's
/// "Play feedback when volume is changed" setting (Sound settings).
@MainActor
enum VolumeFeedback {
    private static let player = UISound(contentsOf: URL(fileURLWithPath:
        "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff"))

    /// On unless the user turned it off (macOS's default is on).
    static var enabled: Bool {
        (UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["com.apple.sound.beep.feedback"]
            as? NSNumber)?.boolValue ?? true
    }

    /// Restarts on each press, so holding the key gives a blip per step.
    static func play() { player?.play() }
}

// MARK: - Display brightness (DisplayServices, PRIVATE)

/// PRIVATE API RISK: DisplayServices is an undocumented framework (it is what
/// Control Centre's slider uses). Loaded with dlopen so a missing symbol just
/// disables the brightness HUD and the key falls back to macOS.
enum BrightnessControl {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CanFn = @convention(c) (CGDirectDisplayID) -> Bool

    private struct Fns: @unchecked Sendable {
        let get: GetFn, set: SetFn, can: CanFn
    }

    private static let fns: Fns? = {
        guard let h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let g = dlsym(h, "DisplayServicesGetBrightness"),
              let s = dlsym(h, "DisplayServicesSetBrightness"),
              let c = dlsym(h, "DisplayServicesCanChangeBrightness") else { return nil }
        return Fns(get: unsafeBitCast(g, to: GetFn.self), set: unsafeBitCast(s, to: SetFn.self),
                   can: unsafeBitCast(c, to: CanFn.self))
    }()

    /// The built-in panel, if it is on (not in clamshell mode).
    static var builtInDisplay: CGDirectDisplayID? {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 && CGDisplayIsAsleep($0) == 0 }
    }

    static var canControl: Bool {
        guard let fns, let d = builtInDisplay else { return false }
        return fns.can(d)
    }

    static var brightness: Float {
        guard let fns, let d = builtInDisplay else { return 0 }
        var b: Float = 0
        return fns.get(d, &b) == 0 ? b : 0
    }

    static func set(_ value: Float) {
        guard let fns, let d = builtInDisplay else { return }
        _ = fns.set(d, min(1, max(0, value)))
    }
}

// MARK: - Keyboard backlight (CoreBrightness, PRIVATE)

/// PRIVATE API RISK: `KeyboardBrightnessClient` lives in the undocumented
/// CoreBrightness framework. Method signatures were checked against the
/// runtime's type encodings; if the class or a method is missing, the
/// keyboard HUD is disabled and the key goes to macOS.
final class KeyboardBacklightControl: @unchecked Sendable {
    static let shared = KeyboardBacklightControl()

    private typealias GetFn = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias SetFn = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool

    private let client: NSObject?
    private let keyboardID: UInt64?
    private let getFn: GetFn?
    private let setFn: SetFn?
    private let getSel = NSSelectorFromString("brightnessForKeyboard:")
    private let setSel = NSSelectorFromString("setBrightness:forKeyboard:")
    private let lock = NSLock()
    /// Level to restore when the toggle key turns the backlight back on.
    private var lastOn: Float = 0.5

    private init() {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        let idsSel = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else {
            client = nil; keyboardID = nil; getFn = nil; setFn = nil
            return
        }
        let c = cls.init()
        guard c.responds(to: idsSel), c.responds(to: getSel), c.responds(to: setSel),
              let ids = c.perform(idsSel)?.takeRetainedValue() as? [NSNumber],
              let first = ids.first else {
            client = nil; keyboardID = nil; getFn = nil; setFn = nil
            return
        }
        client = c
        keyboardID = first.uint64Value
        getFn = unsafeBitCast(c.method(for: getSel), to: GetFn.self)
        setFn = unsafeBitCast(c.method(for: setSel), to: SetFn.self)
    }

    var canControl: Bool { client != nil }

    var brightness: Float {
        guard let client, let keyboardID, let getFn else { return 0 }
        lock.lock(); defer { lock.unlock() }
        return getFn(client, getSel, keyboardID)
    }

    func set(_ value: Float) {
        guard let client, let keyboardID, let setFn else { return }
        lock.lock(); defer { lock.unlock() }
        let v = min(1, max(0, value))
        if v > 0 { lastOn = v }
        _ = setFn(client, setSel, v, keyboardID)
    }

    func toggle() -> Float {
        let current = brightness
        let target: Float = current > 0.01 ? 0 : max(lastOn, 0.25)
        if current > 0.01 { lock.lock(); lastOn = current; lock.unlock() }
        set(target)
        return target
    }
}

// MARK: - Availability cache

/// Which keys the HUD can take over, cached so the event tap never waits on
/// CoreAudio or DisplayServices. A slow query in the tap made macOS time
/// the tap out now and then, and those key presses fell through to the
/// system's own HUD. Refreshed off the main thread on device, display and
/// wake changes, and after every handled key.
final class ControlAvailability: @unchecked Sendable {
    static let shared = ControlAvailability()

    private let lock = NSLock()
    private var flags = (volume: true, brightness: true, keyboard: true)
    private let queue = DispatchQueue(label: "app.dynamiclake.controls", qos: .userInitiated)
    private var pending = false

    func can(_ kind: HUDKind) -> Bool {
        lock.lock(); defer { lock.unlock() }
        switch kind {
        case .volume: return flags.volume
        case .brightness: return flags.brightness
        case .keyboard: return flags.keyboard
        }
    }

    /// Re-queries in the background (coalesced).
    func refresh() {
        lock.lock()
        if pending { lock.unlock(); return }
        pending = true
        lock.unlock()
        queue.async { [self] in
            let v = VolumeControl.canControl
            let b = BrightnessControl.canControl
            let k = KeyboardBacklightControl.shared.canControl
            lock.lock()
            flags = (v, b, k)
            pending = false
            lock.unlock()
        }
    }

    /// Synchronous first fill, before the tap starts.
    func load() {
        let v = VolumeControl.canControl
        let b = BrightnessControl.canControl
        let k = KeyboardBacklightControl.shared.canControl
        lock.lock(); flags = (v, b, k); lock.unlock()
    }
}
