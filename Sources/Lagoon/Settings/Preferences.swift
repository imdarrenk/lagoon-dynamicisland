import Foundation
import Combine

/// User preferences backed by UserDefaults, edited in the Settings window
/// (`SettingsView`). Every change applies immediately.
final class Preferences: ObservableObject {
    static let shared = Preferences()
    private let defaults = UserDefaults.standard

    /// 0 = automatic (built-in notched display, else the primary display).
    @Published var displayID: UInt32 { didSet { defaults.set(Int(displayID), forKey: Keys.displayID) } }
    /// Seconds the pointer must rest on the notch before it "breathes".
    @Published var hoverDelay: Double { didSet { defaults.set(hoverDelay, forKey: Keys.hoverDelay) } }
    /// Seconds after the pointer leaves the expanded island before it collapses.
    @Published var collapseDelay: Double { didSet { defaults.set(collapseDelay, forKey: Keys.collapseDelay) } }
    /// Expand on hover instead of on click.
    @Published var expandOnHover: Bool { didSet { defaults.set(expandOnHover, forKey: Keys.expandOnHover) } }
    /// Multiplier for animation speed (1 = spec, 1.5 = faster).
    @Published var animationSpeed: Double { didSet { defaults.set(animationSpeed, forKey: Keys.animationSpeed) } }

    /// Now Playing module on/off.
    @Published var nowPlayingEnabled: Bool { didSet { defaults.set(nowPlayingEnabled, forKey: Keys.nowPlayingEnabled) } }
    /// Brief "track changed" peek when a new song starts.
    /// Seconds a paused track stays in the compact island before it leaves.
    @Published var pausedLinger: Double { didSet { defaults.set(pausedLinger, forKey: Keys.pausedLinger) } }

    /// Island becomes a drop target while dragging something towards it.
    @Published var shelfDropEnabled: Bool { didSet { defaults.set(shelfDropEnabled, forKey: Keys.shelfDropEnabled) } }
    /// Record the system clipboard into the Shelf's history.
    @Published var clipboardHistoryEnabled: Bool { didSet { defaults.set(clipboardHistoryEnabled, forKey: Keys.clipboardHistoryEnabled) } }
    /// Unpinned clipboard items kept.
    @Published var clipboardHistoryLimit: Int { didSet { defaults.set(clipboardHistoryLimit, forKey: Keys.clipboardHistoryLimit) } }
    /// Unpinned items expire after this many days (0 = never).
    @Published var shelfRetentionDays: Int { didSet { defaults.set(shelfRetentionDays, forKey: Keys.shelfRetentionDays) } }
    /// Bundle IDs whose clipboard is never recorded.
    /// Players whose music never takes the island (right-click "Don't Show
    /// Music from …"), by bundle id.
    @Published var mutedPlayers: [String] { didSet { defaults.set(mutedPlayers, forKey: Keys.mutedPlayers) } }
    @Published var clipboardExcludedApps: [String] { didSet { defaults.set(clipboardExcludedApps, forKey: Keys.clipboardExcludedApps) } }

    /// Replace the system volume / brightness overlay (needs Accessibility).
    @Published var hudEnabled: Bool { didSet { defaults.set(hudEnabled, forKey: Keys.hudEnabled) } }
    /// The Accessibility explainer was shown once already.
    @Published var accessibilityPromptShown: Bool { didSet { defaults.set(accessibilityPromptShown, forKey: Keys.accessibilityPromptShown) } }
    /// The first-launch tour was finished or closed.
    @Published var onboardingDone: Bool { didSet { defaults.set(onboardingDone, forKey: Keys.onboardingDone) } }
    /// Plugged in / unplugged / low / full alerts.
    @Published var batteryAlertsEnabled: Bool { didSet { defaults.set(batteryAlertsEnabled, forKey: Keys.batteryAlertsEnabled) } }
    /// Permanent battery percentage in the wings when nothing else shows.
    @Published var batteryPercentWing: Bool { didSet { defaults.set(batteryPercentWing, forKey: Keys.batteryPercentWing) } }
    /// AirPods / Bluetooth connect and disconnect alerts.
    @Published var bluetoothEnabled: Bool { didSet { defaults.set(bluetoothEnabled, forKey: Keys.bluetoothEnabled) } }
    /// Calendar tab data and the meeting-soon heads-up.
    @Published var calendarEnabled: Bool { didSet { defaults.set(calendarEnabled, forKey: Keys.calendarEnabled) } }
    @Published var calendarHeadsUp: Bool { didSet { defaults.set(calendarHeadsUp, forKey: Keys.calendarHeadsUp) } }
    /// Browser download progress in the wings.
    @Published var downloadsEnabled: Bool { didSet { defaults.set(downloadsEnabled, forKey: Keys.downloadsEnabled) } }
    /// Music steps out of the island while the app playing it is in front.
    @Published var nowPlayingHideInApp: Bool { didSet { defaults.set(nowPlayingHideInApp, forKey: Keys.nowPlayingHideInApp) } }
    /// Coding agent (Claude Code) status in the island.
    @Published var agentsEnabled: Bool { didSet { defaults.set(agentsEnabled, forKey: Keys.agentsEnabled) } }
    /// Claude Code steps out of the island while the Claude app is in front.
    @Published var agentsHideInClaude: Bool { didSet { defaults.set(agentsHideInClaude, forKey: Keys.agentsHideInClaude) } }
    /// The Teleprompter tab.
    @Published var teleprompterEnabled: Bool { didSet { defaults.set(teleprompterEnabled, forKey: Keys.teleprompterEnabled) } }
    /// The script the teleprompter reads.
    @Published var teleprompterScript: String { didSet { defaults.set(teleprompterScript, forKey: Keys.teleprompterScript) } }
    /// Reading speed, in words per minute.
    @Published var teleprompterSpeed: Double { didSet { defaults.set(teleprompterSpeed, forKey: Keys.teleprompterSpeed) } }
    static let teleprompterSpeeds: ClosedRange<Double> = 60...260
    /// Point size of the script.
    @Published var teleprompterTextSize: Double { didSet { defaults.set(teleprompterTextSize, forKey: Keys.teleprompterTextSize) } }
    /// Count down 3, 2, 1 before starting from the top.
    @Published var teleprompterCountdown: Bool { didSet { defaults.set(teleprompterCountdown, forKey: Keys.teleprompterCountdown) } }
    /// Stay awake with the lid shut while Claude Code works, and chime on close.
    @Published var lidKeepAwake: Bool { didSet { defaults.set(lidKeepAwake, forKey: Keys.lidKeepAwake) } }
    /// Which `LidChime` plays when the lid closes.
    @Published var lidChime: String { didSet { defaults.set(lidChime, forKey: Keys.lidChime) } }
    /// Clipboard history shortcut (`Shortcut.stored`); empty = none.
    @Published var clipboardHotKey: String { didSet { defaults.set(clipboardHotKey, forKey: Keys.clipboardHotKey) } }
    @Published var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: Keys.hapticsEnabled) } }
    /// Blur and dim the rest of the screen while the island is expanded.
    @Published var backdropBlur: Bool { didSet { defaults.set(backdropBlur, forKey: Keys.backdropBlur) } }
    /// Lock-to-unlock flourish in the notch when the Mac wakes or unlocks.
    @Published var unlockAnimation: Bool { didSet { defaults.set(unlockAnimation, forKey: Keys.unlockAnimation) } }
    /// A short latch click when the Mac locks.
    @Published var lockSound: Bool { didSet { defaults.set(lockSound, forKey: Keys.lockSound) } }
    /// `LockSound` played as the Mac locks, and as it unlocks.
    @Published var lockSoundStyle: String { didSet { defaults.set(lockSoundStyle, forKey: Keys.lockSoundStyle) } }
    @Published var unlockSoundStyle: String { didSet { defaults.set(unlockSoundStyle, forKey: Keys.unlockSoundStyle) } }
    /// Low-battery warnings for AirPods and other Bluetooth devices.
    @Published var deviceLowBattery: Bool { didSet { defaults.set(deviceLowBattery, forKey: Keys.deviceLowBattery) } }
    /// First warning level (%); a second comes at half of it.
    @Published var deviceLowBatteryLevel: Int { didSet { defaults.set(deviceLowBatteryLevel, forKey: Keys.deviceLowBatteryLevel) } }
    /// Seconds resting on the island before it opens (hover-to-open and
    /// the switcher's open).
    @Published var openDelay: Double { didSet { defaults.set(openDelay, forKey: Keys.openDelay) } }
    /// Seconds resting on an activity's wings before it grows into its peek.
    @Published var peekDelay: Double { didSet { defaults.set(peekDelay, forKey: Keys.peekDelay) } }
    /// With several activities, seconds the hovered one shows in full (its
    /// right side back) before it grows into its peek.
    @Published var fullViewDuration: Double { didSet { defaults.set(fullViewDuration, forKey: Keys.fullViewDuration) } }
    /// Mirror tab size, as a scale of the standard size.
    @Published var mirrorSize: Double { didSet { defaults.set(mirrorSize, forKey: Keys.mirrorSize) } }
    /// Points the island reaches below the notch (0 = flush with it).
    @Published var islandHeight: Double { didSet { defaults.set(islandHeight, forKey: Keys.islandHeight) } }
    /// The island is in its height-adjusting mode (not saved).
    @Published var tuningIslandHeight = false
    /// The mirror is open on the notch being resized (not saved).
    @Published var tuningMirrorSize = false
    /// Minutes before a meeting that the heads-up appears.
    @Published var meetingLeadMinutes: Int { didSet { defaults.set(meetingLeadMinutes, forKey: Keys.meetingLeadMinutes) } }
    /// Status item in the menu bar (Settings stays reachable from the
    /// Dock, Spotlight or the island's context menu without it).
    @Published var showMenuBarIcon: Bool { didSet { defaults.set(showMenuBarIcon, forKey: Keys.showMenuBarIcon) } }
    /// Ask GitHub for a newer version once a day.
    @Published var checkForUpdates: Bool { didSet { defaults.set(checkForUpdates, forKey: Keys.checkForUpdates) } }

    private enum Keys {
        static let hudEnabled = "hudEnabled"
        static let onboardingDone = "onboardingDone"
        static let accessibilityPromptShown = "accessibilityPromptShown"
        static let batteryAlertsEnabled = "batteryAlertsEnabled"
        static let batteryPercentWing = "batteryPercentWing"
        static let bluetoothEnabled = "bluetoothEnabled"
        static let calendarEnabled = "calendarEnabled"
        static let calendarHeadsUp = "calendarHeadsUp"
        static let downloadsEnabled = "downloadsEnabled"
        static let agentsEnabled = "agentsEnabled"
        static let teleprompterEnabled = "teleprompterEnabled"
        static let agentsHideInClaude = "agentsHideInClaude"
        static let nowPlayingHideInApp = "nowPlayingHideInApp"
        static let teleprompterScript = "teleprompterScript"
        static let teleprompterSpeed = "teleprompterSpeed"
        static let teleprompterTextSize = "teleprompterTextSize"
        static let teleprompterCountdown = "teleprompterCountdown"
        static let lidKeepAwake = "lidKeepAwake"
        static let lidChime = "lidChime"
        static let clipboardHotKey = "clipboardHotKey"
        static let hapticsEnabled = "hapticsEnabled"
        static let backdropBlur = "backdropBlur"
        static let shelfDropEnabled = "shelfDropEnabled"
        static let clipboardHistoryEnabled = "clipboardHistoryEnabled"
        static let clipboardHistoryLimit = "clipboardHistoryLimit"
        static let shelfRetentionDays = "shelfRetentionDays"
        static let clipboardExcludedApps = "clipboardExcludedApps"
        static let mutedPlayers = "mutedPlayers"
        static let nowPlayingEnabled = "nowPlayingEnabled"
        static let pausedLinger = "pausedLinger"
        static let displayID = "displayID"
        static let hoverDelay = "hoverDelay"
        static let collapseDelay = "collapseDelay"
        static let expandOnHover = "expandOnHover"
        static let animationSpeed = "animationSpeed"
        static let unlockAnimation = "unlockAnimation"
        static let lockSound = "lockSound"
        static let lockSoundStyle = "lockSoundStyle"
        static let unlockSoundStyle = "unlockSoundStyle"
        static let deviceLowBattery = "deviceLowBattery"
        static let deviceLowBatteryLevel = "deviceLowBatteryLevel"
        static let openDelay = "openDelay"
        static let peekDelay = "peekDelay"
        static let fullViewDuration = "fullViewDuration"
        static let mirrorSize = "mirrorSize"
        static let islandHeight = "islandHeight"
        static let meetingLeadMinutes = "meetingLeadMinutes"
        static let showMenuBarIcon = "showMenuBarIcon"
        static let checkForUpdates = "checkForUpdates"
    }

    private init() {
        defaults.register(defaults: [
            Keys.displayID: 0,
            Keys.hudEnabled: true,
            Keys.accessibilityPromptShown: false,
            Keys.onboardingDone: false,
            Keys.batteryAlertsEnabled: true,
            Keys.batteryPercentWing: false,
            Keys.bluetoothEnabled: true,
            Keys.calendarEnabled: true,
            Keys.calendarHeadsUp: true,
            Keys.downloadsEnabled: true,
            Keys.agentsEnabled: true,
            Keys.teleprompterEnabled: true,
            Keys.agentsHideInClaude: true,
            Keys.nowPlayingHideInApp: true,
            Keys.teleprompterScript: "",
            Keys.teleprompterSpeed: 140.0,
            Keys.teleprompterTextSize: 22.0,
            Keys.teleprompterCountdown: true,
            Keys.lidKeepAwake: true,
            Keys.lidChime: "sonar",
            Keys.clipboardHotKey: Shortcut.clipboardDefault.stored,
            Keys.hapticsEnabled: true,
            Keys.backdropBlur: true,
            Keys.hoverDelay: 0.08,
            Keys.collapseDelay: 0.35,
            Keys.expandOnHover: false,
            Keys.animationSpeed: 1.0,
            Keys.unlockAnimation: true,
            Keys.lockSound: true,
            Keys.lockSoundStyle: LockSound.padlock.rawValue,
            Keys.unlockSoundStyle: LockSound.padlock.rawValue,
            Keys.deviceLowBattery: true,
            Keys.deviceLowBatteryLevel: 20,
            Keys.openDelay: 1.0,
            Keys.peekDelay: 0.6,
            Keys.fullViewDuration: 1.0,
            Keys.mirrorSize: 1.0,
            Keys.islandHeight: 0.0,
            Keys.meetingLeadMinutes: 10,
            Keys.showMenuBarIcon: true,
            Keys.checkForUpdates: true,
            Keys.nowPlayingEnabled: true,
            Keys.pausedLinger: 20.0,
            Keys.shelfDropEnabled: true,
            Keys.clipboardHistoryEnabled: true,
            Keys.clipboardHistoryLimit: 50,
            Keys.shelfRetentionDays: 7,
            Keys.clipboardExcludedApps: [
                "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password",
                "com.agilebits.onepassword7", "com.bitwarden.desktop", "com.lastpass.LastPass",
            ],
        ])
        hudEnabled = defaults.bool(forKey: Keys.hudEnabled)
        accessibilityPromptShown = defaults.bool(forKey: Keys.accessibilityPromptShown)
        onboardingDone = defaults.bool(forKey: Keys.onboardingDone)
        batteryAlertsEnabled = defaults.bool(forKey: Keys.batteryAlertsEnabled)
        batteryPercentWing = defaults.bool(forKey: Keys.batteryPercentWing)
        bluetoothEnabled = defaults.bool(forKey: Keys.bluetoothEnabled)
        calendarEnabled = defaults.bool(forKey: Keys.calendarEnabled)
        calendarHeadsUp = defaults.bool(forKey: Keys.calendarHeadsUp)
        downloadsEnabled = defaults.bool(forKey: Keys.downloadsEnabled)
        agentsEnabled = defaults.bool(forKey: Keys.agentsEnabled)
        teleprompterEnabled = defaults.bool(forKey: Keys.teleprompterEnabled)
        agentsHideInClaude = defaults.bool(forKey: Keys.agentsHideInClaude)
        nowPlayingHideInApp = defaults.bool(forKey: Keys.nowPlayingHideInApp)
        teleprompterScript = defaults.string(forKey: Keys.teleprompterScript) ?? ""
        teleprompterSpeed = min(Self.teleprompterSpeeds.upperBound,
                                max(Self.teleprompterSpeeds.lowerBound, defaults.double(forKey: Keys.teleprompterSpeed)))
        teleprompterTextSize = min(36, max(16, defaults.double(forKey: Keys.teleprompterTextSize)))
        teleprompterCountdown = defaults.bool(forKey: Keys.teleprompterCountdown)
        lidKeepAwake = defaults.bool(forKey: Keys.lidKeepAwake)
        lidChime = defaults.string(forKey: Keys.lidChime) ?? "sonar"
        clipboardHotKey = defaults.string(forKey: Keys.clipboardHotKey) ?? Shortcut.clipboardDefault.stored
        hapticsEnabled = defaults.bool(forKey: Keys.hapticsEnabled)
        backdropBlur = defaults.bool(forKey: Keys.backdropBlur)
        displayID = UInt32(truncatingIfNeeded: defaults.integer(forKey: Keys.displayID))
        hoverDelay = defaults.double(forKey: Keys.hoverDelay)
        collapseDelay = defaults.double(forKey: Keys.collapseDelay)
        expandOnHover = defaults.bool(forKey: Keys.expandOnHover)
        animationSpeed = max(0.25, defaults.double(forKey: Keys.animationSpeed))
        nowPlayingEnabled = defaults.bool(forKey: Keys.nowPlayingEnabled)
        pausedLinger = defaults.double(forKey: Keys.pausedLinger)
        shelfDropEnabled = defaults.bool(forKey: Keys.shelfDropEnabled)
        clipboardHistoryEnabled = defaults.bool(forKey: Keys.clipboardHistoryEnabled)
        clipboardHistoryLimit = max(5, defaults.integer(forKey: Keys.clipboardHistoryLimit))
        shelfRetentionDays = defaults.integer(forKey: Keys.shelfRetentionDays)
        unlockAnimation = defaults.bool(forKey: Keys.unlockAnimation)
        lockSound = defaults.bool(forKey: Keys.lockSound)
        lockSoundStyle = defaults.string(forKey: Keys.lockSoundStyle).flatMap(LockSound.init(rawValue:))?.rawValue ?? LockSound.padlock.rawValue
        unlockSoundStyle = defaults.string(forKey: Keys.unlockSoundStyle).flatMap(LockSound.init(rawValue:))?.rawValue ?? LockSound.padlock.rawValue
        deviceLowBattery = defaults.bool(forKey: Keys.deviceLowBattery)
        deviceLowBatteryLevel = min(50, max(5, defaults.integer(forKey: Keys.deviceLowBatteryLevel)))
        openDelay = min(3, max(0.2, defaults.double(forKey: Keys.openDelay)))
        peekDelay = min(2, max(0.1, defaults.double(forKey: Keys.peekDelay)))
        fullViewDuration = min(3, max(0.2, defaults.double(forKey: Keys.fullViewDuration)))
        mirrorSize = min(1.3, max(0.7, defaults.double(forKey: Keys.mirrorSize)))
        // Island Height used to measure from 1 pt below the notch; it now
        // measures from the notch itself, so a saved value shifts by 1.
        if !defaults.bool(forKey: "islandHeightFromNotch") {
            if defaults.object(forKey: Keys.islandHeight) != nil {
                defaults.set(defaults.double(forKey: Keys.islandHeight) + 1, forKey: Keys.islandHeight)
            }
            defaults.set(true, forKey: "islandHeightFromNotch")
        }
        islandHeight = min(10, max(-4, defaults.double(forKey: Keys.islandHeight)))
        meetingLeadMinutes = min(60, max(1, defaults.integer(forKey: Keys.meetingLeadMinutes)))
        showMenuBarIcon = defaults.bool(forKey: Keys.showMenuBarIcon)
        checkForUpdates = defaults.bool(forKey: Keys.checkForUpdates)
        clipboardExcludedApps = defaults.stringArray(forKey: Keys.clipboardExcludedApps) ?? []
        mutedPlayers = defaults.stringArray(forKey: Keys.mutedPlayers) ?? []
    }
}
