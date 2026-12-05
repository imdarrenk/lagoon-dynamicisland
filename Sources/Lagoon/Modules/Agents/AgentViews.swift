import AppKit
import SwiftUI

let agentOrange = Color(red: 0.85, green: 0.47, blue: 0.34)
private let waitAmber = Color(red: 1, green: 0.72, blue: 0.25)

/// The agent's mark: a burst that turns while it works and settles when idle.
/// The turn and pulse run in Core Animation (a layer animation the window
/// server plays), not a per-frame SwiftUI timeline, so working costs the app
/// next to nothing.
struct AgentMark: View {
    var working: Bool
    var size: CGFloat = 16
    var color: Color = agentOrange

    var body: some View {
        let ns = NSColor(color)
        SpinningLayer(key: "asterisk|\(size)|\(ns)", image: {
            NSImage(systemSymbolName: "asterisk", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .heavy)
                    .applying(.init(paletteColors: [ns])))
        }, period: 360.0 / 70, pulse: true, spinning: working && !Motion.reduceMotion)
            .frame(width: size + 4, height: size + 4)
            .accessibilityHidden(true)
    }
}

/// An image on its own layer, turned (and optionally pulsed) by layer
/// animations, so the app does no per-frame work while it spins.
private struct SpinningLayer: NSViewRepresentable {
    /// Identifies the image; it's only redrawn when this changes.
    let key: String
    let image: () -> NSImage?
    let period: Double
    let pulse: Bool
    let spinning: Bool

    final class Host: NSView {
        let mark = CALayer()
        var key = ""
        var spinning = false
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(mark)
            mark.contentsGravity = .center
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            mark.position = CGPoint(x: bounds.midX, y: bounds.midY)
            CATransaction.commit()
        }
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            mark.contentsScale = window?.backingScaleFactor ?? 2
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Host { Host() }

    func updateNSView(_ v: Host, context: Context) {
        if v.key != key, let img = image() {
            v.key = key
            CATransaction.begin(); CATransaction.setDisableActions(true)
            v.mark.bounds = CGRect(origin: .zero, size: img.size)
            v.mark.contentsScale = v.window?.backingScaleFactor ?? 2
            v.mark.contents = img.layerContents(forContentsScale: v.mark.contentsScale)
            CATransaction.commit()
        }
        guard v.spinning != spinning else { return }
        v.spinning = spinning
        guard spinning else { v.mark.removeAllAnimations(); return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        // Clockwise, like the SwiftUI version.
        turn.fromValue = 0
        turn.toValue = -Double.pi * 2
        turn.duration = period
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        v.mark.add(turn, forKey: "turn")
        if pulse {
            let p = CABasicAnimation(keyPath: "transform.scale")
            p.fromValue = 0.92
            p.toValue = 1.08
            p.duration = .pi / 4
            p.autoreverses = true
            p.repeatCount = .infinity
            p.isRemovedOnCompletion = false
            p.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            v.mark.add(p, forKey: "pulse")
        }
    }
}

/// Small spinning arc for "working", spun by Core Animation.
private struct AgentSpinner: View {
    var size: CGFloat = 13

    var body: some View {
        SpinningLayer(key: "arc|\(size)", image: { Self.arc(size) }, period: 1, pulse: false,
                      spinning: !Motion.reduceMotion)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private static func arc(_ size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let p = NSBezierPath()
            let c = NSPoint(x: r.midX, y: r.midY)
            p.appendArc(withCenter: c, radius: (size - 1.8) / 2, startAngle: 90, endAngle: 90 - 252, clockwise: true)
            p.lineWidth = 1.8
            p.lineCapStyle = .round
            NSColor.white.withAlphaComponent(0.7).setStroke()
            p.stroke()
            return true
        }
    }
}

/// "0:42", "3:05", "1:02:10".
private func elapsed(_ from: Date, _ to: Date) -> String {
    let s = max(0, Int(to.timeIntervalSince(from)))
    if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
    return String(format: "%d:%02d", s / 60, s % 60)
}

/// Seconds since a date, ticking once a second while shown.
private struct ElapsedText: View {
    let since: Date
    var until: Date?

    var body: some View {
        if let until {
            Text(elapsed(since, until)).monospacedDigit()
        } else {
            // Rolling digits: each second the changed digits roll up.
            TimelineView(.periodic(from: since, by: 1)) { ctx in
                let s = max(0, Int(ctx.date.timeIntervalSince(since)))
                Text(elapsed(since, ctx.date))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(s)))
                    .animation(Motion.reduceMotion ? nil : Motion.small, value: s)
            }
        }
    }
}

struct AgentCompactView: View {
    @ObservedObject var service: AgentService
    let layout: IslandLayout

    var body: some View {
        let s = service.focus
        WingsView(layout: layout) {
            AgentMark(working: s?.phase == .working, size: 13,
                      color: s?.phase == .done ? .green : agentOrange)
        } trailing: {
            trailing(s)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .animation(Motion.small, value: s?.phase)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label(s))
    }

    @ViewBuilder
    private func trailing(_ s: AgentSession?) -> some View {
        switch s?.phase {
        case .waiting:
            Image(systemName: "exclamationmark.bubble.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(waitAmber)
                .symbolEffect(.pulse, isActive: !Motion.reduceMotion)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.green)
                .transition(.scale.combined(with: .opacity))
        case .working:
            if service.liveCount > 1 {
                HStack(spacing: 4) {
                    AgentSpinner(size: 11)
                    Text("\(service.liveCount)").foregroundStyle(.white.opacity(0.8))
                }
            } else if let s {
                ElapsedText(since: s.turnStart).foregroundStyle(.white.opacity(0.75))
            }
        default:
            EmptyView()
        }
    }

    private func label(_ s: AgentSession?) -> String {
        switch s?.phase {
        case .waiting(let m): "\(s?.project ?? "Agent") needs input: \(m)"
        case .done: "\(s?.project ?? "Agent") finished"
        case .working: "\(s?.project ?? "Agent") is working"
        default: "Agent"
        }
    }
}

/// Peek: project, what it's doing now, and the last few steps.
struct AgentPeekView: View {
    @ObservedObject var service: AgentService
    let layout: IslandLayout

    var body: some View {
        let size = layout.peekAgent
        VStack(spacing: 0) {
            Color.clear.frame(height: layout.notch.height)
            if let s = service.focus {
                AgentSessionDetail(session: s, others: service.liveCount - 1, stepLimit: 3)
                    .padding(.horizontal, size.bottomRadius * 0.8 + 10)
                    .padding(.top, 12)
            }
            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height)
        .animation(Motion.small, value: service.focus)
    }
}

/// The island's Claude Code tab: the session in focus with its recent
/// steps, and any other sessions listed beside it.
struct AgentTabView: View {
    @ObservedObject var service: AgentService
    /// Go to the app a session runs in (by bundle ID).
    var onOpen: (String?) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 10) {
            sessionsBody
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if service.usage.linked {
                ClaudeUsageStrip(usage: service.usage)
                    .transition(.opacity)
            }
        }
        .animation(Motion.small, value: service.usage.linked)
    }

    private var sessionsBody: some View {
        let focus = service.focus
        let others = service.sessions.filter { $0.id != focus?.id }
        return Group {
            if let focus {
                HStack(alignment: .top, spacing: 14) {
                    openable(focus.host) {
                        AgentSessionDetail(session: focus, others: 0, stepLimit: 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !others.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(others.prefix(4)) { s in openable(s.host) { row(s) } }
                        }
                        .frame(width: 150, alignment: .leading)
                    }
                }
            } else if !service.recent.isEmpty {
                recentList
            } else {
                empty
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.small, value: service.sessions)
        .animation(Motion.small, value: service.recent)
    }

    /// A card that takes you to its session's app, when that's known.
    @ViewBuilder
    private func openable<Content: View>(_ host: String?, @ViewBuilder _ content: () -> Content) -> some View {
        if let host {
            Button { onOpen(host) } label: { content().contentShape(Rectangle()) }
                .buttonStyle(PressDim())
                .help("Go to Session")
        } else {
            content()
        }
    }

    /// Nothing running: the latest finished turns, one per session.
    private var recentList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.leading, 2)
                .frame(height: 14)
            ForEach(service.recent.prefix(3)) { run in
                openable(run.host) { recentRow(run) }
            }
        }
    }

    private func recentRow(_ run: AgentRun) -> some View {
        HStack(spacing: 10) {
            Image(systemName: run.interrupted ? "stop.circle.fill" : "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(run.interrupted ? Color.white.opacity(0.4) : Color.green.opacity(0.85))
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(run.project)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text(run.prompt ?? "\(run.steps) step\(run.steps == 1 ? "" : "s")")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
                    .truncationMode(.tail)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(run.end, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                Text(elapsed(run.start, run.end))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.35))
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.06)))
        .accessibilityElement(children: .combine)
    }

    private func row(_ s: AgentSession) -> some View {
        HStack(spacing: 7) {
            AgentMark(working: s.phase == .working, size: 10, color: color(s))
            VStack(alignment: .leading, spacing: 1) {
                Text(s.project)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Text(label(s))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .lineLimit(1)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.06)))
        .accessibilityElement(children: .combine)
    }

    private var empty: some View {
        EmptyStateView(symbol: "asterisk", title: "No Claude Code Sessions",
                       subtitle: service.connected ? "Start Claude Code in Terminal to see it here."
                                                   : "Turn on Show Agent Status in Settings › Coding Agents.")
    }

    private func color(_ s: AgentSession) -> Color {
        switch s.phase {
        case .done: .green
        case .waiting: waitAmber
        case .idle: .white.opacity(0.4)
        case .working: agentOrange
        }
    }

    private func label(_ s: AgentSession) -> String {
        switch s.phase {
        case .waiting: "Needs input"
        case .working: s.current?.tool ?? "Working"
        case .done: "Finished"
        case .idle: "Idle"
        }
    }
}

/// Plan usage under the sessions: the 5-hour session and the week, each
/// with how much is used and when it starts over.
struct ClaudeUsageStrip: View {
    @ObservedObject var usage: ClaudeUsageService
    static let height: CGFloat = 50

    var body: some View {
        // Ticks once a minute, only while it's on screen, for the countdown.
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            if usage.hasData {
                HStack(spacing: 8) {
                    meter("Session", usage.session, now: ctx.date)
                    meter("Week", usage.week, now: ctx.date)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "gauge.with.dots.needle.33percent")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                    Text("Usage appears the next time Claude Code replies.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.06)))
            }
        }
        .frame(height: Self.height)
    }

    private func meter(_ title: String, _ window: UsageWindow?, now: Date) -> some View {
        let pct = window?.percent(at: now)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer(minLength: 4)
                Text(resetText(window, now: now))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            HStack(spacing: 8) {
                Capsule().fill(.white.opacity(0.12))
                    .overlay(alignment: .leading) {
                        GeometryReader { g in
                            Capsule().fill(tint(pct ?? 0))
                                .frame(width: g.size.width * (pct ?? 0) / 100)
                        }
                    }
                    .frame(height: 5)
                Text(pct.map { "\(Int($0.rounded()))%" } ?? "–")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .contentTransition(.numericText(value: pct ?? 0))
                    .frame(minWidth: 30, alignment: .trailing)
            }
            .animation(Motion.small, value: pct)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.06)))
        .accessibilityElement(children: .combine)
    }

    /// Calm until it's nearly gone: orange, then amber, then red.
    private func tint(_ pct: Double) -> Color {
        pct >= 90 ? .red : pct >= 75 ? waitAmber : agentOrange
    }

    private func resetText(_ window: UsageWindow?, now: Date) -> String {
        guard let window else { return "" }
        guard let reset = window.resetsAt else { return "" }
        let left = reset.timeIntervalSince(now)
        if left <= 0 { return "Not started" }
        let minutes = Int((left / 60).rounded(.up))
        if minutes < 60 { return "Resets in \(minutes)m" }
        if minutes < 24 * 60 { return "Resets in \(minutes / 60)h \(minutes % 60)m" }
        return "Resets " + reset.formatted(.dateTime.weekday(.abbreviated).hour())
    }
}

/// One session: mark, project, status and elapsed time, then its most
/// recent steps.
private struct AgentSessionDetail: View {
    let session: AgentSession
    /// Other live sessions, shown as a "+n" badge.
    let others: Int
    let stepLimit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header(session)
            if !session.steps.isEmpty { steps(session) }
        }
    }

    private func header(_ s: AgentSession) -> some View {
        HStack(spacing: 10) {
            AgentMark(working: s.phase == .working, size: 15,
                      color: s.phase == .done ? .green : agentOrange)
                .frame(width: 28, height: 28)
                .background(Circle().fill(.white.opacity(0.08)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(s.project)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if others > 0 {
                        Text("+\(others)")
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.6))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(.white.opacity(0.12)))
                    }
                }
                status(s)
            }
            Spacer(minLength: 6)
            ElapsedText(since: s.turnStart, until: s.phase == .done ? s.turnEnd : nil)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
        }
    }

    @ViewBuilder
    private func status(_ s: AgentSession) -> some View {
        Group {
            switch s.phase {
            case .waiting(let message):
                Text(message).foregroundStyle(waitAmber)
            case .done:
                Text("Finished · \(s.steps.count) step\(s.steps.count == 1 ? "" : "s")")
                    .foregroundStyle(.green.opacity(0.9))
            default:
                Text(s.prompt ?? "Working…").foregroundStyle(.white.opacity(0.55))
            }
        }
        .font(.system(size: 11.5))
        .lineLimit(1)
        .truncationMode(.tail)
    }

    private func steps(_ s: AgentSession) -> some View {
        let recent = Array(s.steps.suffix(stepLimit))
        return VStack(alignment: .leading, spacing: 5) {
            ForEach(recent) { step in
                HStack(spacing: 8) {
                    ZStack {
                        if step.done {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.white.opacity(0.45))
                        } else if isWaiting(s) {
                            Circle().fill(waitAmber).frame(width: 6, height: 6)
                        } else {
                            AgentSpinner(size: 10)
                        }
                    }
                    .frame(width: 14)
                    Text(step.tool)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(step.done ? 0.5 : 0.9))
                    Text(step.detail)
                        .font(.system(size: 11.5, design: step.tool == "Bash" ? .monospaced : .default))
                        .foregroundStyle(.white.opacity(step.done ? 0.35 : 0.6))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                        removal: .opacity))
            }
        }
        .padding(.leading, 7)
    }

    private func isWaiting(_ s: AgentSession) -> Bool {
        if case .waiting = s.phase { return true }
        return false
    }
}

struct AgentBubbleView: View {
    @ObservedObject var service: AgentService
    let size: CGFloat

    var body: some View {
        AgentMark(working: service.focus?.phase == .working, size: size * 0.36,
                  color: service.focus?.phase == .done ? .green : agentOrange)
    }
}
