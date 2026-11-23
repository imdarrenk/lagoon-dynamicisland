import AppKit

/// Watches NSPasteboard.general for changes. macOS has no clipboard change
/// notification, so this polls `changeCount` (a cheap integer read) every
/// 0.5 s with generous timer tolerance so the wakeups coalesce with others.
@MainActor
final class ClipboardMonitor {
    private let store: ShelfStore
    private let prefs = Preferences.shared
    private let pb = NSPasteboard.general
    private var timer: Timer?
    private var lastCount = 0

    init(store: ShelfStore) { self.store = store }

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        lastCount = pb.changeCount
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        t.tolerance = 0.25
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let count = pb.changeCount
        guard count != lastCount else { return }
        lastCount = count
        guard count != store.ownChangeCount, !ShelfCapture.isPrivate(pb) else { return }
        let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let app, prefs.clipboardExcludedApps.contains(app) { return }
        guard let raw = ShelfCapture.read(pb) else { return }
        store.ingest(raw, source: .clipboard, app: app)
    }
}
