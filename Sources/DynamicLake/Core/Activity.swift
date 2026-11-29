import Foundation

/// Every live activity the island can show. Modules register these with the
/// IslandController; the highest priority one owns the island, the second
/// one shows as the detached split bubble.
enum ActivityID: String, Hashable, CaseIterable {
    case nowPlaying
    /// Volume / brightness / keyboard backlight overlay.
    case hud
    /// Charging, unplugged, low and full alerts.
    case battery
    /// Optional permanent battery percentage in the right wing.
    case batteryWing
    /// Bluetooth device connected / disconnected.
    case device
    /// External drive (USB, SD card) attached, ejected or pulled out.
    case drive
    /// Meeting-soon heads-up.
    case calendar
    /// Coding agents (Claude Code) working, waiting or just finished.
    case agent
    /// Browser downloads in ~/Downloads.
    case download
    /// Files and snippets held on the Shelf: a folder in the wings.
    case shelf
    /// Lock-to-unlock flourish on wake / unlock.
    case unlock
    /// An app turned the camera or microphone on.
    case privacy
    // Debug activity (menu bar → Debug), used to exercise takeover.
    case demoAlert
}

/// Higher wins. Spec order: charging alert > HUD > … > now playing.
enum ActivityPriority: Int, Comparable {
    /// Background info (battery % wing): only shows when nothing else does,
    /// and never as the split bubble.
    case ambient = 1
    /// Held Shelf items: shows when nothing else does, or as the bubble.
    case shelf = 8
    case nowPlaying = 10
    case calendar = 35
    case download = 40
    case agent = 45
    /// Below the HUD, so pressing volume during an AirPods alert still answers.
    case device = 50
    case hud = 60
    case unlock = 70
    case batteryAlert = 80
    case charging = 90

    static func < (a: ActivityPriority, b: ActivityPriority) -> Bool { a.rawValue < b.rawValue }
}

struct Activity: Identifiable, Equatable {
    let id: ActivityID
    var priority: ActivityPriority
    /// Transient activities (alerts, HUDs) remove themselves after this long,
    /// and the island falls back to whatever was showing before.
    var lifetime: TimeInterval?
    /// Compact wings are wider than usual (HUD level bar, alert text).
    var wideWings = false
    /// When it was registered; breaks ties between equal priorities (newest wins).
    var since = Date()

    var isTransient: Bool { lifetime != nil }

    static func == (a: Activity, b: Activity) -> Bool {
        a.id == b.id && a.priority == b.priority && a.lifetime == b.lifetime && a.wideWings == b.wideWings
    }
}
