import AppKit
import Combine
import CoreBluetooth
import SwiftUI
import IOBluetooth
import IOKit

struct DeviceBattery: Equatable {
    var left: Int?
    var right: Int?
    var caseLevel: Int?
    /// Single-cell devices (headphones, keyboards, mice).
    var single: Int?

    var isEmpty: Bool { left == nil && right == nil && caseLevel == nil && single == nil }

    /// The level the ring fills to: the lower bud, or the single cell.
    var headline: Int? {
        let buds = [left, right].compactMap { $0 }
        if let m = buds.min() { return m }
        return single ?? caseLevel
    }
}

struct BluetoothDeviceInfo: Equatable {
    let address: String
    var name: String
    var art: DeviceArt
    var battery = DeviceBattery()
}

enum DeviceEvent: Equatable {
    case connected, disconnected, lowBattery
    /// Still linked (connected or running low).
    var isLinked: Bool { self != .disconnected }
}

/// Connect / disconnect notifications from IOBluetooth (public API), battery
/// levels from IOBluetoothDevice's private `batteryPercent*` getters with a
/// public IORegistry fallback.
@MainActor
final class BluetoothService: NSObject, ObservableObject, CBCentralManagerDelegate {
    @Published private(set) var device: BluetoothDeviceInfo?
    @Published private(set) var event: DeviceEvent = .connected
    @Published private(set) var eventSerial = 0
    /// Every accessory linked right now, for the Devices tab.
    @Published private(set) var connected: [BluetoothDeviceInfo] = [] {
        didSet { controller.setDeviceRows(connected.count) }
    }

    private let controller: IslandController
    private let prefs = Preferences.shared
    private var connectNote: IOBluetoothUserNotification?
    private var disconnectNotes: [String: IOBluetoothUserNotification] = [:]
    private var quietUntil = Date()
    private var lastEvent: [String: Date] = [:]
    private var batteryTasks: [Task<Void, Never>] = []
    private var wakeObserver: NSObjectProtocol?
    private var started = false
    private var simulated = -1
    /// Low-battery warnings already given per device (20, then 10); cleared
    /// once it's charged back above 25%.
    private var warnedAt: [String: Int] = [:]
    private var lowBatteryTask: Task<Void, Never>?
    /// The chosen level, then half of it.
    private var warnLevels: [Int] {
        let first = prefs.deviceLowBatteryLevel
        return [first, max(5, first / 2)]
    }
    /// Only used to ask for Bluetooth permission without blocking.
    private var authManager: CBCentralManager?

    init(controller: IslandController) {
        self.controller = controller
        super.init()
    }

    func start() {
        guard !started else { return }
        started = true
        switch CBCentralManager.authorization {
        case .allowedAlways:
            listen()
        case .notDetermined:
            // IOBluetooth would block the main thread until the user answers
            // the permission dialog; CoreBluetooth asks asynchronously.
            islandLog.info("bluetooth: asking for permission")
            authManager = CBCentralManager(delegate: self, queue: .main,
                                           options: [CBCentralManagerOptionShowPowerAlertKey: false])
        default:
            islandLog.info("bluetooth: permission denied, device alerts off")
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard started, connectNote == nil else { return }
            if CBCentralManager.authorization == .allowedAlways {
                authManager = nil
                listen()
            } else if CBCentralManager.authorization != .notDetermined {
                authManager = nil
                islandLog.info("bluetooth: permission denied, device alerts off")
            }
        }
    }

    private func listen() {
        // IOBluetooth replays every already-connected device right after
        // registering (sometimes before register returns); stay quiet for
        // those, and again after wake.
        quietUntil = Date().addingTimeInterval(3)
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self,
                                                 selector: #selector(deviceConnected(_:device:)))
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.quietUntil = Date().addingTimeInterval(8) }
        }
        islandLog.info("bluetooth: listening for connections")
        watchBatteries()
        refreshConnected()
    }

    func stop() {
        connectNote?.unregister()
        connectNote = nil
        disconnectNotes.values.forEach { $0.unregister() }
        disconnectNotes.removeAll()
        batteryTasks.forEach { $0.cancel() }
        batteryTasks.removeAll()
        connected = []
        lowBatteryTask?.cancel()
        lowBatteryTask = nil
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        authManager = nil
        started = false
        controller.remove(.device)
    }

    // MARK: Notifications
    //
    // Since IOBluetooth became a shim over CoreBluetooth, these can arrive
    // on CoreBluetooth's background queue, so hop to the main thread.

    private struct DeviceBox: @unchecked Sendable { let device: IOBluetoothDevice }

    private nonisolated static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { work() } }
        }
    }

    @objc private nonisolated func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let box = DeviceBox(device: device)
        Self.onMain { [weak self] in self?.handleConnected(box.device) }
    }

    @objc private nonisolated func deviceDisconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let box = DeviceBox(device: device)
        Self.onMain { [weak self] in self?.handleDisconnected(box.device) }
    }

    private func handleConnected(_ device: IOBluetoothDevice) {
        do {
            guard let address = device.addressString else { return }
            if disconnectNotes[address] == nil {
                disconnectNotes[address] = device.register(forDisconnectNotification: self,
                                                           selector: #selector(deviceDisconnected(_:device:)))
            }
            guard Self.isAccessory(device) else { return }
            refreshConnected(settling: true)
            guard shouldAnnounce(address) else { return }
            var info = BluetoothDeviceInfo(address: address, name: device.name ?? "Bluetooth Device",
                                           art: DeviceCatalog.art(for: device))
            info.battery = Self.battery(for: device)
            noteLevel(address, info.battery.headline, warn: false)
            announce(info, .connected)
            // Battery levels arrive a few seconds after the link comes up.
            batteryTasks.forEach { $0.cancel() }
            let box = DeviceBox(device: device)
            batteryTasks = [1.0, 3.0, 6.0].map { delay in
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                    guard !Task.isCancelled, let self, self.device?.address == address,
                          self.event == .connected else { return }
                    let b = Self.battery(for: box.device)
                    if !b.isEmpty, b != self.device?.battery {
                        self.noteLevel(address, b.headline, warn: false)
                        withAnimation(Motion.wings) { self.device?.battery = b }
                    }
                }
            }
        }
    }

    private func handleDisconnected(_ device: IOBluetoothDevice) {
        do {
            guard let address = device.addressString else { return }
            disconnectNotes.removeValue(forKey: address)?.unregister()
            if connected.contains(where: { $0.address == address }) {
                withAnimation(Motion.small) { connected.removeAll { $0.address == address } }
            }
            guard Self.isAccessory(device), shouldAnnounce(address) else { return }
            var info = BluetoothDeviceInfo(address: address, name: device.name ?? "Bluetooth Device",
                                           art: DeviceCatalog.art(for: device))
            if self.device?.address == address { info.battery = self.device?.battery ?? .init() }
            announce(info, .disconnected)
        }
    }

    /// Clicking the device: disconnect it, or connect it again.
    func toggleConnection() {
        guard let address = device?.address else { return }
        let linked = event.isLinked
        DispatchQueue.global(qos: .userInitiated).async {
            guard let d = IOBluetoothDevice(addressString: address) else { return }
            if linked { d.closeConnection() } else { d.openConnection() }
        }
    }

    /// Debug menu: a fake Apple accessory, battery arriving a moment later.
    func simulate(_ e: DeviceEvent) {
        // Cycles through a few products so each kind of artwork can be seen.
        let fakes: [(String, UInt16)] = [("AirPods Pro", 0x2024), ("Magic Keyboard", 0x029C),
                                         ("Magic Mouse", 0x0269), ("Magic Trackpad", 0x0265),
                                         ("AirPods Max", 0x200A)]
        if e == .connected { simulated = (simulated + 1) % fakes.count }
        let fake = fakes[max(simulated, 0)]
        var info = BluetoothDeviceInfo(address: "00-00-00-00-00-00", name: fake.0,
                                       art: DeviceCatalog.art(vendor: DeviceCatalog.appleVendor, product: fake.1)
                                           ?? DeviceCatalog.art(name: fake.0.lowercased()) ?? .symbol("headphones"))
        let buds = fake.0.hasPrefix("AirPods") && fake.0 != "AirPods Max"
        let fakeBattery = e == .lowBattery
            ? (buds ? DeviceBattery(left: 18, right: 24, caseLevel: 40) : DeviceBattery(single: 9))
            : (buds ? DeviceBattery(left: 76, right: 81, caseLevel: 54) : DeviceBattery(single: 64))
        if e == .lowBattery { info.battery = fakeBattery }
        if e == .disconnected { info.battery = fakeBattery }
        announce(info, e)
        guard e == .connected else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            MainActor.assumeIsolated {
                withAnimation(Motion.wings) {
                    self?.device?.battery = fakeBattery
                }
            }
        }
    }

    /// Only things you put on or plug in: headphones, speakers, keyboards,
    /// mice, controllers. Phones, iPads and other Macs link up in the
    /// background for Handoff, Instant Hotspot and AirDrop, and those
    /// links come and go without you doing anything.
    private nonisolated static func isAccessory(_ device: IOBluetoothDevice) -> Bool {
        let major = device.deviceClassMajor
        if major == UInt32(kBluetoothDeviceClassMajorPhone)
            || major == UInt32(kBluetoothDeviceClassMajorComputer) { return false }
        let name = (device.name ?? "").lowercased()
        let continuity = ["iphone", "ipad", "ipod", "macbook", "imac", "mac mini", "mac studio",
                          "mac pro", "apple watch", "vision pro"]
        return !continuity.contains { name.contains($0) }
    }

    private func shouldAnnounce(_ address: String) -> Bool {
        guard prefs.bluetoothEnabled, Date() >= quietUntil else { return false }
        let now = Date()
        if let last = lastEvent[address], now.timeIntervalSince(last) < 5 { return false }
        lastEvent[address] = now
        return true
    }

    private func announce(_ info: BluetoothDeviceInfo, _ e: DeviceEvent) {
        islandLog.info("bluetooth \(String(describing: e), privacy: .public) art=\(info.art.logName, privacy: .public) battery=\(String(describing: info.battery.headline), privacy: .public)")
        device = info
        event = e
        eventSerial &+= 1
        switch e {
        case .connected:
            controller.register(Activity(id: .device, priority: .device, lifetime: 4, wideWings: true))
        case .disconnected:
            controller.register(Activity(id: .device, priority: .device, lifetime: 3, wideWings: true))
        case .lowBattery:
            controller.register(Activity(id: .device, priority: .device, lifetime: 5, wideWings: true))
            controller.peek(.device, duration: 3.5)
            Haptics.tap()
        }
    }

    // MARK: Low battery

    /// Re-reads connected devices' batteries every few minutes (levels move
    /// slowly; IOBluetooth sends no change notifications).
    private func watchBatteries() {
        lowBatteryTask?.cancel()
        lowBatteryTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 180 * 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.checkBatteries()
            }
        }
    }

    /// Re-reads which accessories are linked and their batteries. Right
    /// after a connection, again as the levels arrive.
    func refreshConnected(settling: Bool = false) {
        guard prefs.bluetoothEnabled,
              let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            if !connected.isEmpty { connected = [] }
            return
        }
        let now: [BluetoothDeviceInfo] = paired.compactMap { d in
            guard d.isConnected(), Self.isAccessory(d), let address = d.addressString else { return nil }
            var info = BluetoothDeviceInfo(address: address, name: d.name ?? "Bluetooth Device",
                                           art: DeviceCatalog.art(for: d))
            info.battery = Self.battery(for: d)
            return info
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if now != connected { withAnimation(Motion.small) { connected = now } }
        guard settling else { return }
        for delay in [1.5, 4.0, 8.0] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1e9))
                self?.refreshConnected()
            }
        }
    }

    private func checkBatteries() {
        refreshConnected()
        guard prefs.bluetoothEnabled,
              let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return }
        for d in paired where d.isConnected() {
            guard let address = d.addressString else { continue }
            let b = Self.battery(for: d)
            guard noteLevel(address, b.headline, warn: true) else { continue }
            var info = BluetoothDeviceInfo(address: address, name: d.name ?? "Bluetooth Device",
                                           art: DeviceCatalog.art(for: d))
            info.battery = b
            announce(info, .lowBattery)
            return   // one warning at a time
        }
    }

    /// Records a device's level. Returns true when it has just dropped past
    /// a warning level not yet announced (and `warn` is set; otherwise the
    /// level is only marked as known, so connecting low doesn't warn twice).
    @discardableResult
    private func noteLevel(_ address: String, _ level: Int?, warn: Bool) -> Bool {
        guard let level else { return false }
        if level > prefs.deviceLowBatteryLevel + 5 { warnedAt[address] = nil; return false }
        let due = warnLevels.filter { level <= $0 }.min()
        guard let due, due < (warnedAt[address] ?? Int.max) else { return false }
        warnedAt[address] = due
        return warn && prefs.deviceLowBattery
    }

    // MARK: Device details

    /// Private getters on IOBluetoothDevice (all return unsigned char,
    /// 0 when unknown). Guarded with responds(to:), so a future macOS that
    /// removes them just shows no battery.
    static func battery(for device: IOBluetoothDevice) -> DeviceBattery {
        func read(_ name: String) -> Int? {
            let sel = NSSelectorFromString(name)
            guard device.responds(to: sel) else { return nil }
            typealias Getter = @convention(c) (AnyObject, Selector) -> UInt8
            let imp = device.method(for: sel)
            let v = Int(unsafeBitCast(imp, to: Getter.self)(device, sel))
            return (1...100).contains(v) ? v : nil
        }
        var b = DeviceBattery(left: read("batteryPercentLeft"), right: read("batteryPercentRight"),
                              caseLevel: read("batteryPercentCase"), single: read("batteryPercentSingle"))
        if b.isEmpty, let combined = read("batteryPercentCombined") { b.single = combined }
        if b.isEmpty, let address = device.addressString { b.single = registryBattery(address: address) }
        return b
    }

    /// Apple keyboards, mice and trackpads publish "BatteryPercent" on their
    /// HID service in the IORegistry (public).
    static func registryBattery(address: String) -> Int? {
        let want = address.lowercased().replacingOccurrences(of: ":", with: "-")
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault,
                                           IOServiceMatching("AppleDeviceManagementHIDEventService"),
                                           &iter) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iter) }
        var service = IOIteratorNext(iter)
        while service != 0 {
            defer { IOObjectRelease(service); service = IOIteratorNext(iter) }
            func prop(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue()
            }
            guard let addr = prop("DeviceAddress") as? String,
                  addr.lowercased().replacingOccurrences(of: ":", with: "-") == want,
                  let pct = prop("BatteryPercent") as? Int, (1...100).contains(pct) else { continue }
            return pct
        }
        return nil
    }
}
