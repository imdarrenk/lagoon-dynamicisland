import AppKit
import IOKit

/// Trackpad feedback. The public NSHapticFeedbackManager only offers three
/// soft patterns with no intensity control, so this drives the Force Touch
/// actuator directly through MultitouchSupport (private, fine for a
/// non-sandboxed personal app), whose actuation 6 is the firm "force click"
/// thud. Falls back to the public API if the actuator can't be opened.
/// The system "Force Click and haptic feedback" setting still applies.
@MainActor
enum Haptics {
    private static var last = Date.distantPast

    /// Button press, tab switch, copy.
    static func tap() {
        guard ready(min: 0.15) else { return }
        perform()
    }

    /// Opening the island, drop target, alerts. One pulse, like every
    /// interaction: a single firm tap, never a double.
    static func heavy() { tap() }

    /// Something didn't work (a drive that won't eject): three quick taps,
    /// a shake you feel, unlike the single tap of everything that worked.
    static func error() {
        guard ready(min: 0.15) else { return }
        perform()
        for i in 1...2 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.075 * Double(i)) {
                MainActor.assumeIsolated { perform() }
            }
        }
        last = Date().addingTimeInterval(0.15)
    }

    /// Taps in a rhythm (seconds from now), e.g. the two clicks of the
    /// unlock sound, so what you feel lands with what you hear.
    static func pattern(_ times: [TimeInterval]) {
        guard let end = times.max(), ready(min: 0.15) else { return }
        for t in times {
            if t <= 0 { perform(); continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                MainActor.assumeIsolated { perform() }
            }
        }
        last = Date().addingTimeInterval(end)
    }

    /// One tap per interaction: anything inside this window (e.g. a press
    /// followed by the action it triggers) is swallowed.
    private static func ready(min interval: TimeInterval) -> Bool {
        guard Preferences.shared.hapticsEnabled else { return false }
        let now = Date()
        guard now.timeIntervalSince(last) >= interval else { return false }
        last = now
        return true
    }

    private static func perform() {
        if Actuator.shared.actuate(6) { return }
        let p = NSHapticFeedbackManager.defaultPerformer
        p.perform(.levelChange, performanceTime: .now)
    }
}

/// Thin wrapper over MultitouchSupport's MTActuator, loaded at runtime.
@MainActor
private final class Actuator {
    static let shared = Actuator()

    private typealias Create = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias Open = @convention(c) (CFTypeRef) -> Int32
    private typealias Actuate = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    private var actuator: CFTypeRef?
    private var actuateFn: Actuate?
    private var openFn: Open?

    private init() {
        guard let h = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_LAZY),
              let c = dlsym(h, "MTActuatorCreateFromDeviceID"),
              let o = dlsym(h, "MTActuatorOpen"),
              let a = dlsym(h, "MTActuatorActuate") else { return }
        let create = unsafeBitCast(c, to: Create.self)
        openFn = unsafeBitCast(o, to: Open.self)
        actuateFn = unsafeBitCast(a, to: Actuate.self)
        for id in Self.multitouchIDs() {
            guard let ref = create(id)?.takeRetainedValue() else { continue }
            if openFn?(ref) == 0 { actuator = ref; break }
        }
        islandLog.info("haptics actuator \(self.actuator == nil ? "unavailable, using fallback" : "ready", privacy: .public)")
    }

    func actuate(_ id: Int32) -> Bool {
        guard let actuator, let actuateFn else { return false }
        return actuateFn(actuator, id, 0, 0, 0) == 0
    }

    /// Multitouch IDs of attached Force Touch devices (built-in trackpad first).
    private static func multitouchIDs() -> [UInt64] {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleMultitouchDevice"), &iter) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iter) }
        var ids: [UInt64] = []
        while case let s = IOIteratorNext(iter), s != 0 {
            defer { IOObjectRelease(s) }
            if let n = IORegistryEntryCreateCFProperty(s, "Multitouch ID" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber {
                ids.append(n.uint64Value)
            }
        }
        return ids
    }
}
