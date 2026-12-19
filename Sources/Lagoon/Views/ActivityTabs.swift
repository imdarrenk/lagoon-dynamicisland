import AppKit
import SwiftUI

// The battery, Bluetooth and download tabs: in the tab bar while their
// activity runs. The main row is a button that does the obvious thing
// (Low Power Mode, connect / disconnect, open the file); the row below has
// the rest.

// MARK: - Shared pieces

/// The 44pt main row, pressable as a whole.
private struct ActionRow<Leading: View, Trailing: View>: View {
    let title: String
    let subtitle: String
    var subtitleTint: Color = .white.opacity(0.6)
    let help: String
    let action: () -> Void
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 12) {
                leading.frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentTransition(.opacity)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(subtitleTint)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: 8)
                trailing.fixedSize().layoutPriority(1)
            }
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle())
        .help(help)
        .accessibilityHint(help)
    }
}

private struct PillButton: View {
    let title: String
    let symbol: String
    var tint: Color = .white
    var filled = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(filled ? .black : tint)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(Capsule().fill(filled ? AnyShapeStyle(tint) : AnyShapeStyle(.white.opacity(0.12))))
                .contentTransition(.opacity)
        }
        .buttonStyle(IslandButtonStyle())
    }
}

private func openSettings(_ pane: String) {
    if let url = URL(string: "x-apple.systempreferences:\(pane)") {
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Battery

struct BatteryTabView: View {
    @ObservedObject var battery: BatteryService

    var body: some View {
        let info = battery.info
        let low = info.percent <= 20 && !info.isPluggedIn && !info.lowPowerMode
        let lpm = info.lowPowerMode
        VStack(alignment: .leading, spacing: 14) {
            ActionRow(title: title, subtitle: subtitle,
                      help: lpm ? "Turn Off Low Power Mode" : "Turn On Low Power Mode",
                      action: toggle) {
                BatteryGlyph(fraction: info.fraction, tint: low ? .red : info.tint,
                             bolt: info.isPluggedIn, width: 40, trigger: battery.eventSerial)
            } trailing: {
                Text("\(info.percent)%")
                    .font(.system(size: 24, weight: .semibold).monospacedDigit())
                    .foregroundStyle(low ? .red : info.tint)
                    .contentTransition(.numericText(value: Double(info.percent)))
            }
            HStack(spacing: 8) {
                PillButton(title: lpm ? "Low Power Mode On" : "Low Power Mode",
                           symbol: lpm ? "leaf.fill" : "leaf",
                           tint: .yellow, filled: lpm, action: toggle)
                    .opacity(battery.switchingLowPower ? 0.5 : 1)
                PillButton(title: "Battery Settings…", symbol: "gearshape") {
                    openSettings("com.apple.Battery-Settings.extension")
                }
                Spacer(minLength: 0)
            }
        }
        .animation(Motion.small, value: info.percent)
        .animation(Motion.small, value: lpm)
    }

    private func toggle() { battery.setLowPowerMode(!battery.info.lowPowerMode) }

    private var title: String {
        let info = battery.info
        if info.isCharged || (info.isPluggedIn && info.percent >= 100) { return "Fully Charged" }
        if info.isCharging { return "Charging" }
        if info.isPluggedIn { return "Not Charging" }
        return info.percent <= 20 ? "Battery Low" : "On Battery"
    }

    private var subtitle: String {
        let info = battery.info
        if info.lowPowerMode { return "Low Power Mode is on" }
        if info.isCharged || (info.isPluggedIn && info.percent >= 100) { return "Power adapter connected" }
        if let m = info.minutesToFull, info.isCharging { return "\(m.durationText) until full" }
        if info.isPluggedIn { return "Connected to power" }
        if let m = info.minutesToEmpty { return "\(m.durationText) remaining" }
        return "Calculating time remaining…"
    }
}

// MARK: - Bluetooth device

struct DeviceTabView: View {
    @ObservedObject var bluetooth: BluetoothService

    var body: some View {
        Group {
            if bluetooth.connected.isEmpty {
                lastEvent
            } else {
                list
            }
        }
        .task {
            // Levels move while the tab is open: re-read them now and then.
            while !Task.isCancelled {
                bluetooth.refreshConnected()
                try? await Task.sleep(nanoseconds: 20 * 1_000_000_000)
            }
        }
    }

    /// Every connected accessory with its battery.
    private var list: some View {
        let devices = bluetooth.connected
        return VStack(alignment: .leading, spacing: 14) {
            ScrollView(.vertical) {
                VStack(spacing: 8) {
                    ForEach(devices, id: \.address) { d in
                        DeviceListRow(device: d)
                            .transition(.opacity.combined(with: .offset(y: -6)))
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: CGFloat(min(devices.count, 3)) * 40 + CGFloat(min(devices.count, 3) - 1) * 8)
            HStack(spacing: 8) {
                PillButton(title: "Bluetooth Settings…", symbol: "gearshape") {
                    openSettings("com.apple.BluetoothSettings")
                }
                Spacer(minLength: 0)
                Text(devices.count == 1 ? "1 device connected" : "\(devices.count) devices connected")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
                    .contentTransition(.numericText())
            }
        }
        .animation(Motion.small, value: devices.map(\.address))
    }

    /// Nothing linked now: the device that just came or went, to connect
    /// again.
    @ViewBuilder
    private var lastEvent: some View {
        let linked = bluetooth.event.isLinked
        VStack(alignment: .leading, spacing: 14) {
            if let d = bluetooth.device {
                ActionRow(title: d.name, subtitle: status,
                          subtitleTint: bluetooth.event == .lowBattery
                              ? Color(red: 1, green: 0.42, blue: 0.38) : .white.opacity(0.6),
                          help: linked ? "Disconnect" : "Connect",
                          action: bluetooth.toggleConnection) {
                    DeviceRing(art: d.art, level: d.battery.headline, size: 44,
                               dimmed: !linked, trigger: bluetooth.eventSerial)
                } trailing: {
                    if linked { BatteryLevels(battery: d.battery) }
                }
                HStack(spacing: 8) {
                    PillButton(title: linked ? "Disconnect" : "Connect",
                               symbol: linked ? "xmark.circle" : "link",
                               action: bluetooth.toggleConnection)
                    PillButton(title: "Bluetooth Settings…", symbol: "gearshape") {
                        openSettings("com.apple.BluetoothSettings")
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .animation(Motion.small, value: linked)
    }

    private var status: String {
        switch bluetooth.event {
        case .connected: "Connected"
        case .disconnected: "Disconnected"
        case .lowBattery: "Low Battery"
        }
    }
}

/// One connected accessory: its art in a ring filled to the battery, the
/// name, and each cell's level.
private struct DeviceListRow: View {
    let device: BluetoothDeviceInfo

    var body: some View {
        let d = device
        HStack(spacing: 12) {
            DeviceRing(art: d.art, level: d.battery.headline, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(d.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(d.battery.isEmpty ? "Connected" : summary(d.battery))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            BatteryLevels(battery: d.battery)
                .fixedSize()
                .layoutPriority(1)
        }
        .frame(height: 40)
        .accessibilityElement(children: .combine)
    }

    private func summary(_ b: DeviceBattery) -> String {
        guard let low = b.headline else { return "Connected" }
        return low <= 20 ? "Low Battery" : "Connected"
    }
}

// MARK: - Download

struct DownloadTabView: View {
    @ObservedObject var service: DownloadsService

    var body: some View {
        let done = service.items.isEmpty ? service.completed : nil
        VStack(alignment: .leading, spacing: 14) {
            Button {
                Haptics.tap()
                if let done { NSWorkspace.shared.open(done.url) } else { openDownloads() }
            } label: {
                HStack(spacing: 12) {
                    icon.frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        progress
                    }
                    // The bar runs to the island's inset, not half way:
                    // a Spacer here would split the free width with it.
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(IslandButtonStyle())
            .help(done == nil ? "Show Downloads" : "Open")
            HStack(spacing: 8) {
                if let done {
                    PillButton(title: "Open", symbol: "arrow.up.forward.app") {
                        NSWorkspace.shared.open(done.url)
                    }
                    PillButton(title: "Show in Finder", symbol: "folder") {
                        service.reveal(done.url)
                    }
                } else {
                    PillButton(title: "Show Downloads", symbol: "folder", action: openDownloads)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func openDownloads() {
        if let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            NSWorkspace.shared.open(dir)
        }
    }

    private var title: String {
        if service.items.isEmpty, let done = service.completed { return done.name }
        if service.items.count > 1 { return "\(service.items.count) Downloads" }
        return service.items.first?.name ?? "Downloads"
    }

    @ViewBuilder
    private var icon: some View {
        let url = service.items.isEmpty ? service.completed?.url : service.items.first?.finalURL
        ZStack(alignment: .bottomTrailing) {
            if let url {
                Image(nsImage: FileIcon.icon(for: url))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 44, height: 44)
            }
            DownloadRing(fraction: service.aggregateFraction, size: 18, line: 2,
                         done: service.items.isEmpty && service.completed != nil)
                .background(Circle().fill(.black).padding(-2))
                .offset(x: 3, y: 3)
        }
    }

    @ViewBuilder
    private var progress: some View {
        if service.items.isEmpty, let done = service.completed {
            Text("Downloaded · \(done.bytes.byteText)")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
        } else if service.items.isEmpty {
            Text("No downloads in progress")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
        } else {
            HStack(spacing: 8) {
                if let f = service.aggregateFraction {
                    Capsule().fill(.white.opacity(0.14))
                        .overlay(alignment: .leading) {
                            GeometryReader { g in
                                Capsule().fill(downloadBlue).frame(width: g.size.width * f)
                            }
                        }
                        .frame(height: 5)
                        .animation(Motion.small, value: f)
                }
                Text(service.progressText)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize()
            }
        }
    }
}
