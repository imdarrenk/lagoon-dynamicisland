import AppKit
import SwiftUI

let agentOrange = Color(red: 0.85, green: 0.47, blue: 0.34)
private let waitAmber = Color(red: 1, green: 0.72, blue: 0.25)

/// The agent's mark: Clawd, the pixel critter. Idle, it stands still.
/// While Claude works it acts out scenes (hop, think, walk, run, moonwalk,
/// spin, magic, levitate, dance, type, wave, chat), in a fresh order each
/// time work starts, with a life of its own in between: blinks, happy ^ ^
/// eyes, glances, and a sway that shades the side turned away.
///
/// The scenes and pose vocabulary are adapted from clawd-actor by Brian
/// Huang (MIT), redrawn for square pixels and without props, which would
/// be too small to read beside the notch.
struct AgentMark: View {
    var working: Bool
    /// Just finished: a victory dance instead of standing still.
    var done = false
    /// Needs you: it hops and waves to get your attention.
    var waiting = false
    var size: CGFloat = 16
    var color: Color = agentOrange

    /// New each time work starts, so each run picks a different routine.
    private let seed = State(initialValue: Int.random(in: 0..<1_000_000))
    /// When it finished or started waiting, so the dance starts from the top.
    private let doneAt = State(initialValue: Date.now)

    static let fps = 6.0
    /// Frames per scene: 3 seconds.
    static let sceneLength = 18

    /// Screen points per critter pixel, kept to half points so edges stay
    /// sharp on Retina.
    private var unit: CGFloat { max(1, (size / 8.5 * 2).rounded(.down) / 2) }

    var body: some View {
        Group {
            if (working || done || waiting) && !Motion.reduceMotion {
                TimelineView(.periodic(from: .now, by: 1 / Self.fps)) { ctx in
                    let f = Int(ctx.date.timeIntervalSinceReferenceDate * Self.fps)
                    if waiting {
                        critter(Critter.pose(.nudge, max(0, Int(ctx.date.timeIntervalSince(doneAt.wrappedValue) * Self.fps))))
                    } else if done {
                        // Counted from when it finished, so it opens on the jump.
                        critter(Critter.pose(.victory, max(0, Int(ctx.date.timeIntervalSince(doneAt.wrappedValue) * Self.fps))))
                    } else {
                        critter(Critter.pose(Self.scene(seed.wrappedValue, f / Self.sceneLength), f))
                    }
                }
            } else {
                critter(Critter.Pose(eyes: .open, legs: .stand, shade: .front))
            }
        }
        .frame(width: unit * CGFloat(Critter.cols), height: unit * CGFloat(Critter.rows))
        .onChange(of: working) { _, now in
            if now { seed.wrappedValue = Int.random(in: 0..<1_000_000) }
        }
        .onChange(of: done) { _, now in
            if now { doneAt.wrappedValue = .now }
        }
        .onChange(of: waiting) { _, now in
            if now { doneAt.wrappedValue = .now }
        }
        .accessibilityHidden(true)
    }

    /// Props spill past the frame: the canvas is four pixels wider and
    /// two taller, centred on it, without changing the layout.
    private func critter(_ p: Critter.Pose) -> some View {
        let unit = unit
        return Canvas { ctx, sz in
            Critter.draw(p, in: &ctx, size: sz, unit: unit, color: color)
        }
        .frame(width: unit * CGFloat(Critter.cols + 8), height: unit * CGFloat(Critter.rows + 2))
    }

    /// The scene for slot k: a hash of the run's seed, never the same
    /// scene twice in a row.
    static func scene(_ seed: Int, _ k: Int) -> Critter.Scene {
        let all = Critter.Scene.routine
        func pick(_ k: Int) -> Int {
            var h = UInt64(truncatingIfNeeded: seed) &+ UInt64(truncatingIfNeeded: k) &* 0x9E37_79B9_7F4A_7C15
            h ^= h >> 31; h &*= 0xBF58_476D_1CE4_E5B9; h ^= h >> 29
            return Int(h % UInt64(all.count))
        }
        var m = pick(k)
        if k > 0, m == pick(k - 1) { m = (m + 1) % all.count }
        return all[m]
    }
}

/// Clawd on a 16 × 10 grid of square pixels: an 8 × 6 body with two-pixel
/// arms and four legs, two columns of room each side to wander, and a row
/// above for hops.
enum Critter {
    static let cols = 16, rows = 10

    enum Eyes { case open, blink, smile, left, right }
    /// Which arm is raised a pixel.
    enum Arms { case down, up, left, right }
    enum Legs { case stand, a, b, curl, tuck }
    /// The side turned away from us, in shadow.
    enum Shade { case left, right, front }

    struct Pose {
        var x = 0
        /// 1 hops a row up; -1 squashes flat, legs out of sight.
        var lift = 0
        var eyes: Eyes? = nil
        var arms: Arms = .down
        var legs: Legs? = nil
        var shade: Shade? = nil
        /// What it's doing, for its props, and the frame it's on.
        var scene: Scene? = nil
        var t = 0
    }

    enum Scene: CaseIterable {
        case idle, think, walk, run, moonwalk, spin, magic, levitate, dance, type, wave, say
        /// Played when a turn finishes, never picked at random.
        case victory
        /// Played while it needs you, never picked at random.
        case nudge
        static let routine = allCases.filter { $0 != .victory && $0 != .nudge }
    }

    // MARK: Scenes

    static func pose(_ scene: Scene, _ t: Int) -> Pose {
        var p = Pose(scene: scene, t: t)
        switch scene {
        case .idle:
            // A little hop, a squashed landing, a happy face.
            let q = t % 24
            p.lift = q == 10 ? 1 : (q == 11 || q == 12) ? -1 : 0
            if q >= 9 && q <= 16 { p.eyes = .smile }
        case .think:
            p.arms = t % 16 < 8 ? .down : .right
            p.eyes = t % 16 < 8 ? .left : .right
            if t % 16 == 12 { p.eyes = .blink }
        case .walk:
            let right = goingRight(t, 4)
            p.x = pingPong(t, 4) - 2
            p.legs = t % 2 == 0 ? .a : .b
            p.arms = t % 2 == 0 ? .left : .right
            facing(&p, t, right)
        case .run:
            let right = goingRight(t * 2, 4)
            p.x = pingPong(t * 2, 4) - 2
            p.legs = t % 2 == 0 ? .a : .b
            p.lift = t % 4 == 0 ? 1 : 0
            p.arms = t % 2 == 0 ? .left : .right
            facing(&p, t, right)
        case .moonwalk:
            // Gliding backwards: it faces away from where it goes.
            let right = goingRight(t, 4)
            p.x = 2 - pingPong(t, 4)
            p.legs = t % 2 == 0 ? .a : .b
            p.arms = .right
            facing(&p, t, right)
        case .spin:
            p.x = t % 2
            p.arms = [.left, .up, .right, .down][t % 4]
            p.shade = [Shade.left, .front, .right, .front][t % 4]
        case .magic:
            p.arms = .up
            p.lift = t % 8 < 4 ? 1 : 0
            p.eyes = t % 8 < 4 ? .smile : nil
        case .levitate:
            p.lift = 1
            p.legs = .tuck
            p.arms = t % 12 < 6 ? .up : .down
        case .dance:
            p.lift = t % 2
            p.arms = t % 4 < 2 ? .left : .right
            p.legs = t % 2 == 0 ? .a : .b
            p.eyes = t % 16 < 10 ? .smile : .open
            p.shade = t % 4 < 2 ? .left : .right
        case .type:
            p.arms = t % 2 == 0 ? .left : .right
            p.eyes = t % 14 == 0 ? .blink : .open
            p.shade = .front
        case .wave:
            p.eyes = t % 12 < 9 ? .smile : .open
            p.arms = t % 4 < 2 ? .up : .down
            p.shade = .front
        case .say:
            p.arms = [.down, .right, .down, .left][(t / 3) % 4]
            p.eyes = t % 18 == 0 ? .blink : .open
            p.shade = .front
        case .nudge:
            // "Hey, hey!": two quick hops waving an arm at you, then a
            // pause with the arm up, waiting.
            let q = t % 12
            p.lift = q == 0 || q == 2 ? 1 : 0
            p.arms = q < 5 ? (q % 2 == 0 ? .right : .down) : .right
            p.legs = p.lift > 0 ? .curl : .stand
            p.eyes = q == 9 ? .blink : .open
            p.shade = .front
        case .victory:
            // Jump for joy, arms thrown up, land with a squash; again.
            let q = t % 6
            p.lift = [0, 1, 1, 0, -1, 0][q]
            p.arms = q >= 1 && q <= 3 ? .up : .down
            p.legs = p.lift > 0 ? .curl : .stand
            p.eyes = .smile
            p.shade = .front
        }
        return p
    }

    private static func pingPong(_ t: Int, _ span: Int) -> Int {
        let q = t % (span * 2)
        return q < span ? q : span * 2 - q
    }
    private static func goingRight(_ t: Int, _ span: Int) -> Bool { t % (span * 2) < span }
    private static func facing(_ p: inout Pose, _ t: Int, _ right: Bool) {
        p.eyes = t % 20 == 0 ? .blink : right ? .right : .left
        p.shade = right ? .left : .right
    }

    /// The face when a scene leaves it alone: mostly content, a blink, a
    /// spell of happy eyes, a look each way.
    private static func face(_ t: Int) -> Eyes {
        let q = t % 56
        if q < 14 { return q == 7 ? .blink : .open }
        if q < 36 { return .smile }
        if q < 40 { return .left }
        if q < 44 { return .right }
        return q == 49 || q == 51 ? .blink : .open
    }
    /// A slow sway: turn one way, face front, turn the other.
    private static func sway(_ t: Int) -> Shade {
        let q = t % 16
        return q < 6 ? .left : q < 8 ? .front : q < 14 ? .right : .front
    }

    // MARK: Drawing

    static func draw(_ p: Pose, in ctx: inout GraphicsContext, size: CGSize, unit: CGFloat, color: Color) {
        let eyes = p.eyes ?? face(frameClock)
        let shade = p.shade ?? sway(frameClock)
        let legs = p.legs ?? (shade == .front ? .curl : .stand)
        let ox = ((size.width - unit * CGFloat(cols)) / 2).rounded() + CGFloat(2 + p.x) * unit
        let oy = ((size.height - unit * CGFloat(rows)) / 2).rounded()
        func px(_ c: CGFloat, _ r: CGFloat, _ w: CGFloat, _ h: CGFloat, _ fill: Color) {
            ctx.fill(Path(CGRect(x: ox + c * unit, y: oy + r * unit, width: w * unit, height: h * unit)),
                     with: .color(fill))
        }
        let shadow = Color.black.opacity(0.22)

        if p.lift < 0 {
            // Squashed: wider, lower, legs out of sight, arms flat.
            px(1, 4, 10, 6, color)
            px(-1, 6, 2, 2, color)
            px(11, 6, 2, 2, color)
            eye(px, eyes, row: 5, left: 3, right: 8)
            props(p, top: 4, px)
            return
        }
        // Standing body on rows 2–7, legs on 8–9; a hop lifts it all a row.
        let top = CGFloat(2 - p.lift)
        px(2, top, 8, 6, color)
        let raiseL = p.arms == .up || p.arms == .left, raiseR = p.arms == .up || p.arms == .right
        // A raised arm reaches up: the shoulder stays, the hand climbs.
        func arm(_ c: CGFloat, _ hand: CGFloat, _ up: Bool) {
            if up {
                px(c, top + 1, 2, 2, color)
                px(hand, top, 1, 1, color)
            } else {
                px(c, top + 2, 2, 2, color)
            }
        }
        arm(0, 0, raiseL)
        arm(10, 11, raiseR)
        let legTop = top + 6
        let cols: [(CGFloat, Bool)]
        switch legs {
        case .stand: cols = [(2, false), (4, false), (7, false), (9, false)]
        case .a: cols = [(2, true), (4, false), (7, false), (9, true)]
        case .b: cols = [(2, false), (4, true), (7, true), (9, false)]
        case .curl: cols = [(3, false), (4, false), (7, false), (8, false)]
        case .tuck: cols = []
        }
        for (c, lifted) in cols { px(c, legTop, 1, lifted ? 1 : 2, color) }
        // Turned a little: the far edge falls into shadow.
        switch shade {
        case .left:
            px(2, top, 1, 6, shadow)
            px(0, top + (raiseL ? 1 : 2), 2, 2, shadow)
            if raiseL { px(0, top, 1, 1, shadow) }
        case .right:
            px(9, top, 1, 6, shadow)
            px(10, top + (raiseR ? 1 : 2), 2, 2, shadow)
            if raiseR { px(11, top, 1, 1, shadow) }
        case .front: break
        }
        eye(px, eyes, row: top + 1, left: 3, right: 8)
        props(p, top: top, px)
    }

    // MARK: Props

    private static let mist = Color.white.opacity(0.45)
    private static let cyan = Color(red: 0.45, green: 0.85, blue: 1)
    private static let gold = Color(red: 1, green: 0.84, blue: 0.35)
    private static let pink = Color(red: 1, green: 0.5, blue: 0.85)
    private static let amber = Color(red: 1, green: 0.72, blue: 0.25)

    /// The bits around Clawd that say what it's up to, after clawd-actor:
    /// a thought bubble, sparkles, music, a keyboard, speech, speed lines.
    /// Columns are the body's own (0–11), so props travel with it.
    private static func props(_ p: Pose, top: CGFloat, _ px: (CGFloat, CGFloat, CGFloat, CGFloat, Color) -> Void) {
        guard let scene = p.scene else { return }
        let t = p.t
        func note(_ c: CGFloat, _ r: CGFloat, _ ink: Color) {
            px(c + 1, r, 1, 3, ink)       // stem
            px(c, r + 2, 2, 1, ink)       // head
            px(c + 2, r, 1, 1, ink)       // flag
        }
        func sparkle(_ c: CGFloat, _ r: CGFloat, _ ink: Color, big: Bool) {
            px(c, r, 1, 1, ink)
            if big {
                px(c - 1, r, 1, 1, ink.opacity(0.5)); px(c + 1, r, 1, 1, ink.opacity(0.5))
                px(c, r - 1, 1, 1, ink.opacity(0.5)); px(c, r + 1, 1, 1, ink.opacity(0.5))
            }
        }
        switch scene {
        case .idle:
            // Dust puffs out on the squashed landing.
            if p.lift < 0 { px(-2, 9, 1, 1, mist); px(13, 9, 1, 1, mist) }
        case .think:
            // A thought bubble growing up and away: · ∘ ○
            let n = (t / 3) % 5
            if n >= 1 { px(12, top, 1, 1, mist) }
            if n >= 2 { px(13, top - 2, 2, 1, mist); px(13, top - 1, 2, 1, mist.opacity(0.6)) }
            if n >= 3 { px(15, top - 3, 3, 1, mist); px(15, top - 2, 3, 1, mist.opacity(0.6)) }
        case .walk:
            // A puff of dust behind the lifted foot.
            if t % 4 == 0 {
                let right = p.shade == .left
                px(right ? -1 : 12, 9, 1, 1, mist)
            }
        case .run:
            // Speed lines behind.
            let right = p.shade == .left
            let c: CGFloat = right ? -4 : 12
            px(c + (t % 2 == 0 ? 0 : 1), top + 2, 3, 1, mist)
            px(c + (t % 2 == 0 ? 1 : 0), top + 4, 3, 1, mist)
        case .moonwalk:
            note(13, CGFloat(-1 + t % 2), cyan)
        case .spin:
            // Swoosh marks either side, swapping each beat.
            let hi = t % 2 == 0
            px(-3, top + (hi ? 1 : 4), 1, 2, mist)
            px(14, top + (hi ? 4 : 1), 1, 2, mist)
        case .magic:
            // Sparkles winking on and off around it.
            let spots: [(CGFloat, CGFloat)] = [(-3, 1), (13, 0), (15, 4), (-2, 5), (14, 7), (-4, 3), (12, -1)]
            let inks = [pink, cyan, gold]
            for i in 0..<3 {
                let s = spots[(i * 3 + t / 2) % spots.count]
                sparkle(s.0, s.1, inks[(i + t / 2) % 3], big: (t + i) % 4 < 2)
            }
        case .levitate:
            // Glints under it where its feet would be.
            let k = CGFloat(t % 3)
            sparkle(2 + k * 2, top + 7, cyan, big: false)
            sparkle(7 - k * 2 + 2, top + 8, cyan.opacity(0.7), big: false)
        case .dance:
            let left = (t / 6) % 2 == 0
            note(left ? -4 : 13, CGFloat(-1 + t % 2), cyan)
        case .type:
            // A keyboard in front, one key lit as it types.
            px(1, top + 5, 10, 2, Color(white: 0.55))
            px(1 + CGFloat((t * 3) % 10), top + 5, 1, 1, .white)
        case .wave:
            // Motion marks by the raised hands.
            if p.arms == .up {
                px(-2, top - 1, 1, 2, mist)
                px(13, top - 1, 1, 2, mist)
            }
        case .nudge:
            // A blinking ! by its head, and marks by the waving hand.
            if t % 12 < 9 {
                px(-3, top - 1, 1, 3, amber)
                px(-3, top + 3, 1, 1, amber)
            }
            if p.arms == .right {
                px(13, top - 1, 1, 2, mist)
                if t % 12 < 5 { px(14, top + 1, 1, 1, mist) }
            }
        case .victory:
            // Confetti falling all around, and a burst at the top of the jump.
            let spots: [CGFloat] = [-4, 13, -2, 15, -1, -3, 14, 12]
            let inks = [pink, cyan, gold, Color(red: 0.5, green: 0.9, blue: 0.5)]
            for (i, c) in spots.enumerated() {
                let r = CGFloat((t + i * 5) % 12 - 1)
                px(c + CGFloat((t / 2 + i) % 2), r, 1, 1, inks[i % inks.count])
            }
            if t % 6 == 1 || t % 6 == 2 {
                sparkle(-1, top - 1, gold, big: true)
                sparkle(12, top - 1, gold, big: true)
            }
        case .say:
            // Speech dots: .  ..  ...
            let n = (t / 2) % 4
            for i in 0..<n { px(12 + CGFloat(i) * 2, top - 2, 1, 1, .white) }
        }
    }

    /// One pixel each. A blink is a thin line at the bottom; happy eyes
    /// are an arch, a thin line with the corners dropped.
    private static func eye(_ px: (CGFloat, CGFloat, CGFloat, CGFloat, Color) -> Void, _ e: Eyes,
                            row: CGFloat, left: CGFloat, right: CGFloat) {
        let ink = Color(red: 0.12, green: 0.12, blue: 0.12)
        for base in [left, right] {
            switch e {
            case .open: px(base, row, 1, 1, ink)
            case .left: px(base - 1, row, 1, 1, ink)
            case .right: px(base + 1, row, 1, 1, ink)
            case .blink: px(base - 0.25, row + 0.66, 1.5, 0.34, ink)
            case .smile:
                px(base - 0.25, row + 0.25, 1.5, 0.34, ink)
                px(base - 0.5, row + 0.5, 0.34, 0.4, ink)
                px(base + 1.16, row + 0.5, 0.34, 0.4, ink)
            }
        }
    }

    /// The idle face and sway run on the same clock as the scenes.
    private static var frameClock: Int { Int(Date().timeIntervalSinceReferenceDate * AgentMark.fps) }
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
            AgentMark(working: s?.phase == .working, done: s?.phase == .done, waiting: s?.needsYou == true, size: 13.5,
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
    /// The sessions' natural height (0 for the empty message), so the
    /// island can fit it.
    var onContentHeight: (CGFloat) -> Void = { _ in }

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
        // Measured at its natural height, not squeezed into the island as
        // it is now: otherwise the island fits what was squeezed and the
        // rest spills over its edge.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
            onContentHeight(service.focus == nil && service.recent.isEmpty ? 0 : h)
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
                    Text("Reading Claude Code’s activity…")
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
            if pct == nil, let tokens = window?.tokens {
                // No reading yet to turn tokens into a share of the limit.
                Text("\(Self.tokenText(tokens)) tokens")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .contentTransition(.numericText(value: Double(tokens)))
                    .frame(height: 13)
                    .animation(Motion.small, value: tokens)
            } else {
            HStack(spacing: 8) {
                Capsule().fill(.white.opacity(0.12))
                    .overlay(alignment: .leading) {
                        GeometryReader { g in
                            Capsule().fill(tint(pct ?? 0))
                                .frame(width: g.size.width * (pct ?? 0) / 100)
                        }
                    }
                    .frame(height: 5)
                Text(pct.map { (window?.estimated == true ? "≈" : "") + "\(Int($0.rounded()))%" } ?? "–")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .contentTransition(.numericText(value: pct ?? 0))
                    .frame(minWidth: 30, alignment: .trailing)
            }
            .animation(Motion.small, value: pct)
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.06)))
        .accessibilityElement(children: .combine)
    }

    static func tokenText(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return "\(n / 1_000)K" }
        return "\(n)"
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
            if session.phase == .done, let summary = session.summary {
                // Why it stopped, in Claude's words.
                Text(summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(3)
                    .lineSpacing(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 7)
                    .transition(.opacity)
            } else if !session.steps.isEmpty {
                steps(session)
            }
        }
    }

    private func header(_ s: AgentSession) -> some View {
        HStack(spacing: 10) {
            // As tall as the title and status together: 2 pt pixels.
            AgentMark(working: s.phase == .working, done: s.phase == .done, waiting: s.needsYou, size: 17,
                      color: s.phase == .done ? .green : agentOrange)
                .frame(width: 38, height: 38)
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
        AgentMark(working: service.focus?.phase == .working, done: service.focus?.phase == .done,
                  waiting: service.focus?.needsYou == true, size: size * 0.36,
                  color: service.focus?.phase == .done ? .green : agentOrange)
    }
}
