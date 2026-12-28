import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowManager: IslandWindowManager?
    private var menuBar: MenuBarController?
    private var settings: SettingsWindowController?
    private var paneObserver: NSObjectProtocol?
    private var onboarding: OnboardingWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        LegacyMigration.run()
        let prefs = Preferences.shared
        let firstRun = !prefs.onboardingDone
        // The tour asks for Accessibility itself; don't also pop the
        // standalone explainer when the HUD starts.
        if firstRun { prefs.accessibilityPromptShown = true }

        let manager = IslandWindowManager()
        manager.start()
        windowManager = manager

        let onboarding = OnboardingWindowController(modules: manager.modules)
        self.onboarding = onboarding
        let settings = SettingsWindowController { [weak manager, weak onboarding] in
            SettingsView(modules: manager!.modules,
                         selectDisplay: { manager?.selectDisplay($0) },
                         openClipboardHistory: { manager?.openClipboardHistory() },
                         showOnboarding: { onboarding?.show() })
        }
        self.settings = settings
        menuBar = MenuBarController(windowManager: manager, openSettings: { settings.show() })
        // A tab asks for its pane ("Edit Script…" on the Teleprompter).
        paneObserver = NotificationCenter.default.addObserver(forName: .lagoonShowSettingsPane, object: nil,
                                                              queue: .main) { [weak settings] note in
            MainActor.assumeIsolated {
                if let raw = note.object as? String { SettingsPane.requested = SettingsPane(rawValue: raw) }
                settings?.show()
            }
        }

        Updates.shared.start()
        if firstRun { onboarding.show() }
    }

    /// Opening the app again from Finder or Spotlight shows Settings (the
    /// app has no Dock icon or main window).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings?.show()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        windowManager?.stop()
    }
}
