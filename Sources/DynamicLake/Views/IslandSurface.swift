import AppKit
import SwiftUI

/// The island's fill. Closed states are solid black so the shape melts into
/// the hardware notch. Expanded turns into glass: opaque black through the
/// notch band, thinning towards the bottom so the blurred desktop shows
/// through, with a light-catching rim and a refracted glow along the lower
/// edge (the "bend" where light passes through the glass).
struct IslandSurface: View {
    let shape: NotchShape
    let glass: Bool
    /// False only while idle (hidden behind the hardware notch).
    let present: Bool
    /// Fraction of the expanded height covered by the notch band (kept opaque).
    let notchFraction: CGFloat

    private var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    var body: some View {
        ZStack {
            // The system glass is mounted the whole time the island is out
            // and only switches between invisible (`.identity`) and clear.
            // It is sized by an animated frame, which glass follows, so it
            // springs open, changes width between tabs and closes with the
            // island. Inserting it late made it pop in at full size.
            if present && !reduceTransparency {
                Color.clear
                    .glassEffect(glass ? .clear : .identity,
                                 in: FittedNotchShape(topRadius: shape.topRadius,
                                                      bottomRadius: shape.bottomRadius))
                    .frame(width: shape.width + shape.topRadius * 2, height: shape.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .steadyGlass()
                    // `.identity` alone still drew a grey slab whenever the
                    // frame moved (peek in/out), and the glass trails the
                    // spring on close: keep it hidden outside the expanded
                    // island and drop it quickly when closing, so the black
                    // shape is the only thing that shrinks.
                    .opacity(glass ? 1 : 0)
                    .animation(glass ? .easeOut(duration: 0.2) : .easeOut(duration: 0.1), value: glass)
                    .allowsHitTesting(false)
            }
            // Smoke gradient, refraction and rim: mounted the whole time the
            // island is out (a removed view freezes at its last size, which
            // left a full-size ghost lingering on close). Fades in with the
            // glass; on close it's held opaque until the black is back over
            // it, so the top never goes see-through and shows the notch.
            if present {
                GlassBody(shape: shape, notchFraction: notchFraction)
                    .animation(glass ? .easeOut(duration: 0.2)
                                     : .linear(duration: 0.01).delay(Motion.glassOutDuration)) {
                        $0.opacity(glass ? 1 : 0)
                    }
            }
            // Black sits on top and clears once the glass is coming in; on
            // collapse it eases back while the island shrinks, so it's solid
            // again by the time the island tucks into the notch. Only the opacity gets this curve:
            // the shape itself keeps riding the island's spring.
            shape.fill(Color.black)
                .animation(glass ? .easeOut(duration: 0.22).delay(0.08) : Motion.glassOut) {
                    $0.opacity(glass ? 0 : 1)
                }
        }
    }
}

private struct GlassBody: View {
    let shape: NotchShape
    let notchFraction: CGFloat

    private var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    var body: some View {
        let n = min(max(notchFraction, 0.05), 0.6)
        ZStack {
            if reduceTransparency {
                shape.fill(Color(white: 0.06))
            } else {
                // Solid black through the upper half (and always the notch
                // band), then one long eased fade into clear glass at the
                // lip. Many smoothstep stops, so there's no visible band
                // where the black gives way.
                shape.fill(LinearGradient(stops: Self.smoke(from: max(n, 0.42)),
                                          startPoint: .top, endPoint: .bottom))
                refraction
            }
            rim
        }
        .compositingGroup()
        .allowsHitTesting(false)
    }

    /// Black → clear, eased: opacity 1 down to 0.06 between `start` and the
    /// bottom edge along a smoothstep curve.
    private static func smoke(from start: CGFloat) -> [Gradient.Stop] {
        let steps = 12
        return [.init(color: .black, location: 0)] + (0...steps).map { i in
            let t = CGFloat(i) / CGFloat(steps)
            let eased = t * t * (3 - 2 * t)
            return .init(color: .black.opacity(1 - 0.94 * eased),
                         location: start + (1 - start) * t)
        }
    }

    /// Light bent through the lower lip of the glass: a soft bright band just
    /// inside the bottom edge, plus a faint lens bulge in the middle.
    private var refraction: some View {
        ZStack {
            // Thick glass bends light into a bright band inside the lip...
            shape.stroke(.white.opacity(0.3), lineWidth: 14)
                .blur(radius: 8)
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0.7), .init(color: .white, location: 1),
                ], startPoint: .top, endPoint: .bottom))
            // ...and a crisp specular line right along the edge.
            shape.stroke(.white.opacity(0.4), lineWidth: 2)
                .blur(radius: 1)
                .mask(LinearGradient(stops: [
                    .init(color: .clear, location: 0.7), .init(color: .white, location: 1),
                ], startPoint: .top, endPoint: .bottom))
            Ellipse()
                .fill(RadialGradient(colors: [.white.opacity(0.1), .clear],
                                     center: .center, startRadius: 0, endRadius: 160))
                .frame(height: 80)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .offset(y: 30)
        }
        .clipShape(shape)
        .blendMode(.plusLighter)
    }

    /// Hairline rim, brighter towards the bottom where the glass faces the light.
    private var rim: some View {
        shape.stroke(LinearGradient(stops: [
            .init(color: .white.opacity(0), location: 0),
            .init(color: .white.opacity(0), location: 0.35),
            .init(color: .white.opacity(0.45), location: 1),
        ], startPoint: .top, endPoint: .bottom), lineWidth: 1)
        .clipShape(shape)
        .blendMode(.plusLighter)
    }
}

/// The notch outline filling its rect (body width = rect minus the flares).
private struct FittedNotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set { topRadius = newValue.first; bottomRadius = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        NotchShape(IslandMetrics(width: rect.width - topRadius * 2, height: rect.height,
                                 topRadius: topRadius, bottomRadius: bottomRadius))
            .path(in: rect)
    }
}

struct BehindWindowBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Drop shadow under the island in every state but idle (where it must melt
/// into the hardware notch). Lifts the island off the menu bar and windows. Drawn from the island's own
/// animated shape so it grows and shrinks with the spring, and cut out where
/// the island is, so it never shows through the translucent glass.
struct IslandShadow: View {
    let shape: NotchShape
    let state: IslandState
    let enabled: Bool

    /// Bigger surfaces cast deeper shadows: a tight one for the slim
    /// compact wings, a deep one for the expanded island.
    private var style: (opacity: Double, radius: CGFloat, y: CGFloat) {
        switch state {
        case .idle: (0, 6, 2)
        case .compact: (0.35, 6, 2)
        case .peek: (0.4, 14, 6)
        case .drop, .expanded: (0.5, 22, 10)
        }
    }

    private var visible: Bool { enabled && state != .idle }

    var body: some View {
        let s = style
        shape.fill(Color.black)
            .shadow(color: .black.opacity(s.opacity), radius: s.radius, x: 0, y: s.y)
            .mask(
                Rectangle().padding(-80)
                    .overlay(shape.fill(Color.black).blendMode(.destinationOut))
                    .compositingGroup()
            )
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
