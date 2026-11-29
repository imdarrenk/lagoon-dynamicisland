import Carbon.HIToolbox
import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, nowPlaying, shelf, controls, calendar, agents, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .nowPlaying: "Now Playing"
        case .shelf: "Shelf & Clipboard"
        case .controls: "Volume & Battery"
        case .calendar: "Calendar & Downloads"
        case .agents: "Coding Agents"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .nowPlaying: "music.note"
        case .shelf: "tray.full.fill"
        case .controls: "speaker.wave.2.fill"
        case .calendar: "calendar"
        case .agents: "asterisk"
        case .about: "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .nowPlaying: .pink
        case .shelf: .blue
        case .controls: .green
        case .calendar: .red
        case .agents: .orange
        case .about: .indigo
        }
    }
}

/// System Settings–style window: a sidebar of panes, each a grouped form
/// bound straight to `Preferences` (every change applies immediately).
struct SettingsView: View {
    let modules: ModuleHub
    let selectDisplay: (UInt32) -> Void
    let openClipboardHistory: () -> Void
    let showOnboarding: () -> Void

    /// `@State` is a macro, unavailable with the Command Line Tools.
    private let selection = State<SettingsPane?>(initialValue: .general)

    var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: selection.projectedValue) { pane in
                Label {
                    Text(pane.title)
                } icon: {
                    Image(systemName: pane.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(pane.tint.gradient, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .tag(pane)
            }
            .navigationSplitViewColumnWidth(210)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail(selection.wrappedValue ?? .general)
                .navigationTitle((selection.wrappedValue ?? .general).title)
        }
        .frame(width: 700, height: 500)
    }

    @ViewBuilder
    private func detail(_ pane: SettingsPane) -> some View {
        switch pane {
        case .general:
            GeneralPane(selectDisplay: selectDisplay, showOnboarding: showOnboarding)
        case .nowPlaying:
            NowPlayingPane(service: modules.nowPlaying)
        case .shelf:
            ShelfPane(shelf: modules.shelf, openHistory: openClipboardHistory)
        case .controls:
            ControlsPane(hud: modules.hud, hasBattery: modules.battery.hasBattery)
        case .calendar:
            CalendarPane(calendar: modules.calendar)
        case .agents:
            AgentsPane(agents: modules.agents)
        case .about:
            AboutPane()
        }
    }
}

// MARK: - Panes

private struct GeneralPane: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var login = LaunchAtLogin.shared
    let selectDisplay: (UInt32) -> Void
    let showOnboarding: () -> Void

    var body: some View {
        Form {
            Section {
                Toggle("Open at Login", isOn: Binding(get: { login.enabled }, set: { login.set($0) }))
                if login.needsApproval {
                    LabeledContent("Turned off in Login Items") {
                        Button("Open Login Items…") { login.openLoginItems() }
                    }
                    .foregroundStyle(.secondary)
                }
            }

            Section("Display") {
                Picker("Show Island On", selection: Binding(get: { prefs.displayID },
                                                            set: { selectDisplay($0) })) {
                    Text("Automatic").tag(UInt32(0))
                    ForEach(NSScreen.screens, id: \.displayID) { screen in
                        Text(screen.displayName + (screen.hasNotch ? " (notch)" : "")).tag(screen.displayID)
                    }
                }
            }

            Section {
                LabeledSlider(title: "Hover Delay", value: $prefs.hoverDelay, range: 0...0.5,
                              format: { String(format: "%.2f s", $0) })
                LabeledSlider(title: "Peek Delay", value: $prefs.peekDelay, range: 0.1...2,
                              format: { String(format: "%.1f s", $0) })
                Toggle("Expand on Hover", isOn: $prefs.expandOnHover)
                if prefs.expandOnHover {
                    LabeledSlider(title: "Open Delay", value: $prefs.openDelay, range: 0.3...2.5,
                                  format: { String(format: "%.1f s", $0) })
                }
                LabeledSlider(title: "Collapse Delay", value: $prefs.collapseDelay, range: 0.1...1.5,
                              format: { String(format: "%.2f s", $0) })
                Picker("Animation Speed", selection: $prefs.animationSpeed) {
                    Text("Relaxed").tag(0.8)
                    Text("Standard").tag(1.0)
                    Text("Snappy").tag(1.3)
                }
            } header: {
                Text("Behaviour")
            } footer: {
                Text("Hover Delay sets how long the pointer rests on the notch before the island responds. Peek Delay sets how long it rests on an activity before showing details. With Expand on Hover off, click the notch to open the island.")
            }

            Section("Feel") {
                Toggle("Haptic Feedback", isOn: $prefs.hapticsEnabled)
                Toggle("Show Lock on Lock Screen", isOn: $prefs.unlockAnimation)
                LabeledSlider(title: "Mirror Size", value: $prefs.mirrorSize, range: 0.7...1.3,
                              format: { "\(Int(($0 * 100).rounded()))%" })
                Toggle("Lock & Unlock Sounds", isOn: $prefs.lockSound)
            }

            Section {
                Toggle("Show in Menu Bar", isOn: $prefs.showMenuBarIcon)
            } footer: {
                Text(prefs.showMenuBarIcon
                     ? "Settings, Clipboard History and Quit are in the menu bar icon."
                     : "Open Dynamic Lake again from Spotlight or the Applications folder to get back to Settings. Right-click the island for the same menu.")
            }

            Section {
                LabeledContent("Welcome Tour") {
                    Button("Show Again…", action: showOnboarding)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct NowPlayingPane: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject var service: NowPlayingService

    var body: some View {
        Form {
            Section {
                Toggle("Show Now Playing", isOn: Binding(get: { prefs.nowPlayingEnabled }, set: { on in
                    prefs.nowPlayingEnabled = on
                    on ? service.start() : service.stop()
                }))
                if prefs.nowPlayingEnabled && !service.backendName.isEmpty {
                    LabeledContent("Source", value: service.backendName)
                }
            } footer: {
                Text("Music, Spotify and audio from browsers show in the wings, with the full player when the island is open.")
            }
            Section {
                Picker("Keep Paused Track For", selection: $prefs.pausedLinger) {
                    Text("5 seconds").tag(5.0)
                    Text("20 seconds").tag(20.0)
                    Text("1 minute").tag(60.0)
                    Text("5 minutes").tag(300.0)
                }
                .disabled(!prefs.nowPlayingEnabled)
            } footer: {
                Text("How long a paused track stays beside the notch before the island hides it.")
            }
            if !prefs.mutedPlayers.isEmpty {
                Section {
                    ForEach(prefs.mutedPlayers, id: \.self) { id in
                        HStack {
                            AppRow(bundleID: id)
                            Spacer()
                            Button("Show Again") {
                                prefs.mutedPlayers.removeAll { $0 == id }
                                service.applyMutedPlayers()
                            }
                        }
                    }
                } header: {
                    Text("Hidden Players")
                } footer: {
                    Text("Audio from these apps won't appear in the island. To add an app, Control-click the island while it's playing.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct ShelfPane: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject var shelf: ShelfStore
    let openHistory: () -> Void
    /// Selected row in the excluded-apps list.
    private let selectedApp = State<String?>(initialValue: nil)

    var body: some View {
        Form {
            Section {
                Toggle("Drop Files on the Notch", isOn: $prefs.shelfDropEnabled)
            } footer: {
                Text("Drag files to the notch to AirDrop them, share them or add them to your Shelf.")
            }

            Section {
                Toggle("Clipboard History", isOn: $prefs.clipboardHistoryEnabled)
                Picker("Remember", selection: $prefs.clipboardHistoryLimit) {
                    ForEach([25, 50, 100, 200], id: \.self) { Text("\($0) items").tag($0) }
                }
                .disabled(!prefs.clipboardHistoryEnabled)
                Picker("Keep Unpinned Items", selection: $prefs.shelfRetentionDays) {
                    Text("1 day").tag(1)
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("Forever").tag(0)
                }
                LabeledContent("Shortcut") {
                    ShortcutRecorder(stored: $prefs.clipboardHotKey)
                }
                HStack {
                    Button("Open Clipboard History", action: openHistory)
                    Spacer()
                    Button("Clear History…", role: .destructive, action: confirmClear)
                }
            } header: {
                Text("Clipboard")
            }

            Section {
                List(selection: selectedApp.projectedValue) {
                    ForEach(prefs.clipboardExcludedApps, id: \.self) { id in
                        AppRow(bundleID: id).tag(id)
                    }
                }
                .frame(minHeight: 110)
                HStack(spacing: 0) {
                    Button { addExcludedApp() } label: { Image(systemName: "plus").frame(width: 22, height: 18) }
                    Divider().frame(height: 16)
                    Button { removeExcludedApp() } label: { Image(systemName: "minus").frame(width: 22, height: 18) }
                        .disabled(selectedApp.wrappedValue == nil)
                }
                .buttonStyle(.borderless)
            } header: {
                Text("Never Record From")
            } footer: {
                Text("Items you copy in these apps aren't saved. Password managers are included by default.")
            }
        }
        .formStyle(.grouped)
    }

    private func confirmClear() {
        let alert = NSAlert()
        alert.messageText = "Clear Clipboard History?"
        alert.informativeText = "Pinned items won't be cleared. You can't undo this action."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if alert.runModal() == .alertFirstButtonReturn { shelf.clear(.clipboard) }
    }

    private func addExcludedApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Exclude"
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        prefs.clipboardExcludedApps += ids.filter { !prefs.clipboardExcludedApps.contains($0) }
    }

    private func removeExcludedApp() {
        guard let id = selectedApp.wrappedValue else { return }
        prefs.clipboardExcludedApps.removeAll { $0 == id }
        selectedApp.wrappedValue = nil
    }
}

/// An app by bundle ID: its icon and name when installed, else the raw ID.
/// Click to record a new shortcut (Esc cancels); the × removes it.
private struct ShortcutRecorder: View {
    @Binding var stored: String
    private let recording = State(initialValue: false)
    private let monitor = State<Any?>(initialValue: nil)

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggle) {
                Text(title)
                    .monospacedDigit()
                    .foregroundStyle(recording.wrappedValue || shortcut == nil ? .secondary : .primary)
                    .frame(minWidth: 110)
            }
            if shortcut != nil, !recording.wrappedValue {
                Button {
                    stored = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove Shortcut")
            } else if shortcut == nil, !recording.wrappedValue {
                Button {
                    stored = Shortcut.clipboardDefault.stored
                } label: {
                    Image(systemName: "arrow.counterclockwise").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Restore \(Shortcut.clipboardDefault.label)")
            }
        }
        .onDisappear(perform: stop)
    }

    private var shortcut: Shortcut? { Shortcut(stored: stored) }

    private var title: String {
        if recording.wrappedValue { return "Type Shortcut…" }
        return shortcut?.label ?? "None"
    }

    private func toggle() { recording.wrappedValue ? stop() : start() }

    private func start() {
        recording.wrappedValue = true
        NotificationCenter.default.post(name: Shortcut.recordingNotification, object: true)
        monitor.wrappedValue = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stop()
                return nil
            }
            guard let new = Shortcut(event: event) else {
                NSSound.beep()
                return nil
            }
            stored = new.stored
            stop()
            return nil
        }
    }

    private func stop() {
        guard recording.wrappedValue else { return }
        if let m = monitor.wrappedValue { NSEvent.removeMonitor(m) }
        monitor.wrappedValue = nil
        recording.wrappedValue = false
        NotificationCenter.default.post(name: Shortcut.recordingNotification, object: false)
    }
}

private struct AppRow: View {
    let bundleID: String

    var body: some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        HStack(spacing: 8) {
            if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().frame(width: 18, height: 18)
                Text(FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
            } else {
                Image(systemName: "app.dashed").frame(width: 18, height: 18)
                    .foregroundStyle(.secondary)
                Text(bundleID).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ControlsPane: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject var hud: HUDService
    let hasBattery: Bool

    var body: some View {
        Form {
            Section {
                Toggle("Volume & Brightness in the Notch", isOn: $prefs.hudEnabled)
                if prefs.hudEnabled {
                    LabeledContent("Accessibility") {
                        if hud.needsPermission {
                            HStack(spacing: 8) {
                                StatusDot(ok: false)
                                Text("Not Allowed").foregroundStyle(.secondary)
                                Button("Allow…") { hud.requestPermission() }
                            }
                        } else {
                            HStack(spacing: 6) {
                                StatusDot(ok: true)
                                Text("Allowed").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("Controls")
            } footer: {
                Text("Shows volume, display brightness and keyboard brightness in the notch instead of the system overlay. Hold Option while pressing a key to use the system overlay. Dynamic Lake only detects these keys, never what you type.")
            }

            if hasBattery {
                Section("Battery") {
                    Toggle("Charging & Low Battery Alerts", isOn: $prefs.batteryAlertsEnabled)
                    Toggle("Show Battery Percentage", isOn: $prefs.batteryPercentWing)
                }
            }

            Section {
                Toggle("AirPods & Bluetooth Devices", isOn: $prefs.bluetoothEnabled)
                Toggle("Low Battery Warnings", isOn: $prefs.deviceLowBattery)
                    .disabled(!prefs.bluetoothEnabled)
                if prefs.bluetoothEnabled && prefs.deviceLowBattery {
                    Picker("Warn At", selection: $prefs.deviceLowBatteryLevel) {
                        ForEach([10, 15, 20, 25, 30], id: \.self) { Text("\($0)%").tag($0) }
                    }
                }
            } header: {
                Text("Devices")
            } footer: {
                Text("Shows headphones and other devices as they connect, with their battery level. You're warned at the level you choose, and again at half that level.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct CalendarPane: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject var calendar: CalendarService

    var body: some View {
        Form {
            Section {
                Toggle("Calendar Tab", isOn: $prefs.calendarEnabled)
                Toggle("Heads-Up Before Meetings", isOn: $prefs.calendarHeadsUp)
                    .disabled(!prefs.calendarEnabled)
                if prefs.calendarEnabled && prefs.calendarHeadsUp {
                    Picker("Show Heads-Up", selection: $prefs.meetingLeadMinutes) {
                        ForEach([1, 2, 5, 10, 15, 30], id: \.self) { Text("\($0) \($0 == 1 ? "minute" : "minutes") before").tag($0) }
                    }
                }
                if prefs.calendarEnabled {
                    LabeledContent("Calendar Access") {
                        switch calendar.access {
                        case .granted:
                            HStack(spacing: 6) { StatusDot(ok: true); Text("Allowed").foregroundStyle(.secondary) }
                        case .denied:
                            HStack(spacing: 8) {
                                StatusDot(ok: false)
                                Text("Not Allowed").foregroundStyle(.secondary)
                                Button("Open Privacy Settings…") { calendar.openPrivacySettings() }
                            }
                        case .unknown:
                            Button("Allow…") { calendar.requestAccessIfNeeded() }
                        }
                    }
                }
            } header: {
                Text("Calendar")
            } footer: {
                Text("Shows today's events in the island, with a heads-up before each meeting starts.")
            }

            Section {
                Toggle("Download Progress", isOn: $prefs.downloadsEnabled)
            } header: {
                Text("Downloads")
            } footer: {
                Text("Shows the progress of files downloading to your Downloads folder.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct AgentsPane: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject var agents: AgentService

    var body: some View {
        Form {
            Section {
                Toggle("Show Agent Status", isOn: $prefs.agentsEnabled)
                LabeledContent("Claude Code") {
                    if agents.connected {
                        HStack(spacing: 8) {
                            StatusDot(ok: true)
                            Text("Connected").foregroundStyle(.secondary)
                            Button("Disconnect") { agents.disconnect() }
                        }
                    } else {
                        Button("Connect…") { agents.connect() }
                    }
                }
                if let error = agents.connectError {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            } header: {
                Text("Coding Agents")
            } footer: {
                Text("Shows Claude Code's progress beside the notch while it works. Hover to see each step. A card appears when it needs you or finishes. Connecting adds a hook to ~/.claude/settings.json and keeps a backup; disconnecting removes only that hook.")
            }

            Section {
                Toggle("Keep Working with the Lid Closed", isOn: $prefs.lidKeepAwake)
                Picker("Lid Closed Sound", selection: $prefs.lidChime) {
                    ForEach(LidChime.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .disabled(!prefs.lidKeepAwake)
                // Hear each one as it is picked.
                .onChange(of: prefs.lidChime) { _, new in LidChime(rawValue: new)?.play() }
            } footer: {
                Text("While Claude Code is working, your Mac stays awake with the lid closed so the task can finish. Your Mac sleeps about 20 seconds after Claude Code stops, or when the battery drops below 10%. If no display is connected, a sound plays when you close the lid, quietly if your Mac is muted. Don't put your Mac in a bag while it's working; it can get hot.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct AboutPane: View {
    var body: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        VStack(spacing: 14) {
            Spacer()
            MiniIsland(width: 150)
            Text("Dynamic Lake")
                .font(.system(size: 22, weight: .bold))
            Text("Version \(version) (\(build))")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Text("Music, files, controls and your day,\nright in the notch.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
            Button("Quit Dynamic Lake") { NSApp.terminate(nil) }
                .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Bits

private struct StatusDot: View {
    let ok: Bool
    var body: some View {
        Circle().fill(ok ? Color.green : Color.orange).frame(width: 8, height: 8)
    }
}

private struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: $value, in: range).frame(width: 180)
                Text(format(value))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .trailing)
            }
        }
    }
}

/// The island in miniature (onboarding and About): a black notch shape with
/// a soft sheen, optionally showing something in its wings.
struct MiniIsland<Content: View>: View {
    var width: CGFloat
    var content: Content

    init(width: CGFloat, @ViewBuilder content: () -> Content) {
        self.width = width
        self.content = content()
    }

    var body: some View {
        let height = width * 0.24
        ZStack {
            UnevenRoundedRectangle(bottomLeadingRadius: height * 0.5, bottomTrailingRadius: height * 0.5,
                                   style: .continuous)
                .fill(Color.black)
                .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
            content
                .foregroundStyle(.white)
                .padding(.horizontal, height * 0.45)
        }
        .frame(width: width, height: height)
    }
}

extension MiniIsland where Content == EmptyView {
    init(width: CGFloat) { self.init(width: width) { EmptyView() } }
}

// MARK: - Window

/// Hosts the Settings view in a real app window: while it's open the app
/// shows in the Dock and app switcher (with its icon), and goes back to
/// living only in the notch when it closes.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let makeView: () -> SettingsView

    init(makeView: @escaping () -> SettingsView) { self.makeView = makeView }

    func windowWillClose(_ notification: Notification) {
        // On the next turn, so the window is gone before the Dock icon.
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }

    func show() {
        if window == nil {
            let host = NSHostingController(rootView: makeView())
            host.sceneBridgingOptions = [.toolbars, .title]
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.toolbarStyle = .unified
            w.isReleasedWhenClosed = false
            w.center()
            w.setFrameAutosaveName("DynamicLakeSettings")
            w.title = "Dynamic Lake"
            w.delegate = self
            window = w
        }
        LaunchAtLogin.shared.refresh()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
