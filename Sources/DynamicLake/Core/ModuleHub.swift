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
    let hud: HUDService
    let battery: BatteryService
    let bluetooth: BluetoothService
    let calendar: CalendarService
    let downloads: DownloadsService
    let mirror = MirrorService()

    private let prefs = Preferences.shared
    private var cancellables: Set<AnyCancellable> = []

    init(controller: IslandController) {
        nowPlaying = NowPlayingService(controller: controller)
        shelf = ShelfStore()
        clipboard = ClipboardMonitor(store: shelf)
        drop = DropCoordinator(controller: controller, store: shelf)
        hud = HUDService(controller: controller)
        battery = BatteryService(controller: controller)
        bluetooth = BluetoothService(controller: controller)
        calendar = CalendarService(controller: controller)
        downloads = DownloadsService(controller: controller)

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
        toggle(prefs.$hudEnabled) { $0 ? $1.hud.start() : $1.hud.stop() }
        toggle(prefs.$bluetoothEnabled) { $0 ? $1.bluetooth.start() : $1.bluetooth.stop() }
        toggle(prefs.$calendarEnabled) { $0 ? $1.calendar.start() : $1.calendar.stop() }
        toggle(prefs.$downloadsEnabled) { $0 ? $1.downloads.start() : $1.downloads.stop() }
        // Heads-up flips re-arm the calendar (it reads the pref itself).
        prefs.$calendarHeadsUp.dropFirst().removeDuplicates().sink { [weak self] _ in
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
        clipboard.stop()
        shelf.flush()
        cancellables.removeAll()
    }
}
