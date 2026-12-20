import SwiftUI

extension Notification.Name {
    /// Posted with a `SettingsPane` raw value as the object: opens Settings
    /// on that pane.
    static let lagoonShowSettingsPane = Notification.Name("LagoonShowSettingsPane")
}

/// The Teleprompter tab. The script scrolls up just under the camera, so
/// your eyes stay close to the lens while you read; the controls sit
/// underneath and dim while it plays.
struct TeleprompterTabView: View {
    @ObservedObject var service: TeleprompterService
    @ObservedObject private var prefs = Preferences.shared
    let layout: IslandLayout
    @Environment(\.islandHovering) private var hovering

    /// `@State` is a macro, unavailable with the Command Line Tools.
    private let dragBase = State<CGFloat?>(initialValue: nil)

    var body: some View {
        if service.hasScript {
            VStack(spacing: 10) {
                reader
                controls
            }
            .overlay(alignment: .top) { band }
        } else {
            empty
                .padding(.top, layout.expandedContentTop)
        }
    }

    // MARK: Reading

    private var reader: some View {
        GeometryReader { geo in
            TimelineView(.animation(paused: !service.playing)) { ctx in
                script
                    .frame(width: geo.size.width)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        service.setContentHeight($0)
                    }
                    .offset(y: -service.offset(at: ctx.date))
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .clipped()
        }
        // Lines fade in at the bottom and out under the camera.
        .mask(
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.08),
                .init(color: .black, location: 0.7),
                .init(color: .clear, location: 1),
            ], startPoint: .top, endPoint: .bottom)
        )
        .overlay { if let n = service.countdown { countdown(n) } }
        .contentShape(Rectangle())
        // Drag to move through the script, back to reread or ahead.
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { v in
                    let last = dragBase.wrappedValue ?? 0
                    service.nudge(by: last - v.translation.height)
                    dragBase.wrappedValue = v.translation.height
                }
                .onEnded { _ in dragBase.wrappedValue = nil }
        )
        .onTapGesture(count: 2) { service.togglePlay() }
        .padding(.top, layout.expandedContentTop)
    }

    private var script: some View {
        Text(prefs.teleprompterScript)
            .font(.system(size: prefs.teleprompterTextSize, weight: .semibold, design: .rounded))
            .tracking(prefs.teleprompterTextSize > 24 ? -0.3 : 0)
            .lineSpacing(prefs.teleprompterTextSize * 0.22)
            .multilineTextAlignment(.center)
            .foregroundStyle(.white.opacity(service.countdown == nil ? 1 : 0.25))
            .padding(.top, 6)
            .padding(.bottom, 8)
    }

    private func countdown(_ n: Int) -> some View {
        Text("\(n)")
            .font(.system(size: 44, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .contentTransition(.numericText(countsDown: true))
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
    }

    /// Beside the camera: the reading speed on the left, how far through
    /// on the right.
    private var band: some View {
        HStack {
            Text("\(Int(prefs.teleprompterSpeed)) wpm")
                .contentTransition(.numericText())
            Spacer(minLength: 0)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(remaining(at: ctx.date))
                    .contentTransition(.numericText(countsDown: true))
            }
        }
        .font(.system(size: 11, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(.white.opacity(0.5))
        .frame(height: layout.notch.height)
        .padding(.horizontal, 4)
        .animation(Motion.small, value: prefs.teleprompterSpeed)
    }

    private func remaining(at date: Date) -> String {
        let words = TeleprompterService.wordCount(prefs.teleprompterScript)
        let total = Double(words) / max(1, prefs.teleprompterSpeed) * 60
        let done = service.progress(at: date)
        let left = Int((total * (1 - done)).rounded())
        return left >= 60 ? "\(left / 60):\(String(format: "%02d", left % 60)) left" : "\(left)s left"
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 8) {
            PrompterButton(symbol: "arrow.counterclockwise", help: "Back to the Start",
                           action: service.restart)
                .disabled(service.atStart && !service.playing)
            PrompterButton(symbol: "tortoise.fill", help: "Slower") { service.changeSpeed(by: -10) }
            PrompterButton(symbol: service.playing || service.countdown != nil ? "pause.fill" : "play.fill",
                           help: service.playing ? "Pause" : "Play", prominent: true,
                           action: service.togglePlay)
            PrompterButton(symbol: "hare.fill", help: "Faster") { service.changeSpeed(by: 10) }
            Menu {
                Button("Edit Script…") { openPane() }
                Button("Paste Script from Clipboard") { service.paste() }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 28)
                    .background(Capsule().fill(.white.opacity(0.12)))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        // While reading, the controls step back unless the pointer is near.
        .opacity(service.playing && !hovering ? 0.35 : 1)
        .animation(Motion.small, value: service.playing)
        .animation(Motion.small, value: hovering)
    }

    private var empty: some View {
        HStack(spacing: 14) {
            Image(systemName: "text.alignleft")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.purple)
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.purple.opacity(0.18)))
            VStack(alignment: .leading, spacing: 2) {
                Text("Teleprompter")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Add a script to read just under the camera.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
            }
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                PrompterPill(title: "Paste", symbol: "doc.on.clipboard", filled: true, action: service.paste)
                PrompterPill(title: "Write…", symbol: "square.and.pencil", action: openPane)
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }

    private func openPane() {
        NotificationCenter.default.post(name: .lagoonShowSettingsPane,
                                        object: SettingsPane.teleprompter.rawValue)
    }
}

private struct PrompterButton: View {
    let symbol: String
    let help: String
    var prominent = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button {
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: prominent ? 14 : 12, weight: .semibold))
                .foregroundStyle(prominent ? .black : .white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: prominent ? 44 : 32, height: 28)
                .background(Capsule().fill(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.12))))
                .opacity(enabled ? 1 : 0.4)
        }
        .buttonStyle(IslandButtonStyle())
        .help(help)
    }
}

private struct PrompterPill: View {
    let title: String
    let symbol: String
    var filled = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(filled ? .black : .white)
                .padding(.horizontal, 12)
                .frame(minWidth: 96, minHeight: 28)
                .background(Capsule().fill(filled ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.12))))
        }
        .buttonStyle(IslandButtonStyle())
    }
}
