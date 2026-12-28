import Carbon.HIToolbox
import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, nowPlaying, shelf, controls, calendar, agents, teleprompter, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .nowPlaying: "Now Playing"
        case .shelf: "Shelf & Clipboard"
        case .controls: "Volume & Battery"
        case .calendar: "Calendar & Downloads"
        case .agents: "Coding Agents"
        case .teleprompter: "Teleprompter"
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
        case .teleprompter: "text.alignleft"
        case .about: "info.circle.fill"
        }
    }

    var subtitle: String {
        switch self {
        case .general: "How the island opens, where it appears and how it sounds."
        case .nowPlaying: "Album art beside the notch and a full player when the island is open."
        case .shelf: "Hold files for later and keep everything you copy close at hand."
        case .controls: "Volume, brightness and battery, shown in the notch instead of the middle of the screen."
        case .calendar: "Today's events, meeting alerts and download progress."
        case .agents: "Follow Claude Code's progress beside the notch while it works."
        case .teleprompter: "Read a script just under the camera, so you keep eye contact on calls and recordings."
        case .about: ""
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
        case .teleprompter: .purple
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
            List(selection: selection.projectedValue) {
                SidebarHeader()
                Section {
                    row(.general)
                }
                Section("Activities") {
                    row(.nowPlaying)
                    row(.shelf)
                    row(.controls)
                    row(.calendar)
                    row(.agents)
                    row(.teleprompter)
                }
                Section {
                    row(.about)
                }
            }
            .navigationSplitViewColumnWidth(220)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            detail(selection.wrappedValue ?? .general)
                .navigationTitle((selection.wrappedValue ?? .general).title)
        }
        .frame(width: 740, height: 560)
        // "Edit Script…" in the island opens straight to its pane.
        .onAppear {
            if let p = SettingsPane.requested {
                selection.wrappedValue = p
                SettingsPane.requested = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .lagoonShowSettingsPane)) { note in
            if let raw = note.object as? String, let p = SettingsPane(rawValue: raw) {
                selection.wrappedValue = p
                SettingsPane.requested = nil
            }
        }
    }

    private func row(_ pane: SettingsPane) -> some View {
        Label {
            Text(pane.title)
        } icon: {
            PaneIcon(pane: pane, size: 20)
        }
        .tag(pane)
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
        case .teleprompter:
            TeleprompterPane(service: modules.teleprompter)
        case .about:
            AboutPane(showOnboarding: showOnboarding)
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
            PaneHeader(pane: .general)
            Section {
                Toggle("Open at Login", isOn: Binding(get: { login.enabled }, set: { login.set($0) }))
                if login.needsApproval {
                    LabeledContent("Turned off in Login Items") {
                        Button("Open Login Items…") { login.openLoginItems() }
                    }
                    .foregroundStyle(.secondary)
                }
            }

            UpdateSection()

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
                LabeledSlider(title: "Hover Delay",
                              detail: "How long the pointer rests on the notch before the island responds.",
                              value: $prefs.hoverDelay, range: 0...0.5,
                              format: { String(format: "%.2f s", $0) })
                LabeledSlider(title: "Peek Delay",
                              detail: "How long the pointer rests on a charging or device alert, or on Claude Code by itself, before showing more.",
                              value: $prefs.peekDelay, range: 0.1...2,
                              format: { String(format: "%.1f s", $0) })
                LabeledSlider(title: "Full View Duration",
                              detail: "With several activities running, how long the main one shows both sides before its details.",
                              value: $prefs.fullViewDuration, range: 0.2...3,
                              format: { String(format: "%.1f s", $0) })
                Toggle(isOn: $prefs.expandOnHover) {
                    Text("Expand on Hover")
                    Text("When off, click the notch to open the island.")
                }
                if prefs.expandOnHover {
                    LabeledSlider(title: "Open Delay",
                                  detail: "How long the pointer rests on the island before it opens fully.",
                                  value: $prefs.openDelay, range: 0.3...2.5,
                                  format: { String(format: "%.1f s", $0) })
                }
                LabeledSlider(title: "Collapse Delay",
                              detail: "How long the drop area stays after the pointer leaves it.",
                              value: $prefs.collapseDelay, range: 0.1...1.5,
                              format: { String(format: "%.2f s", $0) })
                Picker("Animation Speed", selection: $prefs.animationSpeed) {
                    Text("Relaxed").tag(0.8)
                    Text("Standard").tag(1.0)
                    Text("Snappy").tag(1.3)
                }
            } header: {
                Text("Behaviour")
            }

            Section {
                LabeledContent("Island Height") {
                    HStack(spacing: 10) {
                        Text(IslandController.heightLabel(CGFloat(prefs.islandHeight)))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText(value: prefs.islandHeight))
                            .animation(.snappy, value: prefs.islandHeight)
                        Button(prefs.tuningIslandHeight ? "Done" : "Adjust…") {
                            if !prefs.tuningIslandHeight { prefs.tuningMirrorSize = false }
                            prefs.tuningIslandHeight.toggle()
                        }
                        .keyboardShortcut(prefs.tuningIslandHeight ? .defaultAction : nil)
                    }
                }
                .onDisappear { prefs.tuningIslandHeight = false }
            } footer: {
                Text(prefs.tuningIslandHeight
                     ? "Drag the island’s bottom edge, or scroll on it with two fingers for half-point steps. It clicks into place at the notch’s own height."
                     : "Fit the closed island to your notch. Adjust shows it on the notch so you can line it up by eye.")
            }

            Section("Feel") {
                Toggle("Haptic Feedback", isOn: $prefs.hapticsEnabled)
                Toggle("Show Lock on Lock Screen", isOn: $prefs.unlockAnimation)
                LabeledContent("Mirror Size") {
                    HStack(spacing: 10) {
                        Text(IslandController.mirrorLabel(CGFloat(prefs.mirrorSize)))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText(value: prefs.mirrorSize))
                            .animation(.snappy, value: prefs.mirrorSize)
                        Button(prefs.tuningMirrorSize ? "Done" : "Adjust…") {
                            if !prefs.tuningMirrorSize { prefs.tuningIslandHeight = false }
                            prefs.tuningMirrorSize.toggle()
                        }
                        .keyboardShortcut(prefs.tuningMirrorSize ? .defaultAction : nil)
                    }
                }
                .onDisappear { prefs.tuningMirrorSize = false }
                Toggle("Lock & Unlock Sounds", isOn: $prefs.lockSound)
                Picker("Lock Sound", selection: $prefs.lockSoundStyle) {
                    ForEach(LockSound.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .disabled(!prefs.lockSound)
                // Hear each one as it is picked.
                .onChange(of: prefs.lockSoundStyle) { _, new in LockSound(rawValue: new)?.play(locking: true) }
                Picker("Unlock Sound", selection: $prefs.unlockSoundStyle) {
                    ForEach(LockSound.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .disabled(!prefs.lockSound)
                .onChange(of: prefs.unlockSoundStyle) { _, new in LockSound(rawValue: new)?.play(locking: false) }
            }

            Section {
                Toggle("Show in Menu Bar", isOn: $prefs.showMenuBarIcon)
            } footer: {
                Text(prefs.showMenuBarIcon
                     ? "Settings, Clipboard History and Quit are in the menu bar icon."
                     : "Open Lagoon again from Spotlight or the Applications folder to get back to Settings. Right-click the island for the same menu.")
            }
        }
        .formStyle(.grouped)
    }
}

/// The installed version, what the last check found, and the button for it.
private struct UpdateSection: View {
    @ObservedObject private var updates = Updates.shared
    @ObservedObject private var prefs = Preferences.shared

    var body: some View {
        Section("Software Update") {
            LabeledContent {
                HStack(spacing: 10) {
                    if updates.busy { ProgressView().controlSize(.small) }
                    if updates.available != nil {
                        Button("Update and Relaunch") { Task { await updates.install() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(updates.busy)
                    } else {
                        Button("Check Now") { Task { await updates.check() } }
                            .disabled(updates.busy)
                    }
                }
            } label: {
                Text(title)
                Text(detail)
                if let release = updates.available {
                    Link("What’s New", destination: release.page)
                        .font(.system(size: 11))
                } else if case .failed = updates.status {
                    Link("Open GitHub", destination: Updates.releasesPage)
                        .font(.system(size: 11))
                }
            }
            Toggle(isOn: $prefs.checkForUpdates) {
                Text("Check for Updates Automatically")
                Text("Once a day, from Lagoon’s releases on GitHub. Nothing is installed until you choose to.")
            }
        }
    }

    private var title: String {
        if let release = updates.available { return "Lagoon \(release.version) Is Available" }
        return "Lagoon \(Updates.currentVersion)"
    }

    private var detail: String {
        switch updates.status {
        case .checking: return "Checking for updates…"
        case .installing: return "Downloading and installing…"
        case .failed(let reason): return reason
        case .upToDate: return "Lagoon is up to date."
        case .idle: return updates.available == nil ? "Installed on this Mac." : "You have \(Updates.currentVersion)."
        }
    }
}

private struct NowPlayingPane: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject var service: NowPlayingService

    var body: some View {
        Form {
            PaneHeader(pane: .nowPlaying)
            Section {
                Toggle("Show Now Playing", isOn: Binding(get: { prefs.nowPlayingEnabled }, set: { on in
                    prefs.nowPlayingEnabled = on
                    on ? service.start() : service.stop()
                }))
                if prefs.nowPlayingEnabled && !service.backendName.isEmpty {
                    LabeledContent("Source", value: service.backendName)
                }
                Toggle("Hide While the Music App Is Open", isOn: $prefs.nowPlayingHideInApp)
                    .disabled(!prefs.nowPlayingEnabled)
            } footer: {
                Text("Music, Spotify and audio from browsers show in the wings, with the full player when the island is open. When the app that’s playing is in front, the island steps aside until you switch away. Browsers are left out, as you may be on another tab.")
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
            SpotifySection(account: SpotifyAccount.shared)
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

/// Linking a Spotify account so Save knows what's in Liked Songs.
private struct SpotifySection: View {
    @ObservedObject var account: SpotifyAccount
    private let copied = State(initialValue: false)

    var body: some View {
        Section {
            if account.isConnected {
                LabeledContent("Spotify Account") {
                    HStack(spacing: 8) {
                        StatusDot(ok: true)
                        Text("Connected").foregroundStyle(.secondary)
                        Button("Disconnect") { account.disconnect() }
                    }
                }
                if !account.canControlPlayback {
                    LabeledContent {
                        Button("Reconnect") { account.connect() }
                    } label: {
                        Text("Repeat One")
                        Text("Connect again to let Lagoon set Repeat One in Spotify.")
                    }
                }
            } else {
                SetupStep(1, "Open the Spotify Dashboard",
                          detail: "Log in with your Spotify account. Creating an app needs Premium.") {
                    Button("Open") { NSWorkspace.shared.open(SpotifyAccount.dashboardURL) }
                }
                SetupStep(2, "Create an app",
                          detail: "Choose Create app. Any name and description will do. Under APIs used, tick Web API, then agree to the terms.")
                SetupStep(3, "Add this redirect URI",
                          detail: "Paste it into Redirect URIs, choose Add, then Save.") {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(SpotifyAccount.redirectURI, forType: .string)
                        copied.wrappedValue = true
                    } label: {
                        Label(copied.wrappedValue ? "Copied" : "Copy", systemImage: copied.wrappedValue ? "checkmark" : "doc.on.doc")
                    }
                }
                Text(SpotifyAccount.redirectURI)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.leading, 30)
                SetupStep(4, "Paste the Client ID",
                          detail: "Open your app's Settings in the dashboard and copy the Client ID.")
                TextField("Client ID", text: $account.clientID, prompt: Text("Paste your Client ID"))
                    .disabled(account.isConnecting)
                SetupStep(5, "Connect",
                          detail: "Spotify opens in your browser. Choose Agree to let Lagoon see and change your Liked Songs.") {
                    if account.isConnecting {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Button("Cancel") { account.cancelSignIn() }
                        }
                    } else {
                        Button("Connect…") { account.connect() }
                            .disabled(account.clientID.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            if let error = account.error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        } header: {
            Text("Spotify")
        } footer: {
            if account.isConnected {
                Text("The Save button shows which songs are in your Liked Songs and saves them without bringing Spotify forward. Repeat One works with Spotify Premium.")
            } else {
                Text("Connect Spotify to swap AirPlay for a Save button that adds songs to Liked Songs and shows which are already there. Spotify asks each person to use their own developer app, so it takes a few minutes to set up once. Lagoon keeps the sign-in in a private file on this Mac and only asks for access to your library and playback.")
            }
        }
    }
}

/// One numbered step of a setup guide, with an optional action on the right.
private struct SetupStep<Accessory: View>: View {
    let number: Int
    let title: String
    let detail: String
    let accessory: Accessory

    init(_ number: Int, _ title: String, detail: String,
         @ViewBuilder accessory: () -> Accessory = { EmptyView() }) {
        self.number = number
        self.title = title
        self.detail = detail
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.accentColor))
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            accessory
        }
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
            PaneHeader(pane: .shelf)
            Section {
                Toggle("Drop Files on the Notch", isOn: $prefs.shelfDropEnabled)
            } footer: {
                Text("Drag files to the notch to AirDrop them, share them, convert them or add them to your Shelf. Converted files go on the Shelf, and the originals aren’t changed. The Shelf keeps its own copies, so you can eject the disk they came from.")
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
            PaneHeader(pane: .controls)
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
                Text("Shows volume, display brightness and keyboard brightness in the notch instead of the system overlay. Hold Option while pressing a key to use the system overlay. Lagoon only detects these keys, never what you type.")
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
            PaneHeader(pane: .calendar)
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
            PaneHeader(pane: .agents)
            Section {
                Toggle("Show Agent Status", isOn: $prefs.agentsEnabled)
                Toggle("Hide While Claude Is Open", isOn: $prefs.agentsHideInClaude)
                    .disabled(!prefs.agentsEnabled)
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
            } footer: {
                Text("Shows Claude Code's progress beside the notch while it works. Hover to see each step. A card appears when it needs you or finishes. While the Claude app is in front, the island steps aside and comes back when you switch to another app. Connecting adds a hook to ~/.claude/settings.json and keeps a backup; disconnecting removes only that hook.")
            }

            PlanUsageSection(usage: agents.usage)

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

/// Plan usage in the Claude tab, read from Claude Code's status line.
private struct PlanUsageSection: View {
    @ObservedObject var usage: ClaudeUsageService

    var body: some View {
        Section {
            LabeledContent("Plan Usage") {
                if usage.linked {
                    HStack(spacing: 8) {
                        StatusDot(ok: true)
                        Text("On").foregroundStyle(.secondary)
                        Button("Turn Off") { usage.unlink() }
                    }
                } else {
                    Button("Turn On…") { usage.link() }
                }
            }
            if let error = usage.linkError {
                Text(error).font(.callout).foregroundStyle(.red)
            }
        } footer: {
            Text("Shows how much of your 5-hour session and weekly Claude limits you've used, at the bottom of the Claude tab. Lagoon estimates it from the sessions Claude Code saves on your Mac, including those in the Claude app, and marks estimates with ≈. Exact figures come from Claude Code in Terminal, and each one makes later estimates more accurate. Until Lagoon has one, it shows tokens instead of a percentage. Turning it on sets a status line in ~/.claude/settings.json that saves the usage for Lagoon and then runs any status line you already had, so Terminal looks the same. Turning it off puts yours back.")
        }
    }
}

private struct AboutPane: View {
    let showOnboarding: () -> Void

    var body: some View {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        ZStack {
            // A wash of the icon's midnight colours behind the icon.
            Circle()
                .fill(Midnight.indigo.opacity(0.35))
                .frame(width: 320, height: 240)
                .blur(radius: 90)
                .offset(y: -60)
            VStack(spacing: 12) {
                Spacer()
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 128, height: 128)
                    .shadow(color: Midnight.indigo.opacity(0.45), radius: 24, y: 10)
                Text("Lagoon")
                    .font(.system(size: 26, weight: .bold))
                    .tracking(-0.4)
                    .padding(.top, 4)
                Text("Version \(version) (\(build))")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text("Music, files, controls and your day, right in the notch.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
                HStack(spacing: 10) {
                    Button("Show Welcome Tour…", action: showOnboarding)
                        .buttonStyle(.glassProminent)
                        .tint(Midnight.indigo)
                    Button("Quit Lagoon") { NSApp.terminate(nil) }
                        .buttonStyle(.glass)
                }
                .controlSize(.large)
                .padding(.top, 14)
                Spacer()
                Text("Made for the Mac.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.bottom, 18)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The pane's icon as a coloured tile, like System Settings.
private struct PaneIcon: View {
    let pane: SettingsPane
    let size: CGFloat

    var body: some View {
        Image(systemName: pane.symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(pane.tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
            .shadow(color: .black.opacity(size > 30 ? 0.15 : 0), radius: 3, y: 1)
    }
}

/// Large icon, title and a line about the pane, at the top of its form.
private struct PaneHeader: View {
    let pane: SettingsPane

    var body: some View {
        Section {
            VStack(spacing: 8) {
                PaneIcon(pane: pane, size: 52)
                Text(pane.title)
                    .font(.system(size: 17, weight: .bold))
                Text(pane.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }
}

/// App icon and name at the top of the sidebar.
private struct SidebarHeader: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("Lagoon").font(.system(size: 13, weight: .semibold))
                Text("Settings").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .selectionDisabled()
    }
}

// MARK: - Bits

private struct StatusDot: View {
    let ok: Bool
    var body: some View {
        Circle().fill(ok ? Color.green : Color.orange).frame(width: 8, height: 8)
    }
}

private struct TeleprompterPane: View {
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject var service: TeleprompterService

    var body: some View {
        Form {
            PaneHeader(pane: .teleprompter)
            Section {
                Toggle("Show Teleprompter", isOn: $prefs.teleprompterEnabled)
            } footer: {
                Text("Adds a Teleprompter tab to the island. While it plays, the island stays open when you move the pointer away or click in another app. Pause it to let the island close.")
            }

            Section {
                TextEditor(text: $prefs.teleprompterScript)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 150)
                    .labelsHidden()
                HStack {
                    let words = TeleprompterService.wordCount(prefs.teleprompterScript)
                    Text(summary(words: words))
                        .font(.callout)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Paste") { service.paste() }
                    Button("Clear") { prefs.teleprompterScript = "" }
                        .disabled(prefs.teleprompterScript.isEmpty)
                }
            } header: {
                Text("Script")
            } footer: {
                Text("Markdown works: # for headings, **bold**, *italic*, - for lists and > to dim a line, for stage directions. Changing the script starts it again from the top.")
            }

            Section {
                LabeledSlider(title: "Speed", detail: "Words per minute. Most people speak at 130 to 160.",
                              value: Binding(get: { prefs.teleprompterSpeed },
                                             set: { prefs.teleprompterSpeed = ($0 / 5).rounded() * 5 }),
                              range: Preferences.teleprompterSpeeds,
                              format: { "\(Int($0))" })
                LabeledSlider(title: "Text Size",
                              value: Binding(get: { prefs.teleprompterTextSize },
                                             set: { prefs.teleprompterTextSize = $0.rounded() }),
                              range: 16...36,
                              format: { "\(Int($0)) pt" })
                Toggle("Count Down Before Starting", isOn: $prefs.teleprompterCountdown)
            } footer: {
                Text("Drag the script in the island to go back or skip ahead, or double-click it to play and pause. The tortoise and hare buttons change the speed as you read.")
            }
        }
        .formStyle(.grouped)
    }

    private func summary(words: Int) -> String {
        guard words > 0 else { return "No script yet" }
        let seconds = Int((Double(words) / prefs.teleprompterSpeed * 60).rounded())
        let time = seconds >= 60 ? "\(seconds / 60) min \(seconds % 60) s" : "\(seconds) s"
        return "\(words) \(words == 1 ? "word" : "words") · about \(time) at this speed"
    }
}

private struct LabeledSlider: View {
    let title: String
    /// What it does, under the title.
    var detail: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: (Double) -> String
    /// Called as the slider is grabbed (true) and let go (false).
    var onEditing: ((Bool) -> Void)? = nil

    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                Slider(value: $value, in: range, onEditingChanged: { onEditing?($0) }).frame(width: 180)
                Text(format(value))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .trailing)
            }
        } label: {
            Text(title)
            if let detail { Text(detail) }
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
extension SettingsPane {
    /// The pane to open on, when Settings is opened from elsewhere.
    @MainActor static var requested: SettingsPane?
}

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
            w.setFrameAutosaveName("LagoonSettings")
            w.title = "Lagoon"
            w.delegate = self
            window = w
        }
        LaunchAtLogin.shared.refresh()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
