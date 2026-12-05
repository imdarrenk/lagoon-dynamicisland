import AppKit
import SwiftUI

/// First-launch tour. A full-bleed midnight scene with a live island hanging
/// from the top edge of the window, as the real one hangs from the notch. The
/// island reshapes for each page while the page content rises in beneath it.
/// Both permissions are asked in context, and both can be skipped.
struct OnboardingView: View {
    @ObservedObject var hud: HUDService
    @ObservedObject var calendar: CalendarService
    let finish: () -> Void

    enum Step: Int, CaseIterable { case welcome, features, controls, calendar, ready }

    /// `@State` is a macro, unavailable with the Command Line Tools.
    private let step = State(initialValue: Step.welcome)
    private let openAtLogin = State(initialValue: true)

    var body: some View {
        let current = step.wrappedValue
        ZStack(alignment: .top) {
            Backdrop(accent: Midnight.accent(for: current))

            HeroIsland(step: current, volumeLive: !hud.needsPermission && Preferences.shared.hudEnabled)

            VStack(spacing: 0) {
                ZStack {
                    page(current)
                        .id(current)
                        .transition(.asymmetric(insertion: .identity,
                                                removal: .opacity.combined(with: .scale(scale: 0.97))))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                footer
            }
            .padding(.top, 150)
        }
        .frame(width: 680, height: 580)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
    }

    // MARK: Pages

    @ViewBuilder
    private func page(_ s: Step) -> some View {
        switch s {
        case .welcome:
            VStack(spacing: 18) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 112, height: 112)
                    .shadow(color: Midnight.indigo.opacity(0.6), radius: 30, y: 10)
                    .rise(0.05)
                Text("Welcome to Lagoon")
                    .font(.system(size: 36, weight: .bold))
                    .tracking(-0.6)
                    .rise(0.15)
                Text("Your notch, alive. Lagoon quietly shows what's happening and opens into a small panel when you need it.")
                    .modifier(Lede())
                    .rise(0.25)
            }
        case .features:
            VStack(spacing: 22) {
                Title(text: "Everything, in the notch", sub: "The island fits around the camera and grows when there's something to show.")
                    .rise(0.05)
                LazyVGrid(columns: [GridItem(.fixed(250), spacing: 12), GridItem(.fixed(250), spacing: 12)], spacing: 12) {
                    FeatureCard(symbol: "music.note", tint: .pink, title: "Now Playing",
                                text: "Album art in the wings and a full player.")
                        .rise(0.15)
                    FeatureCard(symbol: "tray.full.fill", tint: .blue, title: "Shelf",
                                text: "Drop files on the notch to hold, share or AirDrop.")
                        .rise(0.21)
                    FeatureCard(symbol: "doc.on.clipboard.fill", tint: .teal, title: "Clipboard History",
                                text: Shortcut(stored: Preferences.shared.clipboardHotKey)
                                    .map { "Everything you copy, one \($0.label) away." } ?? "Everything you copy, in the island.")
                        .rise(0.27)
                    FeatureCard(symbol: "bolt.fill", tint: .green, title: "Live Activities",
                                text: "Charging, AirPods, drives and downloads.")
                        .rise(0.33)
                }
            }
        case .controls:
            VStack(spacing: 22) {
                Title(text: "Volume and brightness, in the notch",
                      sub: "To replace the system overlay, Lagoon needs to see the volume, brightness and keyboard light keys. macOS calls this Accessibility access. Only those keys are read, never what you type.")
                    .rise(0.05)
                StatusPill(granted: !hud.needsPermission && Preferences.shared.hudEnabled,
                           grantedText: "Accessibility is on",
                           pendingText: "Turn on Lagoon in Privacy & Security › Accessibility")
                    .rise(0.18)
            }
        case .calendar:
            VStack(spacing: 22) {
                Title(text: "Your day at a glance",
                      sub: "See today's events in the island and get a heads-up before a meeting starts. Your events stay on your Mac.")
                    .rise(0.05)
                StatusPill(granted: calendar.access == .granted,
                           grantedText: "Calendar access is on",
                           pendingText: calendar.access == .denied
                               ? "Turn on Lagoon in Privacy & Security › Calendars"
                               : "You can also allow this later in the Calendar tab")
                    .rise(0.18)
            }
        case .ready:
            VStack(spacing: 22) {
                Title(text: "You're all set", sub: "A few gestures to get you going.")
                    .rise(0.05)
                VStack(spacing: 0) {
                    Tip(symbol: "cursorarrow.click", text: "Click the notch to open the island")
                    Divider().opacity(0.4).padding(.leading, 52)
                    Tip(symbol: "hand.draw", text: "Swipe two fingers left or right to change tabs")
                    Divider().opacity(0.4).padding(.leading, 52)
                    Tip(symbol: "arrow.up.and.down", text: "Swipe up on the notch to tuck an activity away, down to bring it back")
                    Divider().opacity(0.4).padding(.leading, 52)
                    HStack(spacing: 14) {
                        TipIcon(symbol: "power")
                        Text("Open at Login").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Toggle("Open at Login", isOn: openAtLogin.projectedValue)
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11)
                }
                .frame(width: 460)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .rise(0.15)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if step.wrappedValue != .welcome {
                Button { go(-1) } label: {
                    Label("Back", systemImage: "chevron.left").labelStyle(.iconOnly)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .help("Back")
                .transition(.opacity)
            }
            Spacer()
            buttons
        }
        .controlSize(.large)
        .overlay { dots.allowsHitTesting(false) }
        .padding(.horizontal, 28)
        .padding(.bottom, 26)
        .animation(.spring(response: 0.35, dampingFraction: 1), value: step.wrappedValue)
    }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(Step.allCases, id: \.self) { s in
                Capsule()
                    .fill(.white.opacity(s == step.wrappedValue ? 0.95 : 0.25))
                    .frame(width: s == step.wrappedValue ? 18 : 6, height: 6)
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        HStack(spacing: 10) {
            switch step.wrappedValue {
            case .welcome:
                primary("Get Started") { go(1) }
            case .features:
                primary("Continue") { go(1) }
            case .controls:
                if hud.needsPermission || !Preferences.shared.hudEnabled {
                    secondary("Not Now") {
                        Preferences.shared.hudEnabled = false
                        go(1)
                    }
                    primary("Open System Settings") {
                        Preferences.shared.hudEnabled = true
                        hud.requestPermission()
                    }
                } else {
                    primary("Continue") { go(1) }
                }
            case .calendar:
                switch calendar.access {
                case .unknown:
                    secondary("Not Now") { go(1) }
                    primary("Allow Calendar") { calendar.requestAccessIfNeeded() }
                case .granted, .denied:
                    primary("Continue") { go(1) }
                }
            case .ready:
                primary("Start Using Lagoon") {
                    LaunchAtLogin.shared.set(openAtLogin.wrappedValue)
                    finish()
                }
            }
        }
    }

    private func primary(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).padding(.horizontal, 6) }
            .buttonStyle(.glassProminent)
            .tint(Midnight.indigo)
            .keyboardShortcut(.defaultAction)
    }

    private func secondary(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).padding(.horizontal, 4) }
            .buttonStyle(.glass)
    }

    private func go(_ delta: Int) {
        guard let next = Step(rawValue: step.wrappedValue.rawValue + delta) else { return }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) { step.wrappedValue = next }
    }
}

// MARK: - Palette

/// The app icon's midnight colours.
enum Midnight {
    static let night = Color(red: 0.043, green: 0.051, blue: 0.102)
    static let deep = Color(red: 0.067, green: 0.090, blue: 0.208)
    static let blue = Color(red: 0.114, green: 0.165, blue: 0.420)
    static let indigo = Color(red: 0.416, green: 0.490, blue: 1.0)
    static let violet = Color(red: 0.690, green: 0.420, blue: 1.0)
    static let cyan = Color(red: 0.247, green: 0.816, blue: 1.0)

    static func accent(for step: OnboardingView.Step) -> Color {
        switch step {
        case .welcome: indigo
        case .features: violet
        case .controls: cyan
        case .calendar: Color(red: 1.0, green: 0.45, blue: 0.55)
        case .ready: Color(red: 0.3, green: 0.85, blue: 0.6)
        }
    }
}

// MARK: - Scene

/// Slowly drifting midnight mesh, with a glow in the page's accent colour.
private struct Backdrop: View {
    let accent: Color

    var body: some View {
        ZStack {
            TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
                let dx = Float(sin(t * 0.21)) * 0.12, dy = Float(cos(t * 0.17)) * 0.09
                MeshGradient(width: 3, height: 3, points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.45 + dy * 0.6], [0.5 + dx, 0.55 + dy], [1, 0.5 - dy * 0.6],
                    [0, 1], [0.5 - dx * 0.5, 1], [1, 1],
                ], colors: [
                    Midnight.night, Midnight.night, Midnight.night,
                    Midnight.deep, Midnight.blue, Midnight.deep,
                    Midnight.blue, Midnight.indigo.opacity(0.55), Midnight.violet.opacity(0.45),
                ])
            }
            Circle()
                .fill(accent)
                .frame(width: 520, height: 360)
                .blur(radius: 140)
                .opacity(0.45)
                .offset(y: 260)
                .animation(.easeInOut(duration: 0.9), value: accent)
            // Darker at the top so the island reads, as a notch does against a menu bar.
            LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.3))
        }
        .ignoresSafeArea()
    }
}

/// The island at the top edge. One shape for the whole tour: it springs to
/// a new size for each page, and its contents cross-fade.
private struct HeroIsland: View {
    let step: OnboardingView.Step
    let volumeLive: Bool

    var body: some View {
        let size: CGSize = switch step {
        case .welcome: CGSize(width: 190, height: 36)
        case .features: CGSize(width: 380, height: 118)
        case .controls: CGSize(width: 300, height: 40)
        case .calendar: CGSize(width: 320, height: 40)
        case .ready: CGSize(width: 210, height: 40)
        }
        let radius = min(size.height * 0.5, 30)
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous)
        ZStack {
            shape.fill(.black)
                .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 1))
                .shadow(color: Midnight.accent(for: step).opacity(0.45), radius: 26, y: 8)
            content
                .id(step)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                .padding(.horizontal, step == .features ? 18 : 16)
                .padding(.top, step == .features ? 34 : 0)
                .padding(.bottom, step == .features ? 14 : 0)
        }
        .frame(width: size.width, height: size.height)
        .animation(.spring(response: 0.55, dampingFraction: 0.78), value: step)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .welcome:
            HStack {
                Circle().fill(Color(red: 0.3, green: 0.85, blue: 0.5)).frame(width: 7, height: 7)
                Spacer()
            }
        case .features:
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [Midnight.cyan, Midnight.indigo, Midnight.violet],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Midnight Drive").font(.system(size: 13, weight: .semibold))
                    Text("Lagoon Sessions").font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.55))
                    Capsule().fill(.white.opacity(0.2)).frame(height: 4)
                        .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: 110, height: 4) }
                        .padding(.top, 6)
                }
                LiveBars().frame(width: 26)
            }
        case .controls:
            HStack(spacing: 10) {
                Image(systemName: "speaker.wave.2.fill").font(.system(size: 13, weight: .semibold))
                Spacer()
                LiveLevel(live: volumeLive)
            }
        case .calendar:
            HStack(spacing: 8) {
                Image(systemName: "calendar").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.55))
                Text("Design Review").font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("in 10 min").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.orange)
            }
        case .ready:
            HStack {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(red: 0.3, green: 0.85, blue: 0.5))
                Spacer()
                Text("Ready").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            }
        }
    }
}

/// An equaliser that dances while the features page is showing.
private struct LiveBars: View {
    private let on = State(initialValue: false)
    private let lows: [CGFloat] = [0.35, 0.8, 0.5, 0.9, 0.45]
    private let highs: [CGFloat] = [0.9, 0.4, 1.0, 0.45, 0.85]

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<5, id: \.self) { i in
                Capsule().fill(.white)
                    .frame(width: 3, height: 20)
                    .scaleEffect(y: on.wrappedValue ? highs[i] : lows[i])
                    .animation(.easeInOut(duration: 0.38 + Double(i) * 0.06).repeatForever(), value: on.wrappedValue)
            }
        }
        .frame(height: 20)
        .onAppear { on.wrappedValue = true }
    }
}

/// A volume level that rises and falls, as if the keys were being pressed.
private struct LiveLevel: View {
    let live: Bool
    private let up = State(initialValue: false)

    var body: some View {
        Capsule().fill(.white.opacity(0.22)).frame(width: 150, height: 6)
            .overlay(alignment: .leading) {
                Capsule().fill(.white).frame(width: up.wrappedValue ? 118 : 46, height: 6)
            }
            .animation(.spring(response: 0.6, dampingFraction: 0.8).delay(0.4).repeatForever(autoreverses: true),
                       value: up.wrappedValue)
            .onAppear { up.wrappedValue = true }
    }
}

// MARK: - Pieces

private struct Title: View {
    let text: String
    let sub: String

    var body: some View {
        VStack(spacing: 10) {
            Text(text)
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.4)
                .multilineTextAlignment(.center)
            Text(sub).modifier(Lede())
        }
    }
}

private struct Lede: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 14))
            .foregroundStyle(.white.opacity(0.62))
            .multilineTextAlignment(.center)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 460)
    }
}

private struct FeatureCard: View {
    let symbol: String
    let tint: Color
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(tint.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(text).font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 250, height: 82, alignment: .topLeading)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct TipIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .medium))
            .frame(width: 24, height: 24)
            .foregroundStyle(.white.opacity(0.85))
    }
}

private struct Tip: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            TipIcon(symbol: symbol)
            Text(text).font(.system(size: 13, weight: .medium))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
    }
}

private struct StatusPill: View {
    let granted: Bool
    let grantedText: String
    let pendingText: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "lock.fill")
                .foregroundStyle(granted ? Color.green : Color.white.opacity(0.6))
                .contentTransition(.symbolEffect(.replace))
            Text(granted ? grantedText : pendingText)
                .foregroundStyle(.white.opacity(granted ? 0.95 : 0.7))
        }
        .font(.system(size: 12.5, weight: .medium))
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glassEffect(.regular, in: Capsule())
        .animation(.spring(response: 0.4, dampingFraction: 1), value: granted)
    }
}

/// Content rises into place: fades in, drifts up and comes into focus, after `delay`.
private struct Rise: ViewModifier {
    let delay: Double
    private let shown = State(initialValue: false)

    func body(content: Content) -> some View {
        content
            .opacity(shown.wrappedValue ? 1 : 0)
            .offset(y: shown.wrappedValue ? 0 : 16)
            .blur(radius: shown.wrappedValue ? 0 : 8)
            .onAppear {
                withAnimation(.spring(response: 0.6, dampingFraction: 1).delay(delay + 0.08)) { shown.wrappedValue = true }
            }
    }
}

private extension View {
    func rise(_ delay: Double) -> some View { modifier(Rise(delay: delay)) }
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
            let w = PromptWindow.make(view: view, title: "Welcome to Lagoon")
            w.level = .normal
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(Midnight.night)
            w.center()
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
