import Foundation

/// Lagoon used to be called Dynamic Lake, with its own bundle ID, settings
/// and data folder. On the first launch under the new name, this copies the
/// old settings across and moves the Shelf and agent data, once.
enum LegacyMigration {
    private static let oldDomain = "app.dynamiclake.DynamicLake"
    private static let oldFolder = "DynamicLake"
    private static let doneKey = "migratedFromDynamicLake"

    static func run() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }

        if let old = defaults.persistentDomain(forName: oldDomain), !old.isEmpty {
            for (key, value) in old where defaults.object(forKey: key) == nil && !key.hasPrefix("NSWindow Frame") {
                defaults.set(value, forKey: key)
            }
            // macOS asks for permissions again under the new bundle ID, so
            // the welcome tour runs once more to walk through them.
            defaults.set(false, forKey: "onboardingDone")
            defaults.set(false, forKey: "accessibilityPromptShown")
        }

        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let from = support.appendingPathComponent(oldFolder, isDirectory: true)
        let to = support.appendingPathComponent("Lagoon", isDirectory: true)
        if fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) {
            do { try fm.moveItem(at: from, to: to) }
            catch { islandLog.error("Moving old data: \(error.localizedDescription, privacy: .public)") }
        }

        defaults.set(true, forKey: doneKey)
    }
}
