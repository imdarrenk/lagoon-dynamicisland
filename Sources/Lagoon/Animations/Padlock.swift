import SwiftUI

/// A padlock drawn as two parts so it can really unlock: the body stays put
/// while the shackle pops up and turns open on its right leg, the way the
/// iPhone's Dynamic Island unlocks. `open` runs from 0 (shut) to 1 (open) and
/// is animatable, so a spring that overshoots lifts the shackle a little past
/// open before it settles, and a relock mid-swing reverses smoothly.
struct Padlock: View {
    /// A quick lift with a little bounce, like the iPhone's Face ID unlock.
    static let spring = Animation.spring(duration: 0.55, bounce: 0.38)

    var open: CGFloat
    var size: CGFloat

    var body: some View {
        ZStack {
            // Behind the body, so the legs stay hidden inside it.
            Shackle(open: open)
                .stroke(style: StrokeStyle(lineWidth: size * 0.13, lineCap: .round))
            LockBody()
        }
        .frame(width: size, height: size)
    }
}

private struct LockBody: Shape {
    func path(in rect: CGRect) -> Path {
        let s = rect.height
        let body = CGRect(x: rect.midX - s * 0.39, y: rect.minY + s * 0.44, width: s * 0.78, height: s * 0.56)
        return Path(roundedRect: body, cornerRadius: s * 0.15, style: .continuous)
    }
}

private struct Shackle: Shape {
    var open: CGFloat
    var animatableData: CGFloat {
        get { open }
        set { open = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let s = rect.height
        let half = s * 0.2                       // centre line to each leg
        let arcY = rect.minY + s * 0.305         // centre of the arch
        let foot = rect.minY + s * 0.66          // legs end inside the body

        // First the shackle pops straight up, then it turns on its right
        // leg like a door: the arch narrows to edge-on and opens out to the
        // right, ending in the open pose. Past 1 (spring overshoot) the lift
        // keeps going a little before it settles.
        let lift = (max(min(open / 0.4, 1), 0) + max(open - 1, 0) * 1.5) * s * 0.13
        let turn = min(max((open - 0.3) / 0.7, 0), 1.08) * .pi
        // The free leg shortens as it turns, so once open it ends above the
        // body instead of hanging down beside it.
        let freeFoot = foot + (arcY + s * 0.1 - foot) * min(max((open - 0.3) / 0.35, 0), 1)

        var p = Path()
        p.move(to: CGPoint(x: rect.midX - half, y: freeFoot))
        p.addLine(to: CGPoint(x: rect.midX - half, y: arcY))
        p.addArc(center: CGPoint(x: rect.midX, y: arcY), radius: half,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.midX + half, y: foot))

        // The turn seen face on: x scales by cos around the right leg.
        let pivotX = rect.midX + half
        let t = CGAffineTransform(translationX: -pivotX, y: 0)
            .concatenating(CGAffineTransform(scaleX: cos(turn), y: 1))
            .concatenating(CGAffineTransform(translationX: pivotX, y: -lift))
        return p.applying(t)
    }
}
