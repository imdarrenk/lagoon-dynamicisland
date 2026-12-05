import AppKit
import Combine
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

/// Keeps the Mac awake with the lid shut while Claude Code is working, and
/// chimes when the lid closes on a running turn so you know it carried on.
/// Lid-close sleep comes back once nothing is working (after a short grace,
/// so back-to-back turns don't let it drop), when the battery runs low, or
/// when the app quits.
@MainActor
final class LidGuard {
    /// How long after the last turn ends before a shut lid may sleep again.
    private static let grace: TimeInterval = 20
    /// On battery, stop holding the Mac awake below this charge.
    private static let lowBattery = 10
    /// kIOPMMessageClamshellStateChange (sys_iokit | sub_iokit_powermanagement | 0x100).
    private static let clamshellMessage: UInt32 = 0xE003_4100
    /// Set while lid sleep is off, so a crash can be undone on next launch.
    private static let heldKey = "lidGuardHeld"
    /// kIOMessageCanSystemSleep and kIOMessageSystemWillSleep: both wait for an answer.
    private static let sleepQueries: Set<UInt32> = [0xE000_0270, 0xE000_0280]

    private let prefs = Preferences.shared
    private var cancellables: Set<AnyCancellable> = []
    private var working = false
    private var holding = false
    private var lidClosed = false
    private var releaseTask: Task<Void, Never>?
    private var batteryTimer: Timer?

    private let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    private var connection: io_connect_t = 0
    private var assertion: IOPMAssertionID = 0
    private var notifyPort: IONotificationPortRef?
    private var notifier: io_object_t = 0

    init(agents: AgentService) {
        // A previous run that died while holding: give lid sleep back.
        if UserDefaults.standard.bool(forKey: Self.heldKey) { setClamshellSleep(disabled: false) }
        lidClosed = Self.readLidClosed(root)
        watchLid()

        agents.$sessions
            .map { $0.contains { $0.phase == .working } }
            .removeDuplicates()
            .sink { [weak self] on in MainActor.assumeIsolated { self?.workingChanged(on) } }
            .store(in: &cancellables)
        prefs.$lidKeepAwake
            .dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.evaluate() } }
            }
            .store(in: &cancellables)
    }

    /// Call on quit: never leave lid sleep switched off behind us.
    func stop() {
        releaseTask?.cancel()
        release()
        if notifier != 0 { IOObjectRelease(notifier); notifier = 0 }
        if let p = notifyPort { IONotificationPortDestroy(p); notifyPort = nil }
        if connection != 0 { IOServiceClose(connection); connection = 0 }
    }

    // MARK: State

    private func workingChanged(_ on: Bool) {
        working = on
        evaluate()
    }

    private func evaluate() {
        let want = prefs.lidKeepAwake && working && !batteryLow()
        if want {
            releaseTask?.cancel(); releaseTask = nil
            hold()
        } else if holding, releaseTask == nil {
            // Turning the setting off or a flat battery lets go at once;
            // a finished turn waits a moment for the next one.
            let wait = prefs.lidKeepAwake && !batteryLow() ? Self.grace : 0
            releaseTask = Task { [weak self] in
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard !Task.isCancelled else { return }
                self?.releaseTask = nil
                self?.release()
            }
        }
    }

    private func hold() {
        guard !holding else { return }
        holding = true
        setClamshellSleep(disabled: true)
        UserDefaults.standard.set(true, forKey: Self.heldKey)
        // With the lid shut the Mac would still idle-sleep: hold it up too.
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                    IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Claude Code is working" as CFString, &assertion)
        islandLog.info("lid guard: holding")
        updateBatteryTimer()
    }

    private func release() {
        guard holding else { return }
        holding = false
        // With the lid already shut, this lets the Mac go to sleep now.
        setClamshellSleep(disabled: false)
        UserDefaults.standard.set(false, forKey: Self.heldKey)
        if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
        islandLog.info("lid guard: released")
        updateBatteryTimer()
    }

    private func lidChanged(closed: Bool) {
        guard closed != lidClosed else { return }
        lidClosed = closed
        islandLog.info("lid guard: lid \(closed ? "closed" : "opened", privacy: .public) holding=\(self.holding)")
        // With a monitor attached the Mac carries on there as usual: no chime.
        if closed, holding, !Self.hasExternalDisplay() {
            playChime()
        }
        updateBatteryTimer()
    }

    // MARK: Chime

    /// Plays the lid chime at the current volume. If the Mac is muted or
    /// at zero, it's turned up to 5% just for the chime, then put back.
    private func playChime() {
        let chime = LidChime(rawValue: prefs.lidChime) ?? .sonar
        let muted = SystemVolume.muted ?? false
        guard let volume = SystemVolume.volume, muted || volume < 0.01 else {
            chime.play()
            return
        }
        let quiet: Float = 0.05
        if muted { SystemVolume.muted = false }
        SystemVolume.volume = quiet
        islandLog.info("lid guard: muted, chime at 5%")
        let length = chime.play()
        Task {
            try? await Task.sleep(for: .seconds(length + 0.4))
            // Leave it alone if someone changed it in the meantime.
            if let now = SystemVolume.volume, abs(now - quiet) < 0.01 { SystemVolume.volume = volume }
            if muted { SystemVolume.muted = true }
        }
    }

    // MARK: Battery

    /// Only while the lid is shut and we're holding: check the charge.
    private func updateBatteryTimer() {
        if holding && lidClosed {
            guard batteryTimer == nil else { return }
            let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.evaluate() } }
            }
            t.tolerance = 15
            RunLoop.main.add(t, forMode: .common)
            batteryTimer = t
        } else {
            batteryTimer?.invalidate()
            batteryTimer = nil
        }
    }

    private func batteryLow() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let onBattery = d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue
            let charge = d[kIOPSCurrentCapacityKey] as? Int ?? 100
            return onBattery && charge < Self.lowBattery
        }
        return false
    }

    // MARK: IOKit

    private func setClamshellSleep(disabled: Bool) {
        if connection == 0, IOServiceOpen(root, mach_task_self_, 0, &connection) != KERN_SUCCESS {
            islandLog.error("lid guard: can't open power management")
            return
        }
        var value: UInt64 = disabled ? 1 : 0
        let r = IOConnectCallScalarMethod(connection, UInt32(kPMSetClamshellSleepState), &value, 1, nil, nil)
        if r != KERN_SUCCESS { islandLog.error("lid guard: clamshell call failed \(r)") }
    }

    private func allowSleep(_ arg: UnsafeMutableRawPointer?) {
        if connection == 0, IOServiceOpen(root, mach_task_self_, 0, &connection) != KERN_SUCCESS { return }
        let r = IOAllowPowerChange(connection, Int(bitPattern: arg))
        if r != KERN_SUCCESS { islandLog.error("lid guard: sleep ack failed \(r)") }
    }

    private static func hasExternalDisplay() -> Bool {
        NSScreen.screens.contains { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            else { return false }
            return CGDisplayIsBuiltin(id) == 0
        }
    }

    private static func readLidClosed(_ root: io_service_t) -> Bool {
        let v = IORegistryEntryCreateCFProperty(root, kAppleClamshellStateKey as NSString as CFString, nil, 0)?
            .takeRetainedValue()
        return (v as? Bool) ?? false
    }

    private func watchLid() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notifyPort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { refcon, _, type, arg in
            guard let refcon else { return }
            let me = Unmanaged<LidGuard>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated {
                if type == LidGuard.clamshellMessage {
                    me.lidChanged(closed: (Int(bitPattern: arg) & 1) != 0)
                } else if LidGuard.sleepQueries.contains(type) {
                    // Watching the root domain also signs us up for sleep
                    // queries; say yes at once or sleep waits 15s on us.
                    me.allowSleep(arg)
                }
            }
        }, refcon, &notifier)
    }
}
