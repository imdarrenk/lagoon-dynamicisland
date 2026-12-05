import Combine
import Foundation
import ServiceManagement

/// Registers the app as a login item through `SMAppService`. The system owns
/// the truth (the user can also flip it in System Settings › General ›
/// Login Items), so the status is read back rather than stored in defaults.
@MainActor
final class LaunchAtLogin: ObservableObject {
    static let shared = LaunchAtLogin()

    @Published private(set) var enabled = false
    /// Registered, but the user switched it off in Login Items.
    @Published private(set) var needsApproval = false

    private init() { refresh() }

    func refresh() {
        let status = SMAppService.mainApp.status
        enabled = status == .enabled
        needsApproval = status == .requiresApproval
    }

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
        } catch {
            islandLog.error("Launch at login: \(error.localizedDescription, privacy: .public)")
        }
        refresh()
    }

    func openLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
