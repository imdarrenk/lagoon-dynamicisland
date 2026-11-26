import AppKit
import SwiftUI

/// The island's fill. Closed states are solid black so the shape melts into
/// the hardware notch. Expanded turns into glass: opaque black through the
/// notch band, thinning towards the bottom so the blurred desktop shows
/// through. The system glass bends the desktop around the lower corners;
/// a faint hairline rim catches the light.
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
            // System glass, sized by a frame. Mounted the whole time the
            // island is out (inserting it late made it pop at full size),
            // but only switched on once the island has settled and cut the
            // frame before a close, so it never trails the spring.
            if present && !reduceTransparency {
                // Frost under the glass: the clear glass bends the desktop
                // but barely blurs it, so text behind read straight through.
                IslandBlurPane(on: glass, cornerRadius: shape.bottomRadius)
                    .frame(width: shape.width, height: shape.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                IslandGlassPane(on: glass, cornerRadius: shape.bottomRadius)
                    .frame(width: shape.width, height: shape.height)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            // Smoke gradient and rim: mounted the whole time the
            // island is out (a removed view freezes at its last size, which
            // left a full-size ghost lingering on close). Shown only while the
            // island is settled; cut the frame before a close starts.
            if present {
                GlassBody(shape: shape, notchFraction: notchFraction)
                    .animation(glass ? .easeOut(duration: 0.2) : nil) {
                        $0.opacity(glass ? 1 : 0)
                    }
            }
            // Black sits on top and clears once the settled glass is in; it
            // snaps back the frame before a close, so only solid black ever
            // morphs (translucent layers lagged the spring as a grey slab).
            shape.fill(Color.black)
                .animation(glass ? .easeOut(duration: 0.22).delay(0.08) : nil) {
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
        // The island only fills the top of the canvas, so every gradient
        // here ends at the island's lip (`k`), not the canvas bottom: ending
        // at the canvas left the whole island inside the solid black band.
        GeometryReader { geo in
            let k = min(shape.height / max(geo.size.height, 1), 1)
            let n = min(max(notchFraction, 0.05), 0.6)
            ZStack {
                if reduceTransparency {
                    shape.fill(Color(white: 0.06))
                } else {
                    // Solid black only through the notch band (so the island
                    // still melts into the hardware notch), then an eased
                    // fade to a light smoke tint, so the content sits on
                    // glass rather than a black slab.
                    shape.fill(LinearGradient(stops: Self.smoke(from: n + 0.04),
                                              startPoint: .top, endPoint: Self.lip(k)))
                }
                rim(k: k)
            }
        }
        .compositingGroup()
        .allowsHitTesting(false)
    }

    /// Tint left at the lip: dark enough that white text and controls stay
    /// readable over a white window (0.02 washed out completely).
    private static let floor: CGFloat = 0.55

    private static func lip(_ k: CGFloat) -> UnitPoint { UnitPoint(x: 0.5, y: k) }

    /// Black → clear: opaque down to `start`, then one long eased fade
    /// (smootherstep, so neither end shows an edge) to nothing at the lip.
    private static func smoke(from start: CGFloat) -> [Gradient.Stop] {
        let steps = 16
        return [.init(color: .black, location: 0)] + (0...steps).map { i in
            let t = CGFloat(i) / CGFloat(steps)
            let eased = t * t * t * (t * (t * 6 - 15) + 10)
            // Squared falloff towards the floor: the black lets go early,
            // then holds as smoked glass rather than clearing.
            let left = 1 - eased
            return .init(color: .black.opacity(Self.floor + (1 - Self.floor) * left * left),
                         location: start + (1 - start) * t)
        }
    }

    /// The glass edge: a crisp bright line where the slab's face meets its
    /// side, a soft glow just inside it, and a faint shadow inside that, so
    /// the edge reads as a thickness. Brighter towards the bottom, where the
    /// glass faces the light; nothing up in the notch band.
    private func rim(k: CGFloat) -> some View {
        let fade = { (top: Double, bottom: Double) in
            LinearGradient(stops: [
                .init(color: .white.opacity(top), location: 0),
                .init(color: .white.opacity(top), location: 0.3),
                .init(color: .white.opacity(bottom), location: 1),
            ], startPoint: .top, endPoint: Self.lip(k))
        }
        return ZStack {
            shape.stroke(Color.black.opacity(0.18), lineWidth: 14)
                .blur(radius: 4)
                .mask(fade(0, 1))
            Group {
                shape.stroke(fade(0, 0.14), lineWidth: 8).blur(radius: 3)
                shape.stroke(fade(0, 0.55), lineWidth: 2.5)
            }
            .blendMode(.plusLighter)
        }
        .clipShape(shape)
    }
}

/// AppKit Liquid Glass behind the island. SwiftUI's glass only samples the
/// window's own content, which is empty behind the island, so it rendered
/// black; this view samples the desktop behind the panel. No ancestor mask
/// (a masked parent kills the backdrop): the rounded rect sits inside the
/// island body, and its rounded top corners hide under the black notch band.
/// Kept mounted and warm; only the wrapper's alpha changes.
private struct IslandGlassPane: NSViewRepresentable {
    static let strength: CGFloat = 0.26
    let on: Bool
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSView {
        let wrap = NSView()
        wrap.wantsLayer = true
        wrap.alphaValue = 0
        // One slab: stacking two doubles the frost, not the bend.
        let g = NSGlassEffectView()
        g.style = .clear
        g.cornerRadius = cornerRadius
        g.autoresizingMask = [.width, .height]
        g.frame = wrap.bounds
        wrap.addSubview(g)
        return wrap
    }

    func updateNSView(_ wrap: NSView, context: Context) {
        for case let g as NSGlassEffectView in wrap.subviews where g.cornerRadius != cornerRadius {
            g.cornerRadius = cornerRadius
        }
        // Full strength: anything less mixes the unbent desktop back in,
        // which reads as a reflection rather than refraction.
        let target: CGFloat = on ? Self.strength : 0
        guard wrap.alphaValue != target else { return }
        if on {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                wrap.animator().alphaValue = Self.strength
            }
        } else {
            // Cut instantly before a close: nothing translucent rides the morph.
            CATransaction.begin(); CATransaction.setDisableActions(true)
            wrap.alphaValue = 0
            CATransaction.commit()
        }
    }
}

/// A behind-window blur of the desktop, the same frame and on/off timing
/// as the glass pane. Rounded on its own layer (no masked ancestor).
private struct IslandBlurPane: NSViewRepresentable {
    /// How much of the frost shows: below 1 lets some of the sharp desktop
    /// through, so the blur reads lighter.
    static let strength: CGFloat = 0.75
    let on: Bool
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.cornerCurve = .continuous
        v.layer?.masksToBounds = true
        v.alphaValue = 0
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        if v.layer?.cornerRadius != cornerRadius { v.layer?.cornerRadius = cornerRadius }
        let target: CGFloat = on ? Self.strength : 0
        guard v.alphaValue != target else { return }
        if on {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                v.animator().alphaValue = Self.strength
            }
        } else {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            v.alphaValue = 0
            CATransaction.commit()
        }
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
