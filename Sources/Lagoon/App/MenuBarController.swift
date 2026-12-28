import AppKit
import Combine

/// Status-bar icon and a short menu: expand, clipboard history, Settings,
/// and Quit. Preferences live in the Settings window. Debug builds add a
/// Debug submenu that simulates activities.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let windowManager: IslandWindowManager
    private let openSettings: () -> Void
    private var controller: IslandController { windowManager.controller }
    private var visibility: AnyCancellable?
    private var updateBadge: AnyCancellable?

    init(windowManager: IslandWindowManager, openSettings: @escaping () -> Void) {
        self.windowManager = windowManager
        self.openSettings = openSettings
        super.init()
        if let button = statusItem.button {
            button.image = Self.glyph
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        visibility = Preferences.shared.$showMenuBarIcon.sink { [weak self] on in
            self?.statusItem.isVisible = on
        }
        // A dot on the icon while a newer version is waiting.
        updateBadge = Updates.shared.$available.sink { [weak self] release in
            self?.statusItem.button?.image = release == nil ? Self.glyph : Self.glyphWithUpdate
        }
        windowManager.contextMenu = { [weak self] in
            let menu = NSMenu()
            self?.fill(menu, island: true)
            return menu
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

    /// The activity the island's menu was opened on (kept for its actions).
    private var menuActivity: ActivityID?

    private func fill(_ menu: NSMenu, island: Bool = false) {
        menu.removeAllItems()

        // Right-clicked on a live activity: ways to put it away.
        if island {
            menuActivity = controller.contextActivity
            if let id = menuActivity {
                menu.addItem(item("Hide Until It Changes", #selector(hideUntilChange)))
                menu.addItem(item("Hide for 1 Hour", #selector(hideForHour)))
                if id == .nowPlaying, let app = playerName {
                    menu.addItem(item("Don't Show Music from \(app)", #selector(mutePlayer)))
                }
            }
            if controller.hasMinimized {
                menu.addItem(item("Show Hidden", #selector(showHidden)))
            }
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        }

        menu.addItem(item(controller.state == .expanded ? "Collapse Island" : "Expand Island",
                          #selector(toggleExpanded)))
        if Preferences.shared.clipboardHistoryEnabled {
            let shortcut = Shortcut(stored: Preferences.shared.clipboardHotKey)
            let open = item("Clipboard History", #selector(openHistory), key: shortcut?.key ?? "")
            if let shortcut { open.keyEquivalentModifierMask = shortcut.cocoaModifiers }
            menu.addItem(open)
        }

        // Only what needs attention surfaces here; everything else lives
        // in Settings.
        let prefs = Preferences.shared
        if prefs.hudEnabled && windowManager.modules.hud.needsPermission {
            menu.addItem(.separator())
            let grant = item("Allow Accessibility for Volume & Brightness…", #selector(grantAccessibility))
            grant.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
            menu.addItem(grant)
        }

        menu.addItem(.separator())
        if let release = Updates.shared.available {
            menu.addItem(item("Update to Lagoon \(release.version)…", #selector(showUpdate)))
        } else {
            menu.addItem(item("Check for Updates…", #selector(checkForUpdates)))
        }
        menu.addItem(item("Settings…", #selector(openSettingsWindow), key: ","))
        #if DEBUG
        menu.addItem(debugMenuItem())
        #endif
        menu.addItem(.separator())
        menu.addItem(item("Quit Lagoon", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func toggleExpanded() { controller.toggleExpanded() }

    private var playerName: String? {
        guard let id = windowManager.modules.nowPlaying.snapshot?.bundleID, !id.isEmpty else { return nil }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return nil
    }

    @objc private func hideUntilChange() { if let id = menuActivity { controller.tuck(id) } }
    @objc private func hideForHour() { if let id = menuActivity { controller.tuck(id, for: 3600) } }
    @objc private func mutePlayer() { windowManager.modules.nowPlaying.muteCurrentPlayer() }
    @objc private func showHidden() { controller.restoreMinimized() }
    @objc private func grantAccessibility() { windowManager.modules.hud.showPermissionPrompt() }
    @objc private func openHistory() { windowManager.openClipboardHistory() }
    @objc private func openSettingsWindow() { openSettings() }
    /// Software Update is in Settings › General.
    @objc private func showUpdate() {
        NotificationCenter.default.post(name: .lagoonShowSettingsPane, object: SettingsPane.general.rawValue)
    }
    @objc private func checkForUpdates() {
        showUpdate()
        Task { await Updates.shared.check() }
    }
    @objc private func quit() { NSApp.terminate(nil) }

    #if DEBUG
    // MARK: Debug

    private func debugMenuItem() -> NSMenuItem {
        let root = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.addItem(item("Simulate Charging Alert (takeover)", #selector(simulateAlert)))
        sub.addItem(item("Simulate Meeting Soon", #selector(simulateMeeting)))
        sub.addItem(item("Simulate Download", #selector(simulateDownload)))
        sub.addItem(item("Simulate Coding Agent", #selector(simulateAgent)))
        sub.addItem(item("Show Now Playing Peek", #selector(showPeek)))
        sub.addItem(.separator())
        sub.addItem(item("Simulate Plugged In", #selector(simulatePlugged)))
        sub.addItem(item("Simulate Low Battery", #selector(simulateLow)))
        sub.addItem(item("Simulate Unplugged", #selector(simulateUnplugged)))
        sub.addItem(item("Simulate Device Connected (cycles)", #selector(simulateAirPods)))
        sub.addItem(item("Simulate Device Disconnected", #selector(simulateAirPodsGone)))
        sub.addItem(item("Simulate Device Low Battery", #selector(simulateAirPodsLow)))
        sub.addItem(item("Simulate Unlock", #selector(simulateUnlock)))
        sub.addItem(item("Simulate Drive Plugged In (cycles)", #selector(simulateDrive)))
        sub.addItem(item("Simulate Drive Removed", #selector(simulateDriveGone)))
        root.submenu = sub
        return root
    }

    @objc private func simulateAlert() {
        controller.register(Activity(id: .demoAlert, priority: .charging, lifetime: 3))
    }
    @objc private func simulateMeeting() { windowManager.modules.calendar.simulateHeadsUp() }
    @objc private func simulateDownload() { windowManager.modules.downloads.simulate() }
    @objc private func simulateAgent() { windowManager.modules.agents.simulate() }
    @objc private func showPeek() {
        if controller.isActive(.nowPlaying) { controller.peek(.nowPlaying) }
    }
    @objc private func simulatePlugged() { windowManager.modules.battery.simulate(.pluggedIn) }
    @objc private func simulateLow() { windowManager.modules.battery.simulate(.low(20)) }
    @objc private func simulateUnplugged() { windowManager.modules.battery.simulate(.unplugged) }
    @objc private func simulateAirPods() { windowManager.modules.bluetooth.simulate(.connected) }
    @objc private func simulateAirPodsGone() { windowManager.modules.bluetooth.simulate(.disconnected) }
    @objc private func simulateAirPodsLow() { windowManager.modules.bluetooth.simulate(.lowBattery) }
    @objc private func simulateUnlock() { windowManager.modules.unlock.show() }
    @objc private func simulateDrive() { windowManager.modules.drives.simulate(connect: true) }
    @objc private func simulateDriveGone() { windowManager.modules.drives.simulate(connect: false) }
    #endif

    /// The app icon reduced to a template glyph: the island card with the
    /// artwork square and sound bars cut out. Drawn as a path so it stays
    /// crisp at any scale and follows the menu bar's tint.
    private static let glyph = makeGlyph(dot: false)
    private static let glyphWithUpdate = makeGlyph(dot: true)

    private static func makeGlyph(dot: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let path = NSBezierPath(roundedRect: NSRect(x: 1, y: 3.5, width: 16, height: 11), xRadius: 3.6, yRadius: 3.6)
            path.append(NSBezierPath(roundedRect: NSRect(x: 3.4, y: 6.25, width: 5.5, height: 5.5), xRadius: 1.4, yRadius: 1.4))
            for (i, h) in [CGFloat(2.6), 4.6, 3.2].enumerated() {
                let x = 10.6 + CGFloat(i) * 1.9
                path.append(NSBezierPath(roundedRect: NSRect(x: x, y: 9 - h / 2, width: 1.25, height: h), xRadius: 0.6, yRadius: 0.6))
            }
            path.windingRule = .evenOdd
            NSColor.black.setFill()
            path.fill()
            if dot {
                // Cleared around, so it reads apart from the card.
                let centre = NSRect(x: 12.6, y: 11.6, width: 5, height: 5)
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: centre.insetBy(dx: -1.2, dy: -1.2)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSBezierPath(ovalIn: centre).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = dot ? "Lagoon, update available" : "Lagoon"
        return image
    }
}
