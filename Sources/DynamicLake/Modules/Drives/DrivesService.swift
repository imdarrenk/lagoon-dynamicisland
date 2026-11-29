import AppKit
import Combine
import DiskArbitration
import Foundation

/// An external volume: a USB stick, SD card or external disk.
struct DriveInfo: Identifiable, Equatable {
    enum Kind: Equatable { case sd, usb, other }

    var id: String { url.path }
    let url: URL
    let name: String
    var total: Int64
    var free: Int64
    let kind: Kind
    /// Whole-disk BSD name ("disk4"), for a forced eject.
    let wholeDisk: String?

    var used: Int64 { max(total - free, 0) }
    var fraction: Double { total > 0 ? Double(used) / Double(total) : 0 }

    var symbol: String {
        switch kind {
        case .sd: "sdcard.fill"
        case .usb, .other: "externaldrive.fill"
        }
    }
}

/// A process holding a file (or its working directory) on a drive.
struct DriveBlocker: Identifiable, Equatable {
    var id: pid_t { pid }
    let pid: pid_t
    /// The process itself ("zsh", "Preview").
    let process: String
    /// The app it is, or runs under ("Terminal" for a shell), if any.
    let app: String?
    let appPID: pid_t?
    /// For the icon when the app isn't running (simulated drives).
    var bundleID: String? = nil
    /// The process is that app (so quitting the app frees the drive).
    var isApp: Bool { appPID == pid }
}

/// Watches external volumes: peeks when one is mounted or removed, reports
/// space, ejects, and finds what's keeping a drive busy (via `lsof`, only
/// when asked: nothing runs while the island is closed).
@MainActor
final class DrivesService: ObservableObject {
    enum Event: Equatable { case connected, ejected, removed }
    enum EjectState: Equatable { case idle, ejecting, failed(String), forcing }

    @Published private(set) var drives: [DriveInfo] = []
    /// The drive the latest peek is about (kept after it's gone).
    @Published private(set) var current: DriveInfo?
    @Published private(set) var event: Event = .connected
    @Published private(set) var eventSerial = 0
    @Published private(set) var blockers: [String: [DriveBlocker]] = [:]
    @Published private(set) var scanning: Set<String> = []
    @Published private(set) var ejectState: [String: EjectState] = [:]
    /// Bumped on each failed eject, so the card can shake its button.
    @Published private(set) var ejectFailures: [String: Int] = [:]

    private let controller: IslandController
    private var observers: [NSObjectProtocol] = []
    /// Volumes we ejected ourselves: their unmount reads "Ejected", not "Removed".
    private var ejectedByUs: Set<String> = []
    /// Debug-menu drives: not real volumes, so eject just removes them.
    private var simulated: Set<String> = []
    func canForce(_ d: DriveInfo) -> Bool { d.wholeDisk != nil || simulated.contains(d.id) }
    private var simulateCount = 0
    private var daWatching = false
    /// For the Disk Arbitration callbacks (C functions, no captures).
    private nonisolated(unsafe) static weak var live: DrivesService?
    private nonisolated(unsafe) static let session = DASessionCreate(kCFAllocatorDefault)

    init(controller: IslandController) {
        self.controller = controller
    }

    func start() {
        guard observers.isEmpty else { return }
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] n in
            let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { if let url { self?.mounted(url) } }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] n in
            let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { if let url { self?.unmounted(url) } }
        })
        // FSKit volumes (exFAT / FAT SD cards on macOS 26) can mount without
        // NSWorkspace saying so: Disk Arbitration sees every volume path
        // come and go.
        if let session = Self.session, !daWatching {
            daWatching = true
            Self.live = self
            DASessionScheduleWithRunLoop(session, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            let keys = [kDADiskDescriptionVolumePathKey] as CFArray
            DARegisterDiskDescriptionChangedCallback(session, nil, keys, { disk, _, _ in
                DrivesService.diskChanged(disk)
            }, nil)
            DARegisterDiskAppearedCallback(session, nil, { disk, _ in
                DrivesService.diskChanged(disk)
            }, nil)
        }
        // Clicking the "connected" peek opens the drive in Finder.
        controller.setPeekTapAction(.drive) { [weak self] in
            guard let self, self.event == .connected, let d = self.current,
                  self.drives.contains(where: { $0.id == d.id }) else { return false }
            self.open(d)
            return true
        }
        // Already attached at launch: listed, but no peek.
        let keys: [URLResourceKey] = [.volumeNameKey]
        drives = (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys,
                                                         options: [.skipHiddenVolumes]) ?? [])
            .compactMap(Self.info(for:))
        syncTab()
    }

    func stop() {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
        drives = []
        controller.remove(.drive)
        syncTab()
    }

    // MARK: Mount / unmount

    private nonisolated static func diskChanged(_ disk: DADisk) {
        let desc = DADiskCopyDescription(disk) as? [String: Any]
        let url = desc?[kDADiskDescriptionVolumePathKey as String] as? URL
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                guard let live, !live.observers.isEmpty else { return }   // stopped
                if let url { live.mounted(url, retries: 3) } else { live.pruneUnmounted() }
            }
        }
    }

    /// A volume path went away without NSWorkspace telling us.
    private func pruneUnmounted() {
        for d in drives where !simulated.contains(d.id) && !FileManager.default.fileExists(atPath: d.id) {
            unmounted(d.url)
        }
    }

    private func mounted(_ url: URL, retries: Int = 0) {
        // Both NSWorkspace and Disk Arbitration may report the same mount.
        guard !drives.contains(where: { $0.id == url.path }) else { return }
        guard let d = Self.info(for: url) else {
            // Disk Arbitration can be a beat ahead of the mount finishing.
            if retries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.mounted(url, retries: retries - 1)
                }
            }
            return
        }
        drives.append(d)
        islandLog.info("drive mounted kind=\(String(describing: d.kind), privacy: .public)")
        announce(d, .connected)
        syncTab()
    }

    private func unmounted(_ url: URL) {
        let path = url.path
        guard let d = drives.first(where: { $0.id == path }) else { return }
        drives.removeAll { $0.id == path }
        blockers[path] = nil
        ejectState[path] = nil
        announce(d, ejectedByUs.remove(path) != nil ? .ejected : .removed)
        syncTab()
    }

    private func announce(_ d: DriveInfo, _ e: Event) {
        current = d
        event = e
        eventSerial &+= 1
        controller.register(Activity(id: .drive, priority: .device, lifetime: e == .connected ? 4.5 : 3,
                                     wideWings: true))
        controller.peek(.drive, duration: e == .connected ? 3.5 : 2.6)
    }

    /// Shows the drive in a Finder window.
    func open(_ d: DriveInfo) {
        if !simulated.contains(d.id) { NSWorkspace.shared.open(d.url) }
        islandLog.info("drive opened in Finder")
    }

    private func syncTab() {
        controller.setDrivesTab(!drives.isEmpty)
    }

    // MARK: Debug

    /// Debug menu: a fake drive appears (alternating SD card and USB stick),
    /// or the newest fake one is pulled out.
    func simulate(connect: Bool) {
        if connect {
            simulateCount += 1
            let sd = simulateCount % 2 == 1
            let total: Int64 = sd ? 64_000_000_000 : 128_000_000_000
            let d = DriveInfo(url: URL(fileURLWithPath: "/Volumes/Simulated \(simulateCount)"),
                              name: sd ? "SD Card" : "USB Drive", total: total,
                              free: sd ? 21_400_000_000 : 9_800_000_000,
                              kind: sd ? .sd : .usb, wholeDisk: nil)
            simulated.insert(d.id)
            // The SD card is busy, to show "In use by" and a failed eject.
            if sd {
                blockers[d.id] = [
                    DriveBlocker(pid: -10, process: "Preview", app: "Preview", appPID: -10,
                                 bundleID: "com.apple.Preview"),
                    DriveBlocker(pid: -11, process: "zsh", app: "Terminal", appPID: -12,
                                 bundleID: "com.apple.Terminal"),
                ]
            }
            drives.append(d)
            announce(d, .connected)
            syncTab()
        } else if let d = drives.last(where: { simulated.contains($0.id) }) {
            removeSimulated(d, .removed)
        }
    }

    private func removeSimulated(_ d: DriveInfo, _ e: Event) {
        simulated.remove(d.id)
        drives.removeAll { $0.id == d.id }
        ejectState[d.id] = nil
        blockers[d.id] = nil
        announce(d, e)
        syncTab()
    }

    // MARK: Space

    /// Re-reads free space (the tab calls this as it opens).
    func refresh() {
        drives = drives.map { d in
            var d = d
            if let (total, free) = Self.capacity(d.url) { d.total = total; d.free = free }
            return d
        }
        drives.forEach { scanBlockers($0) }
    }

    // MARK: Eject

    func eject(_ d: DriveInfo) {
        guard ejectState[d.id] != .ejecting else { return }
        ejectState[d.id] = .ejecting
        if simulated.contains(d.id) {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.6))
                guard let self else { return }
                if self.blockers[d.id]?.isEmpty == false {
                    self.ejectState[d.id] = .failed("in use")
                    self.ejectFailures[d.id, default: 0] += 1
                    Haptics.error()
                } else {
                    self.removeSimulated(d, .ejected)
                }
            }
            return
        }
        ejectedByUs.insert(d.id)
        FileManager.default.unmountVolume(at: d.url, options: [.allPartitionsAndEjectDisk, .withoutUI]) { error in
            let message = error.map { ($0 as NSError).localizedFailureReason ?? $0.localizedDescription }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { [weak self] in
                    guard let self, let message else { return }
                    self.ejectedByUs.remove(d.id)
                    self.ejectState[d.id] = .failed(message)
                    self.ejectFailures[d.id, default: 0] += 1
                    Haptics.error()
                    self.scanBlockers(d)
                }
            }
        }
    }

    /// Unmounts even with files open (they may lose unsaved changes).
    func forceEject(_ d: DriveInfo) {
        if simulated.contains(d.id) { removeSimulated(d, .ejected); return }
        guard let disk = d.wholeDisk else { return }
        ejectState[d.id] = .forcing
        ejectedByUs.insert(d.id)
        Task.detached {
            let ok = Self.run("/usr/sbin/diskutil", ["unmountDisk", "force", disk]).status == 0
                && Self.run("/usr/sbin/diskutil", ["eject", disk]).status == 0
            await MainActor.run { [weak self] in
                guard let self, !ok, self.drives.contains(where: { $0.id == d.id }) else { return }
                self.ejectedByUs.remove(d.id)
                self.ejectState[d.id] = .failed("The drive couldn't be ejected.")
                self.ejectFailures[d.id, default: 0] += 1
                Haptics.error()
            }
        }
    }

    func quit(_ b: DriveBlocker, on d: DriveInfo) {
        if simulated.contains(d.id) {
            blockers[d.id]?.removeAll { $0.appPID == b.appPID }
            return
        }
        guard let pid = b.appPID, let app = NSRunningApplication(processIdentifier: pid) else { return }
        app.terminate()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.scanBlockers(d)
        }
    }

    // MARK: What's using it

    func scanBlockers(_ d: DriveInfo) {
        guard !scanning.contains(d.id), !simulated.contains(d.id) else { return }
        scanning.insert(d.id)
        let path = d.url.path
        Task.detached {
            let found = Self.lsof(path)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.scanning.remove(d.id)
                self.blockers[d.id] = found
            }
        }
    }

    /// Processes with open files or a working directory on the volume.
    /// Only this user's processes are visible (system ones like Spotlight
    /// need root), which covers almost every "disk in use" case.
    private nonisolated static func lsof(_ mountPoint: String) -> [DriveBlocker] {
        let out = run("/usr/sbin/lsof", ["-w", "+c", "0", "-F", "pc", "--", mountPoint]).output
        var seen: [pid_t: String] = [:]
        var order: [pid_t] = []
        var pid: pid_t?
        for line in out.split(separator: "\n") {
            guard let tag = line.first else { continue }
            let value = String(line.dropFirst())
            if tag == "p" {
                pid = pid_t(value)
                if let pid, seen[pid] == nil { order.append(pid) }
            } else if tag == "c", let pid {
                seen[pid] = value
            }
        }
        let me = ProcessInfo.processInfo.processIdentifier
        return order.filter { $0 != me }.map { pid in
            let owner = owningApp(pid)
            return DriveBlocker(pid: pid, process: seen[pid] ?? "pid \(pid)",
                                app: owner?.localizedName, appPID: owner?.processIdentifier)
        }
    }

    /// The app a process is, or the nearest app above it (a shell's Terminal).
    private nonisolated static func owningApp(_ pid: pid_t) -> NSRunningApplication? {
        var p = pid
        for _ in 0..<8 {
            if let app = NSRunningApplication(processIdentifier: p), app.bundleIdentifier != nil { return app }
            guard let parent = parentPID(p), parent > 1 else { return nil }
            p = parent
        }
        return nil
    }

    private nonisolated static func parentPID(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    private nonisolated static func run(_ tool: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    // MARK: Volume info

    /// A local, user-visible external volume; nil for disk images, network
    /// shares and internal disks.
    private static func info(for url: URL) -> DriveInfo? {
        let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsEjectableKey, .volumeIsRemovableKey,
                                         .volumeIsInternalKey, .volumeIsBrowsableKey, .volumeLocalizedNameKey,
                                         .volumeIsRootFileSystemKey]
        guard let v = try? url.resourceValues(forKeys: keys),
              v.volumeIsLocal == true, v.volumeIsBrowsable != false, v.volumeIsRootFileSystem != true,
              v.volumeIsEjectable == true || v.volumeIsRemovable == true || v.volumeIsInternal == false
        else { return nil }
        guard let session, let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let desc = DADiskCopyDescription(disk) as? [String: Any] else { return nil }
        let proto = desc[kDADiskDescriptionDeviceProtocolKey as String] as? String ?? ""
        // Mounted .dmg files are "Virtual Interface": not a device.
        if proto == "Virtual Interface" || proto == "Disk Image" { return nil }
        let model = (desc[kDADiskDescriptionDeviceModelKey as String] as? String ?? "").lowercased()
        let kind: DriveInfo.Kind = proto == "Secure Digital" || model.contains("sd") && model.contains("card")
            ? .sd : proto == "USB" ? .usb : .other
        let whole = DADiskCopyWholeDisk(disk).flatMap { DADiskGetBSDName($0) }.map { String(cString: $0) }
        let (total, free) = capacity(url) ?? (0, 0)
        return DriveInfo(url: url, name: v.volumeLocalizedName ?? url.lastPathComponent,
                         total: total, free: free, kind: kind, wholeDisk: whole)
    }

    private static func capacity(_ url: URL) -> (Int64, Int64)? {
        guard let v = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacity else { return nil }
        return (Int64(total), Int64(free))
    }
}

extension Int64 {
    /// "12.4 GB", "980 MB".
    var byteString: String {
        ByteCountFormatter.string(fromByteCount: self, countStyle: .file)
    }
}
