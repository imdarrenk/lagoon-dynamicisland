import AppKit
import Combine
import IOKit.ps

struct BatteryInfo: Equatable {
    var percent: Int = 0
    var isPluggedIn = false
    var isCharging = false
    var isCharged = false
    /// Minutes, when macOS has an estimate.
    var minutesToFull: Int?
    var minutesToEmpty: Int?
    var lowPowerMode = false

    var fraction: Double { Double(percent) / 100 }
}

enum BatteryEvent: Equatable {
    case pluggedIn, unplugged, full
    case low(Int)
}

/// Battery state from IOKit's power-source API (public). Event driven: the
/// power-source run loop source fires only when something changes.
@MainActor
final class BatteryService: ObservableObject {
    @Published private(set) var info = BatteryInfo()
    @Published private(set) var event: BatteryEvent?
    /// Bumped per alert so views can replay their entrance animation.
    @Published private(set) var eventSerial = 0
    private(set) var hasBattery = false

    private let controller: IslandController
    private let prefs = Preferences.shared
    private var source: CFRunLoopSource?
    private var lowAlerted: Set<Int> = []
    private var started = false
    private var cancellables: Set<AnyCancellable> = []

    static let lowThresholds = [20, 10]

    init(controller: IslandController) {
        self.controller = controller
    }

    func start() {
        guard !started else { return }
        started = true
        let me = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let service = Unmanaged<BatteryService>.fromOpaque(ctx).takeUnretainedValue()
            MainActor.assumeIsolated { service.refresh() }
        }, me)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            source = src
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // Read once silently: no alerts for the state we launched in.
        if let first = Self.read() {
            hasBattery = true
            info = first
            for t in Self.lowThresholds where first.percent <= t && !first.isPluggedIn { lowAlerted.insert(t) }
        }
        prefs.$batteryPercentWing.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateWing() } }
        }.store(in: &cancellables)
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        started = false
        cancellables.removeAll()
        controller.remove(.battery)
        controller.remove(.batteryWing)
    }

    /// Low Power Mode needs an administrator, so macOS asks for Touch ID
    /// or the password first. `pmset` is Apple's own switch for it.
    @Published private(set) var switchingLowPower = false

    func setLowPowerMode(_ on: Bool) {
        guard !switchingLowPower else { return }
        switchingLowPower = true
        let script = "do shell script \"/usr/bin/pmset -a lowpowermode \(on ? 1 : 0)\" with administrator privileges"
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            try? p.run()
            p.waitUntilExit()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.switchingLowPower = false
                    self.refresh()
                    // Turned on from the low battery peek: hold it a moment
                    // so the yellow confirmation is seen.
                    if on, self.info.lowPowerMode, case .low = self.event {
                        Haptics.heavy()
                        self.controller.register(Activity(id: .battery, priority: .batteryAlert,
                                                          lifetime: 2.5, wideWings: true))
                        self.controller.peek(.battery, duration: 2.5)
                    }
                }
            }
        }
    }

    private func refresh() {
        guard let new = Self.read() else { return }
        hasBattery = true
        let old = info
        guard new != old else { return }
        info = new
        updateWing()
        guard prefs.batteryAlertsEnabled else { return }

        if new.isPluggedIn && !old.isPluggedIn {
            lowAlerted.removeAll()
            fire(.pluggedIn)
        } else if !new.isPluggedIn && old.isPluggedIn {
            fire(.unplugged)
        } else if new.isPluggedIn && (new.isCharged || new.percent >= 100) && !(old.isCharged || old.percent >= 100) {
            fire(.full)
        } else if !new.isPluggedIn {
            for t in Self.lowThresholds.sorted() where new.percent <= t && old.percent > t && !lowAlerted.contains(t) {
                lowAlerted.formUnion(Self.lowThresholds.filter { $0 >= t })
                fire(.low(t))
                break
            }
        }
    }

    private func fire(_ e: BatteryEvent) {
        islandLog.info("battery event \(String(describing: e), privacy: .public) \(self.info.percent)%")
        event = e
        eventSerial &+= 1
        switch e {
        case .pluggedIn:
            controller.register(Activity(id: .battery, priority: .charging, lifetime: 4, wideWings: true))
        case .low:
            // Long enough to reach for the tap; hovering holds it longer.
            controller.register(Activity(id: .battery, priority: .batteryAlert, lifetime: 6, wideWings: true))
            controller.peek(.battery, duration: 6)
            Haptics.heavy()
        case .unplugged, .full:
            controller.register(Activity(id: .battery, priority: .batteryAlert, lifetime: 4, wideWings: true))
        }
    }

    /// Debug menu: replay an alert with the current reading.
    func simulate(_ e: BatteryEvent) {
        if case .pluggedIn = e { info.isPluggedIn = true; info.isCharging = true }
        if case .unplugged = e { info.isPluggedIn = false; info.isCharging = false }
        fire(e)
        // The next real reading restores the true state.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            MainActor.assumeIsolated { if let real = Self.read() { self?.info = real } }
        }
    }

    private func updateWing() {
        if prefs.batteryPercentWing && hasBattery {
            controller.register(Activity(id: .batteryWing, priority: .ambient))
        } else {
            controller.remove(.batteryWing)
        }
    }

    // MARK: IOKit

    static func read() -> BatteryInfo? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            let cur = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            var info = BatteryInfo()
            info.percent = max > 0 ? Int((Double(cur) / Double(max) * 100).rounded()) : cur
            info.isPluggedIn = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            info.isCharging = d[kIOPSIsChargingKey] as? Bool ?? false
            info.isCharged = d[kIOPSIsChargedKey] as? Bool ?? false
            if let m = d[kIOPSTimeToFullChargeKey] as? Int, m > 0 { info.minutesToFull = m }
            if let m = d[kIOPSTimeToEmptyKey] as? Int, m > 0 { info.minutesToEmpty = m }
            info.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            return info
        }
        return nil
    }
}

extension Int {
    /// "1 h 20 min", "45 min".
    var durationText: String {
        let h = self / 60, m = self % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }
}
