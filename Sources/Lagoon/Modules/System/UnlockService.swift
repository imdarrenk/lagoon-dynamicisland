import AppKit
import SwiftUI

/// A short lock-to-unlock flourish in the wings when the Mac unlocks, or
/// wakes without a lock screen. Specific-name distributed notifications
/// (`com.apple.screenIs…`) are still delivered to apps.
@MainActor
final class UnlockService: ObservableObject {
    /// Bumped per flourish; the view replays its animation on change.
    @Published private(set) var serial = 0
    /// The lock screen is up: the padlock sits closed in the wings.
    @Published private(set) var locked = false
    /// Lets the window manager lift the island above the lock screen.
    var onLockChange: ((Bool) -> Void)?

    private let controller: IslandController
    private let prefs = Preferences.shared
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var lastShown = Date.distantPast

    init(controller: IslandController) {
        self.controller = controller
    }

    func start() {
        guard observers.isEmpty else { return }
        let dnc = DistributedNotificationCenter.default()
        let ws = NSWorkspace.shared.notificationCenter
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping @MainActor () -> Void) {
            observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { body() }
            }))
        }
        watch(dnc, .init("com.apple.screenIsLocked")) { [weak self] in self?.setLocked(true) }
        watch(dnc, .init("com.apple.screenIsUnlocked")) { [weak self] in self?.setLocked(false) }
        // Waking straight to the desktop (no password after sleep) posts
        // no unlock; give a lock screen a moment to report itself first.
        watch(ws, NSWorkspace.screensDidWakeNotification) { [weak self] in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(0.6))
                guard let self, !self.locked else { return }
                self.show()
            }
        }
    }

    func stop() {
        for (c, o) in observers { c.removeObserver(o) }
        observers.removeAll()
    }

    private func setLocked(_ on: Bool) {
        guard on != locked else { return }
        locked = on
        controller.setScreenLocked(on)
        if on {
            playSound(locking: true)
            onLockChange?(true)
            // Stays until unlock (no lifetime).
            if prefs.unlockAnimation {
                controller.register(Activity(id: .unlock, priority: .unlock))
            }
        } else {
            // The padlock springs open; if the flourish is off (or just
            // played), the closed padlock must not linger.
            // (The sound plays as the padlock opens; without it, right away.)
            if !show() {
                controller.remove(.unlock)
                playSound(locking: false)
            }
            // Back to the normal Spaces once the flourish has played, so
            // the hand-off can't flicker over it.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, !self.locked else { return }
                self.onLockChange?(false)
            }
        }
    }

    private var soundsOn: Bool { prefs.lockSound && UISound.effectsEnabled }

    private func playSound(locking: Bool) {
        guard soundsOn else { return }
        let style = LockSound(rawValue: locking ? prefs.lockSoundStyle : prefs.unlockSoundStyle) ?? .padlock
        style.play(locking: locking)
    }

    /// Played by the padlock view on the frame it springs open: the sound,
    /// and a trackpad tap on each of its clicks.
    func playUnlockSound() {
        let style = LockSound(rawValue: prefs.unlockSoundStyle) ?? .padlock
        Haptics.pattern(style.clicks(locking: false))
        playSound(locking: false)
    }

    @discardableResult
    func show() -> Bool {
        guard prefs.unlockAnimation, Date().timeIntervalSince(lastShown) > 3 else { return false }
        lastShown = Date()
        serial += 1
        controller.register(Activity(id: .unlock, priority: .unlock, lifetime: 1.8))
        return true
    }
}

/// Padlock in the left wing: closed on the lock screen, then on unlock the
/// shackle pops up and swings open (the lock itself never swaps out).
struct UnlockCompactView: View {
    @ObservedObject var service: UnlockService
    let layout: IslandLayout
    private let open = State(initialValue: false)

    var body: some View {
        WingsView(layout: layout) {
            Padlock(open: open.wrappedValue ? 1 : 0, size: 15)
                .foregroundStyle(open.wrappedValue ? Color.green : .white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
        } trailing: {
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.green)
                .opacity(open.wrappedValue ? 1 : 0)
                .scaleEffect(open.wrappedValue ? 1 : 0.5)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 12)
        }
        .task(id: service.serial) {
            open.wrappedValue = false
            guard !service.locked else { return }
            try? await Task.sleep(for: .seconds(0.35))
            withAnimation(Padlock.spring) { open.wrappedValue = true }
            service.playUnlockSound()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(service.locked ? "Locked" : "Unlocked")
    }
}
