import AppKit
import QuartzCore
import SwiftUI

/// Six thin audio bars filled with a gradient of two album colours.
///
/// macOS gives apps no audio levels without Screen Recording permission, so
/// the motion is synthesised: per-bar pseudo-random keyframes with a slow
/// "energy" envelope, low bars hitting harder (like bass).
///
/// Efficiency: the bars are plain CALayers animated by looping cubic
/// CAKeyframeAnimations, so the window server interpolates every frame at the
/// display's refresh rate (120 Hz on ProMotion) and the app itself does no
/// per-frame work at all. A SwiftUI-driven version re-laid-out the whole
/// hosting view each frame (~7% CPU); this one is ~0%. Removing the view
/// from the hierarchy (island collapses, other state) stops the animations.
struct AudioVisualiser: View {
    var isPlaying: Bool
    var color: Color
    var color2: Color? = nil
    var bars = 6
    var barWidth: CGFloat = 2
    var spacing: CGFloat = 2
    var height: CGFloat = 14

    var body: some View {
        VisualiserBars(isPlaying: isPlaying, color: NSColor(color), color2: NSColor(color2 ?? color), bars: bars,
                       barWidth: barWidth, spacing: spacing, height: height)
            .frame(width: CGFloat(bars) * barWidth + CGFloat(bars - 1) * spacing, height: height)
            // Paused: settles a touch smaller, alongside the artwork.
            .scaleEffect(isPlaying ? 1 : Motion.pausedScale)
            .animation(Motion.expand, value: isPlaying)
            .accessibilityHidden(true)
    }
}

private struct VisualiserBars: NSViewRepresentable {
    let isPlaying: Bool
    let color: NSColor
    let color2: NSColor
    let bars: Int
    let barWidth: CGFloat
    let spacing: CGFloat
    let height: CGFloat

    func makeNSView(context: Context) -> VisualiserLayerView {
        VisualiserLayerView(bars: bars, barWidth: barWidth, spacing: spacing, height: height)
    }

    func updateNSView(_ v: VisualiserLayerView, context: Context) {
        v.update(isPlaying: isPlaying && !Motion.reduceMotion, still: Motion.reduceMotion && isPlaying,
                 colors: (color, color2))
    }
}

final class VisualiserLayerView: NSView {
    private let barWidth: CGFloat
    private let spacing: CGFloat
    private let barHeight: CGFloat
    private var barLayers: [CALayer] = []
    private var playing: Bool?
    private var still = false
    private var colors: (NSColor, NSColor) = (.white, .white)
    /// The gradient shows through the bars: they live in its mask, so the
    /// colours never move with the bars and nothing is redrawn per frame.
    private let gradient = CAGradientLayer()
    private let barsMask = CALayer()

    /// Keyframes per loop, seconds per keyframe.
    private static let keys = 28
    private static let step = 0.16

    init(bars: Int, barWidth: CGFloat, spacing: CGFloat, height: CGFloat) {
        self.barWidth = barWidth
        self.spacing = spacing
        self.barHeight = height
        super.init(frame: NSRect(x: 0, y: 0,
                                 width: CGFloat(bars) * barWidth + CGFloat(bars - 1) * spacing,
                                 height: height))
        wantsLayer = true
        layer?.masksToBounds = false
        let full = CGRect(x: 0, y: 0, width: frame.width, height: height)
        // Left (album colour) → right (second colour): each bar its own shade.
        gradient.frame = full
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.colors = [NSColor.white.cgColor, NSColor.white.cgColor]
        barsMask.frame = full
        gradient.mask = barsMask
        layer?.addSublayer(gradient)
        for i in 0..<bars {
            let l = CALayer()
            l.cornerRadius = barWidth / 2
            l.cornerCurve = .continuous
            l.bounds = CGRect(x: 0, y: 0, width: barWidth, height: barWidth)
            l.position = CGPoint(x: CGFloat(i) * (barWidth + spacing) + barWidth / 2, y: height / 2)
            l.backgroundColor = NSColor.white.cgColor
            l.actions = ["position": NSNull(), "bounds": NSNull()]  // we animate explicitly
            barsMask.addSublayer(l)
            barLayers.append(l)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // Window server animations survive the view leaving the window; restart
    // them when it comes back (e.g. after the display sleeps).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, playing == true else { return }
        startLoop()
    }

    func update(isPlaying: Bool, still: Bool, colors: (NSColor, NSColor)) {
        if colors != self.colors {
            self.colors = colors
            let new = [colors.0.cgColor, colors.1.cgColor]
            let fade = CABasicAnimation(keyPath: "colors")
            fade.fromValue = gradient.presentation()?.colors ?? gradient.colors
            fade.toValue = new
            fade.duration = 0.5
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            gradient.colors = new
            gradient.add(fade, forKey: "colors")
        }
        guard isPlaying != playing || still != self.still else { return }
        playing = isPlaying
        self.still = still
        if isPlaying { startLoop() } else { settle() }
    }

    private func startLoop() {
        let n = barLayers.count
        for (i, l) in barLayers.enumerated() {
            let values = (0...Self.keys).map { k -> CGFloat in
                // Last key equals the first so the loop is seamless.
                let level = Self.level(bar: i, of: n, key: k % Self.keys)
                return max(barWidth, barHeight * level)
            }
            let anim = CAKeyframeAnimation(keyPath: "bounds.size.height")
            anim.values = values
            anim.calculationMode = .cubic
            anim.duration = Double(Self.keys) * Self.step
            anim.repeatCount = .infinity
            // Stagger bars so they don't move in lockstep.
            anim.timeOffset = Double(i) * 0.37 * Self.step
            anim.isRemovedOnCompletion = false

            // Spring from wherever the bar is into the loop.
            let current = l.presentation()?.bounds.height ?? l.bounds.height
            l.removeAllAnimations()
            l.bounds.size.height = values[0]
            let enter = CASpringAnimation(keyPath: "bounds.size.height")
            enter.fromValue = current
            enter.toValue = values[0]
            enter.damping = 14
            enter.stiffness = 220
            enter.duration = 0.3
            l.add(enter, forKey: "enter")
            anim.beginTime = CACurrentMediaTime() + 0.25
            anim.fillMode = .backwards
            l.add(anim, forKey: "loop")
        }
    }

    /// Paused: bars spring down to dots (or hold a still shape with Reduce Motion).
    private func settle() {
        let rest: [CGFloat] = [0.45, 0.8, 1.0, 0.7, 0.9, 0.5]
        for (i, l) in barLayers.enumerated() {
            let target = still ? barHeight * rest[i % rest.count] : barWidth
            let current = l.presentation()?.bounds.height ?? l.bounds.height
            l.removeAllAnimations()
            l.bounds.size.height = target
            guard !Motion.reduceMotion else { continue }
            let s = CASpringAnimation(keyPath: "bounds.size.height")
            s.fromValue = current
            s.toValue = target
            s.damping = 16
            s.stiffness = 180
            s.duration = s.settlingDuration
            l.add(s, forKey: "settle")
        }
    }

    private static func level(bar i: Int, of bars: Int, key n: Int) -> CGFloat {
        let energy = 0.65 + 0.35 * sin(Double(n) / Double(keys) * 2 * .pi * 2)  // slow swell, loops
        let bass = 1.0 - Double(i) / Double(max(bars, 1)) * 0.35               // lower bars hit harder
        let r = noise(n &* 31 &+ i &* 977)
        return CGFloat(min(1, 0.22 + r * 0.85 * energy * bass))
    }

    /// Cheap deterministic hash → 0…1.
    private static func noise(_ n: Int) -> Double {
        var x = UInt64(bitPattern: Int64(n)) &* 0x9E37_79B9_7F4A_7C15
        x ^= x >> 31
        x &*= 0xBF58_476D_1CE4_E5B9
        x ^= x >> 29
        return Double(x % 10_000) / 10_000
    }
}
