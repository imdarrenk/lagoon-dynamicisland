import Combine
import Foundation

/// Owns every feature module and starts/stops them. Views get services from
/// here; modules talk to the island only through IslandController.
@MainActor
final class ModuleHub {
    let nowPlaying: NowPlayingService
    let shelf: ShelfStore
    let clipboard: ClipboardMonitor
    let drop: DropCoordinator
    let shelfUI = ShelfUIState()
    let shelfPrompt: ShelfRemovalPrompt
    let hud: HUDService
    let battery: BatteryService
    let bluetooth: BluetoothService
    let calendar: CalendarService
    let downloads: DownloadsService
    let agents: AgentService
    let lidGuard: LidGuard
    let drives: DrivesService
    let mirror = MirrorService()
    let unlock: UnlockService
    let privacy: PrivacyService
    let teleprompter: TeleprompterService

    private let prefs = Preferences.shared
    private weak var controller: IslandController?
    private var cancellables: Set<AnyCancellable> = []

    init(controller: IslandController) {
        nowPlaying = NowPlayingService(controller: controller)
        shelf = ShelfStore()
        clipboard = ClipboardMonitor(store: shelf)
        drop = DropCoordinator(controller: controller, store: shelf)
        shelfPrompt = ShelfRemovalPrompt(controller: controller, store: shelf)
        hud = HUDService(controller: controller)
        battery = BatteryService(controller: controller)
        bluetooth = BluetoothService(controller: controller)
        calendar = CalendarService(controller: controller)
        downloads = DownloadsService(controller: controller)
        agents = AgentService(controller: controller)
        lidGuard = LidGuard(agents: agents)
        drives = DrivesService(controller: controller)
        unlock = UnlockService(controller: controller)
        privacy = PrivacyService(controller: controller, mirror: mirror)
        teleprompter = TeleprompterService(controller: controller)
        self.controller = controller
        // Closing on the mirror: freeze its last frame so the picture
        // shrinks into the notch instead of a blank panel.
        controller.willDropSurfaceGlass = { [weak controller, mirror] in
            guard controller?.selectedTab == .mirror else { return }
            mirror.freeze()
        }

        // Anything held on the Shelf shows as a folder in the wings.
        shelf.$items
            .map { $0.contains { $0.source == .held } }
            .removeDuplicates()
            .sink { [weak controller] has in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if has { controller?.register(Activity(id: .shelf, priority: .shelf)) }
                        else { controller?.remove(.shelf) }
                    }
                }
            }
            .store(in: &cancellables)
    }

    func start() {
        nowPlaying.start()
        battery.start()
        unlock.start()
        drives.start()
        privacy.start()
        toggle(prefs.$hudEnabled) { $0 ? $1.hud.start() : $1.hud.stop() }
        toggle(prefs.$bluetoothEnabled) { $0 ? $1.bluetooth.start() : $1.bluetooth.stop() }
        toggle(prefs.$calendarEnabled) { $0 ? $1.calendar.start() : $1.calendar.stop() }
        toggle(prefs.$downloadsEnabled) { $0 ? $1.downloads.start() : $1.downloads.stop() }
        toggle(prefs.$agentsEnabled) { $0 ? $1.agents.start() : $1.agents.stop() }
        toggle(prefs.$teleprompterEnabled) { on, hub in
            if !on { hub.teleprompter.finish() }
            hub.controller?.setPrompterTab(on)
        }
        // Heads-up flips re-arm the calendar (it reads the pref itself).
        prefs.$calendarHeadsUp.dropFirst().removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.calendar.refresh() } }
        }.store(in: &cancellables)
        prefs.$mirrorSize.dropFirst().removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.controller?.applyMirrorSize() } }
        }.store(in: &cancellables)
        prefs.$meetingLeadMinutes.dropFirst().removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.calendar.refresh() } }
        }.store(in: &cancellables)
        prefs.$clipboardHistoryEnabled
            .removeDuplicates()
            .sink { [weak self] on in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    on ? self.clipboard.start() : self.clipboard.stop()
                }
            }
            .store(in: &cancellables)
        prefs.$shelfRetentionDays.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.shelf.prune() } }
        }.store(in: &cancellables)
        prefs.$clipboardHistoryLimit.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.shelf.prune() } }
        }.store(in: &cancellables)
    }

    /// Starts/stops a module when its preference flips (on the next main
    /// loop turn, so the new value has been stored).
    private func toggle(_ pref: Published<Bool>.Publisher, _ apply: @escaping @MainActor (Bool, ModuleHub) -> Void) {
        pref.removeDuplicates().sink { [weak self] on in
            DispatchQueue.main.async { MainActor.assumeIsolated { if let self { apply(on, self) } } }
        }.store(in: &cancellables)
    }

    func stop() {
        nowPlaying.stop()
        hud.stop()
        battery.stop()
        bluetooth.stop()
        calendar.stop()
        downloads.stop()
        agents.stop()
        lidGuard.stop()
        drives.stop()
        unlock.stop()
        clipboard.stop()
        shelf.flush()
        cancellables.removeAll()
    }
}
