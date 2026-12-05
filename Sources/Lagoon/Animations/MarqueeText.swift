import SwiftUI

/// Single-line text that scrolls when it does not fit: pause, glide to the
/// end, pause, glide back. Fade masks at both edges while it overflows.
/// Static text (no timeline at all) when it fits.
struct MarqueeText: View {
    let text: String
    var font: Font = .system(size: 13, weight: .semibold)
    var lineHeight: CGFloat = 17
    var color: Color = .white
    /// Points per second.
    var speed: Double = 30
    var pause: Double = 1.8

    // Plain `State` values: the CLT toolchain has no SwiftUI macro plugin.
    private let textWidth = State(initialValue: CGFloat(0))
    private let start = State(initialValue: Date())

    private let fade: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let overflow = textWidth.wrappedValue - geo.size.width
            if overflow > 1, !Motion.reduceMotion {
                TimelineView(.animation(minimumInterval: 1 / 60)) { ctx in
                    let travel = overflow + fade
                    let x = offset(at: ctx.date, overflow: travel)
                    label
                        .offset(x: -x)
                        .frame(width: geo.size.width, alignment: .leading)
                        // Fade only the edge text is actually hidden behind,
                        // so the first letters are crisp while at rest.
                        .mask(edgeMask(leading: min(x, fade), trailing: min(travel - x, fade)))
                }
            } else {
                label
                    .frame(width: geo.size.width, alignment: .leading)
                    .truncationMode(.tail)
            }
        }
        .frame(height: lineHeight)
        .background(measure)
        .onChange(of: text) { _, _ in start.wrappedValue = Date() }
        .accessibilityLabel(text)
    }

    private var label: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var measure: some View {
        label.hidden().background(
            GeometryReader { g in
                Color.clear
                    .onAppear { textWidth.wrappedValue = g.size.width }
                    .onChange(of: g.size.width) { _, w in textWidth.wrappedValue = w }
            }
        )
    }

    private func edgeMask(leading: CGFloat, trailing: CGFloat) -> some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: max(leading, 0))
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: max(trailing, 0))
        }
    }

    /// Ping-pong with smoothstep easing on each glide.
    private func offset(at date: Date, overflow: CGFloat) -> CGFloat {
        let travel = max(Double(overflow) / speed, 0.4)
        let cycle = (pause + travel) * 2
        let t = date.timeIntervalSince(start.wrappedValue).truncatingRemainder(dividingBy: cycle)
        let p: Double
        switch t {
        case ..<pause: p = 0
        case ..<(pause + travel): p = ease((t - pause) / travel)
        case ..<(pause * 2 + travel): p = 1
        default: p = 1 - ease((t - pause * 2 - travel) / travel)
        }
        return overflow * p
    }

    private func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }
}
