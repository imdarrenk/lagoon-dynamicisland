import AppKit
import SwiftUI

private let driveBlue = Color(red: 0.35, green: 0.68, blue: 1)
private let busyAmber = Color(red: 1, green: 0.72, blue: 0.25)

private func statusText(_ e: DrivesService.Event) -> String {
    switch e {
    case .connected: "Connected"
    case .ejected: "Safe to remove"
    case .removed: "Removed"
    }
}

/// Thin used/total bar.
private struct CapacityBar: View {
    let fraction: Double
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.14))
                Capsule()
                    .fill(fraction > 0.9 ? busyAmber : driveBlue)
                    .frame(width: max(height, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

struct DriveCompactView: View {
    @ObservedObject var service: DrivesService
    let layout: IslandLayout

    var body: some View {
        WingsView(layout: layout, wide: true) {
            Image(systemName: service.current?.symbol ?? "externaldrive.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(service.event == .connected ? driveBlue : .white.opacity(0.8))
                .symbolEffect(.bounce, value: service.eventSerial)
        } trailing: {
            Text(service.event == .connected ? (service.current?.total ?? 0).byteString
                                             : service.event == .ejected ? "Ejected" : "Removed")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(service.current?.name ?? "Drive") \(statusText(service.event))")
    }
}

/// Peek: the drive's name, what happened, and how full it is.
struct DrivePeekView: View {
    @ObservedObject var service: DrivesService
    let layout: IslandLayout

    var body: some View {
        let size = layout.peekDevice
        VStack(spacing: 0) {
            Color.clear.frame(height: layout.notch.height)
            if let d = service.current {
                HStack(spacing: 12) {
                    Image(systemName: d.symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(service.event == .connected ? driveBlue : .white.opacity(0.8))
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(.white.opacity(0.08)))
                        .symbolEffect(.bounce, value: service.eventSerial)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(statusText(service.event))
                            .font(.system(size: 11.5))
                            .foregroundStyle(service.event == .ejected ? .green.opacity(0.9) : .white.opacity(0.55))
                    }
                    Spacer(minLength: 8)
                    if service.event == .connected, d.total > 0 {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text("\(d.free.byteString) free")
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.85))
                            CapacityBar(fraction: d.fraction, height: 4).frame(width: 90)
                        }
                        .fixedSize()
                    }
                }
                .padding(.horizontal, size.bottomRadius * 0.8)
                .frame(height: layout.peekRow - 14)
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// The island's Drives tab: each attached drive with its space and an
/// Eject button, and what's keeping it busy.
struct DrivesTabView: View {
    @ObservedObject var service: DrivesService
    let controller: IslandController

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 8) {
                ForEach(service.drives) { d in
                    DriveCard(service: service, drive: d) {
                        service.open(d)
                        controller.collapse()
                    }
                }
            }
            // The island fits the cards (and grows when "In use by" opens).
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                controller.setDrivesContent(service.drives.isEmpty ? 0 : h)
            }
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay {
            if service.drives.isEmpty {
                EmptyStateView(symbol: "externaldrive", title: "No Drives Connected",
                               subtitle: "Connect a USB drive or SD card to see it here.")
            }
        }
        .onAppear { service.refresh() }
        .animation(Motion.small, value: service.drives)
    }
}

private struct DriveCard: View {
    @ObservedObject var service: DrivesService
    let drive: DriveInfo
    /// Clicking the drive (icon, name, capacity) opens it in Finder.
    let onOpen: () -> Void
    /// Force Eject asks for a second click. `@State` is a macro, unavailable
    /// with the Command Line Tools.
    private let armed = State(initialValue: false)

    var body: some View {
        let state = service.ejectState[drive.id] ?? .idle
        let blockers = service.blockers[drive.id] ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Button(action: onOpen) { info }
                    .buttonStyle(PressDim())
                    .help("Open in Finder")
                ejectButton(state)
            }
            usage(state, blockers)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.06)))
    }

    private var info: some View {
        HStack(spacing: 12) {
                Image(systemName: drive.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(driveBlue)
                    .frame(width: 34, height: 34)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.08)))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(drive.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text("\(drive.free.byteString) free of \(drive.total.byteString)")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    CapacityBar(fraction: drive.fraction)
                }
        }
        .contentShape(Rectangle())
    }

    private func ejectButton(_ state: DrivesService.EjectState) -> some View {
        // No tap on press: the trackpad click already is one, and a second
        // straight after read as a double. A failure shakes instead.
        Button {
            service.eject(drive)
        } label: {
            Group {
                if state == .ejecting || state == .forcing {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: "eject.fill").font(.system(size: 12, weight: .bold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(Circle().fill(.white.opacity(0.14)))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(Shake(travel: CGFloat(service.ejectFailures[drive.id] ?? 0)))
        .animation(.linear(duration: 0.36), value: service.ejectFailures[drive.id] ?? 0)
        .help("Eject \(drive.name)")
        .accessibilityLabel("Eject \(drive.name)")
    }

    /// What's using the drive, and after a failed eject, why and what to do.
    @ViewBuilder
    private func usage(_ state: DrivesService.EjectState, _ blockers: [DriveBlocker]) -> some View {
        let failed: String? = if case .failed(let m) = state { m } else { nil }
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if failed != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(busyAmber)
                }
                Text(headline(failed, blockers))
                    .foregroundStyle(failed != nil ? busyAmber : .white.opacity(0.55))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if service.scanning.contains(drive.id) {
                    ProgressView().controlSize(.mini).tint(.white)
                } else if !blockers.isEmpty || failed != nil {
                    Button("Check Again") { service.scanBlockers(drive) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.6))
                }
                if failed != nil, service.canForce(drive) { forceButton }
            }
            .font(.system(size: 11, weight: .medium))
            if !blockers.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(blockers) { chip($0) }
                    }
                }
                .scrollIndicators(.never)
            }
        }
        .padding(.leading, 46)
        .transition(.opacity)
    }

    private func headline(_ failed: String?, _ blockers: [DriveBlocker]) -> String {
        if failed != nil {
            return blockers.isEmpty ? "Couldn't eject: in use by a system process (often Spotlight)"
                                    : "Couldn't eject: in use by"
        }
        if blockers.isEmpty {
            return service.scanning.contains(drive.id) ? "Checking which apps are using it…"
                                                        : "No apps are using this drive"
        }
        return "In use by"
    }

    private var forceButton: some View {
        Button(armed.wrappedValue ? "Click to Confirm" : "Force Eject") {
            if armed.wrappedValue {
                armed.wrappedValue = false
                service.forceEject(drive)
            } else {
                armed.wrappedValue = true
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(Capsule().fill(armed.wrappedValue ? Color.red.opacity(0.7) : .white.opacity(0.14)))
        .help("Eject even if files are open. Unsaved changes on the drive may be lost.")
    }

    private func chip(_ b: DriveBlocker) -> some View {
        HStack(spacing: 5) {
            if let icon = icon(b) {
                Image(nsImage: icon).resizable().frame(width: 14, height: 14)
            } else {
                Image(systemName: "terminal").font(.system(size: 10, weight: .semibold))
            }
            Text(label(b))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
            if b.isApp {
                Button {
                    Haptics.tap()
                    service.quit(b, on: drive)
                } label: {
                    Text("Quit").font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Capsule().fill(.white.opacity(0.16)))
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(.white.opacity(0.08)))
        .help(b.isApp ? "\(b.process) has files open on this drive"
                      : "\(b.process) (pid \(b.pid)) has this drive open. In a terminal, cd out of it.")
    }

    private func icon(_ b: DriveBlocker) -> NSImage? {
        if let pid = b.appPID, let icon = NSRunningApplication(processIdentifier: pid)?.icon { return icon }
        guard let id = b.bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private func label(_ b: DriveBlocker) -> String {
        if b.isApp { return b.app ?? b.process }
        if let app = b.app { return "\(b.process) in \(app)" }
        return b.process
    }
}

/// A side-to-side shake, three swings that die away, played once each
/// time `travel` goes up by one.
/// Dims and settles a touch on press, at once (feedback on the press).
/// Press feedback for a whole card: dims and gives a little.
struct PressDim: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

private struct Shake: GeometryEffect {
    var travel: CGFloat
    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let t = travel - travel.rounded(.down)
        let x = 5 * sin(t * .pi * 6) * (1 - t)
        return ProjectionTransform(CGAffineTransform(translationX: x, y: 0))
    }
}
