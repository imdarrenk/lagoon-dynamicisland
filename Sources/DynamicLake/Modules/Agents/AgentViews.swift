import SwiftUI

let agentOrange = Color(red: 0.85, green: 0.47, blue: 0.34)
private let waitAmber = Color(red: 1, green: 0.72, blue: 0.25)

/// The agent's mark: a burst that turns while it works and settles when idle.
struct AgentMark: View {
    var working: Bool
    var size: CGFloat = 16
    var color: Color = agentOrange

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !working || Motion.reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let angle = working && !Motion.reduceMotion ? (t * 70).truncatingRemainder(dividingBy: 360) : 0
            let pulse = working && !Motion.reduceMotion ? 1 + 0.08 * sin(t * 4) : 1
            Image(systemName: "asterisk")
                .font(.system(size: size, weight: .heavy))
                .foregroundStyle(color)
                .rotationEffect(.degrees(angle))
                .scaleEffect(pulse)
        }
        .frame(width: size + 4, height: size + 4)
    }
}

/// Small spinning arc for "working".
private struct AgentSpinner: View {
    var size: CGFloat = 13

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: Motion.reduceMotion)) { ctx in
            let a = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                .rotationEffect(.degrees(a))
        }
        .frame(width: size, height: size)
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
            Text(elapsed(since, until))
        } else {
            TimelineView(.periodic(from: since, by: 1)) { ctx in
                Text(elapsed(since, ctx.date))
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
                VStack(alignment: .leading, spacing: 8) {
                    header(s)
                    steps(s)
                }
                .padding(.horizontal, size.bottomRadius * 0.8)
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height)
        .animation(Motion.small, value: service.focus)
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
                    if service.liveCount > 1 {
                        Text("+\(service.liveCount - 1)")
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
        let recent = Array(s.steps.suffix(3))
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
