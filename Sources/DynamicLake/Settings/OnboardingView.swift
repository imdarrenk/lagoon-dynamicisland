import AppKit
import SwiftUI

/// First-launch tour: what the island does, the two permissions it can use
/// (each asked in context, each skippable), and launch at login.
struct OnboardingView: View {
    @ObservedObject var hud: HUDService
    @ObservedObject var calendar: CalendarService
    let finish: () -> Void

    private enum Step: Int, CaseIterable { case welcome, controls, calendar, ready }

    /// `@State` is a macro, unavailable with the Command Line Tools.
    private let step = State(initialValue: Step.welcome)
    private let openAtLogin = State(initialValue: true)

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                page(step.wrappedValue)
                    .id(step.wrappedValue)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                            removal: .move(edge: .leading).combined(with: .opacity)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            HStack {
                dots
                Spacer()
                buttons
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
        }
        .frame(width: 480, height: 440)
    }

    // MARK: Pages

    @ViewBuilder
    private func page(_ s: Step) -> some View {
        switch s {
        case .welcome:
            PageLayout(title: "Welcome to Dynamic Lake",
                       text: "Your notch, alive. It quietly shows what's happening and opens into a small panel when you need it.") {
                MiniIsland(width: 220) {
                    HStack {
                        Image(systemName: "music.note").font(.system(size: 14, weight: .semibold))
                        Spacer()
                        Bars()
                    }
                }
            } extra: {
                VStack(alignment: .leading, spacing: 10) {
                    Feature(symbol: "music.note", tint: .pink, text: "Now Playing with a full player")
                    Feature(symbol: "tray.full.fill", tint: .blue, text: "Drop files on the notch to hold them")
                    Feature(symbol: "doc.on.clipboard.fill", tint: .teal, text: Shortcut(stored: Preferences.shared.clipboardHotKey)
                        .map { "Clipboard history with \($0.label)" } ?? "Clipboard history in the island")
                    Feature(symbol: "calendar", tint: .red, text: "Today's events and meeting heads-ups")
                }
            }
        case .controls:
            PageLayout(title: "Volume and brightness, in the notch",
                       text: "To replace the system overlay, Dynamic Lake needs to see the volume, brightness and keyboard light keys. macOS calls this Accessibility access. Only those keys are read, never what you type.") {
                MiniIsland(width: 220) {
                    HStack {
                        Image(systemName: "speaker.wave.2.fill").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Capsule().fill(.white.opacity(0.25)).frame(width: 70, height: 5)
                            .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 44, height: 5) }
                    }
                }
            } extra: {
                PermissionStatus(granted: !hud.needsPermission && Preferences.shared.hudEnabled,
                                 grantedText: "Accessibility is on",
                                 pendingText: "Turn on Dynamic Lake in Privacy & Security › Accessibility.")
            }
        case .calendar:
            PageLayout(title: "Your day at a glance",
                       text: "See today's events in the island and get a heads-up ten minutes before a meeting starts. Events stay on your Mac.") {
                MiniIsland(width: 220) {
                    HStack {
                        Image(systemName: "calendar").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        Text("in 10 min").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.orange)
                    }
                }
            } extra: {
                PermissionStatus(granted: calendar.access == .granted,
                                 grantedText: "Calendar access is on",
                                 pendingText: calendar.access == .denied
                                    ? "Calendar access is off. You can turn it on in Privacy & Security › Calendars."
                                    : "You can also allow this later from the Calendar tab.")
            }
        case .ready:
            PageLayout(title: "You're all set",
                       text: "Click the notch to open the island. Swipe two fingers left or right to change tabs. Swipe up on the notch to tuck an activity away, and down to bring it back.") {
                MiniIsland(width: 220) {
                    HStack {
                        Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.green)
                        Spacer()
                    }
                }
            } extra: {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Open Dynamic Lake at login", isOn: openAtLogin.projectedValue)
                    HStack(spacing: 6) {
                        Image(systemName: "capsule.fill").font(.system(size: 10))
                        Text("Settings live in the menu bar.")
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Footer

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(Step.allCases, id: \.self) { s in
                Capsule()
                    .fill(s == step.wrappedValue ? Color.primary : Color.primary.opacity(0.2))
                    .frame(width: s == step.wrappedValue ? 16 : 6, height: 6)
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: step.wrappedValue)
    }

    @ViewBuilder
    private var buttons: some View {
        HStack(spacing: 10) {
            switch step.wrappedValue {
            case .welcome:
                Button("Get Started") { advance() }.keyboardShortcut(.defaultAction)
            case .controls:
                if hud.needsPermission || !Preferences.shared.hudEnabled {
                    Button("Keep System Overlay") {
                        Preferences.shared.hudEnabled = false
                        advance()
                    }
                    Button("Open System Settings") {
                        Preferences.shared.hudEnabled = true
                        hud.requestPermission()
                    }
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Continue") { advance() }.keyboardShortcut(.defaultAction)
                }
            case .calendar:
                switch calendar.access {
                case .unknown:
                    Button("Not Now") { advance() }
                    Button("Allow Calendar") { calendar.requestAccessIfNeeded() }
                        .keyboardShortcut(.defaultAction)
                case .granted, .denied:
                    Button("Continue") { advance() }.keyboardShortcut(.defaultAction)
                }
            case .ready:
                Button("Done") {
                    LaunchAtLogin.shared.set(openAtLogin.wrappedValue)
                    finish()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
    }

    private func advance() {
        guard let next = Step(rawValue: step.wrappedValue.rawValue + 1) else { return }
        withAnimation(.spring(response: 0.45, dampingFraction: 0.9)) { step.wrappedValue = next }
    }
}

// MARK: - Pieces

private struct PageLayout<Art: View, Extra: View>: View {
    let title: String
    let text: String
    @ViewBuilder let art: Art
    @ViewBuilder let extra: Extra

    var body: some View {
        VStack(spacing: 14) {
            art
                .padding(.top, 34)
                .padding(.bottom, 6)
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .multilineTextAlignment(.center)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 380)
            extra
                .padding(.top, 6)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 30)
    }
}

private struct Feature: View {
    let symbol: String
    let tint: Color
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(text).font(.system(size: 12.5))
        }
    }
}

private struct PermissionStatus: View {
    let granted: Bool
    let grantedText: String
    let pendingText: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "lock.circle")
                .foregroundStyle(granted ? Color.green : Color.secondary)
            Text(granted ? grantedText : pendingText)
                .foregroundStyle(granted ? Color.primary : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12))
        .frame(maxWidth: 360)
        .animation(.easeOut(duration: 0.2), value: granted)
    }
}

/// Little equaliser for the welcome art (static: no timers in onboarding).
private struct Bars: View {
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach([7.0, 12, 9, 14], id: \.self) { h in
                Capsule().fill(.white).frame(width: 2.5, height: h)
            }
        }
        .frame(height: 14)
    }
}

// MARK: - Window

@MainActor
final class OnboardingWindowController {
    private var window: NSWindow?
    private let modules: ModuleHub
    private var closeObserver: NSObjectProtocol?

    init(modules: ModuleHub) { self.modules = modules }

    func show() {
        if window == nil {
            let view = OnboardingView(hud: modules.hud, calendar: modules.calendar) { [weak self] in
                self?.window?.close()
            }
            let w = PromptWindow.make(view: view, title: "Welcome to Dynamic Lake")
            w.level = .normal
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    Preferences.shared.onboardingDone = true
                    if let o = self?.closeObserver { NotificationCenter.default.removeObserver(o) }
                    self?.closeObserver = nil
                    self?.window = nil
                }
            }
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
