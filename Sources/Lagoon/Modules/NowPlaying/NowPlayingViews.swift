import SwiftUI

// MARK: - Artwork

/// Album art with the track-change animation: the old cover slides out to the
/// left and fades, the new one comes in from the right with a slight
/// flip-like rotation. Shared by compact, peek and expanded (via
/// matchedGeometryEffect, so it flies between them when the island morphs).
struct ArtworkView: View {
    @ObservedObject var service: NowPlayingService
    var size: CGFloat
    var corner: CGFloat

    var body: some View {
        ZStack {
            ArtworkTile(image: service.artwork, accent: service.accent, size: size, corner: corner)
                .id(service.artworkID ?? "none")
                .transition(.trackChange(distance: size * 0.55))
        }
        .frame(width: size, height: size)
    }
}

private struct ArtworkTile: View {
    let image: NSImage?
    let accent: Color
    let size: CGFloat
    let corner: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                // No art: neutral grey, like Music's own placeholder.
                LinearGradient(colors: [Color(white: 0.36), Color(white: 0.22)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: size * 0.42, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                    )
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
    }
}

private struct TrackChangeModifier: ViewModifier {
    var x: CGFloat
    var angle: Double
    var opacity: Double
    var scale: CGFloat

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .scaleEffect(scale)
            .offset(x: x)
            .opacity(opacity)
    }
}

extension AnyTransition {
    static func trackChange(distance: CGFloat) -> AnyTransition {
        if Motion.reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: TrackChangeModifier(x: distance, angle: -38, opacity: 0, scale: 0.88),
                                 identity: TrackChangeModifier(x: 0, angle: 0, opacity: 1, scale: 1)),
            removal: .modifier(active: TrackChangeModifier(x: -distance, angle: 30, opacity: 0, scale: 0.88),
                               identity: TrackChangeModifier(x: 0, angle: 0, opacity: 1, scale: 1))
        )
    }
}

/// Soft halo in the album colour that breathes while playing and fades when paused.
struct ArtworkGlow: View {
    var color: Color
    var isPlaying: Bool
    var size: CGFloat
    var corner: CGFloat

    var body: some View {
        let base = RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(color)
            .frame(width: size, height: size)
            .blur(radius: size * 0.24)
        Group {
            if isPlaying && !Motion.reduceMotion {
                base.phaseAnimator([false, true]) { view, up in
                    view.scaleEffect(up ? 1.1 : 0.98).opacity(up ? 0.62 : 0.42)
                } animation: { _ in
                    .spring(response: 1.6, dampingFraction: 1)
                }
            } else {
                base.opacity(isPlaying ? 0.5 : 0)
            }
        }
        .animation(Motion.expand, value: isPlaying)
        .allowsHitTesting(false)
    }
}

// MARK: - Shared artwork

/// One album cover for every state. It moves and resizes with the island's
/// spring, so hovering / expanding visibly carries the small wing cover out
/// into the big one (and back), instead of cross-fading two separate images.
/// The state views leave an empty slot where it lands.
struct FlyingArtwork: View {
    @ObservedObject var service: NowPlayingService
    @ObservedObject var controller: IslandController

    private struct Slot: Equatable {
        var x: CGFloat      // centre, relative to the canvas centre
        var top: CGFloat
        var size: CGFloat
        var corner: CGFloat
        var visible: Bool
        var raised: Bool    // expanded: soft shadow
    }

    private var slot: Slot {
        let l = controller.layout
        let state = controller.state
        func compact(_ v: Bool) -> Slot {
            let p = l.compactArtInset, s = l.compactHeight - p * 2
            return Slot(x: -l.compact.width / 2 + l.compactSideInset + s / 2, top: p - l.compactContentLift, size: s,
                        corner: IslandLayout.concentric(l.compact.bottomRadius, inset: p), visible: v, raised: false)
        }
        guard service.hasTrack else { return compact(false) }
        switch state {
        case .idle, .drop:
            return compact(false)
        case .compact:
            // Grows with the hover switcher, like the rest of the wing content
            // (which is scaled from the canvas top-centre).
            var c = compact(controller.primary?.id == .nowPlaying)
            let k = controller.switcherContentScale
            c.x *= k; c.top *= k; c.size *= k; c.corner *= k
            return c
        case .peek:
            let p = l.peekSideInset, s: CGFloat = 32
            return Slot(x: -l.peek.width / 2 + p + s / 2, top: l.peekRowCenter - s / 2, size: s,
                        corner: 9,
                        visible: controller.peekActivity == .nowPlaying, raised: false)
        case .expanded:
            let p = l.expandedInset + l.nowPlayingSideInset, s = l.expandedArtSize
            return Slot(x: -controller.expandedWidth / 2 + p + s / 2, top: l.expandedContentTop, size: s,
                        corner: 14,
                        // The lock panel takes over the expanded island.
                        visible: controller.selectedTab == .nowPlaying && !controller.showsLockPanel,
                        raised: true)
        }
    }

    var body: some View {
        let s = slot
        ArtworkView(service: service, size: s.size, corner: s.corner)
            .shadow(color: .black.opacity(s.raised ? 0.35 : 0), radius: 8, y: 3)
            .scaleEffect((s.visible ? 1 : 0.6) * (service.isPlaying ? 1 : Motion.pausedScale))
            .animation(Motion.expand, value: service.isPlaying)
            .opacity(s.visible ? 1 : 0)
            .blur(radius: s.visible ? 0 : 4)
            .offset(x: s.x, y: s.top)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(Motion.expand, value: s)
            .allowsHitTesting(s.visible && s.raised)
            .onTapGesture { service.openSourceApp() }
            .accessibilityHidden(true)
    }
}

/// One waveform for every state, the artwork's partner on the trailing side:
/// it rides the same spring from the right wing out to the peek row and the
/// expanded header (and back). Built once at the tallest height and squashed
/// vertically per state, so the bars keep their width and never rebuild.
struct FlyingVisualiser: View {
    @ObservedObject var service: NowPlayingService
    @ObservedObject var controller: IslandController

    static let width: CGFloat = 22   // 6 bars × 2pt + 5 gaps × 2pt
    private static let baseHeight: CGFloat = 18

    private struct Slot: Equatable {
        var x: CGFloat      // centre, relative to the canvas centre
        var y: CGFloat      // centre, from the canvas top
        var height: CGFloat
        var visible: Bool
    }

    private var slot: Slot {
        let l = controller.layout
        let w = Self.width
        func compact(_ v: Bool) -> Slot {
            let h = l.compactHeight, art = h - l.compactArtInset * 2
            return Slot(x: l.compact.width / 2 - l.compactSideInset - art / 2,
                        y: h / 2 - l.compactContentLift, height: h * 0.42, visible: v)
        }
        guard service.hasTrack else { return compact(false) }
        switch controller.state {
        case .idle, .drop:
            return compact(false)
        case .compact:
            var c = compact(controller.primary?.id == .nowPlaying)
            let k = controller.switcherContentScale
            c.x *= k; c.y *= k; c.height *= k
            return c
        case .peek:
            let p = l.peekSideInset
            return Slot(x: l.peek.width / 2 - p - w / 2, y: l.peekRowCenter, height: 14,
                        visible: controller.peekActivity == .nowPlaying)
        case .expanded:
            let p = l.expandedInset + l.nowPlayingSideInset
            return Slot(x: controller.expandedWidth / 2 - p - 13,
                        y: l.expandedContentTop + l.expandedArtSize / 2, height: Self.baseHeight,
                        visible: controller.selectedTab == .nowPlaying && !controller.showsLockPanel)
        }
    }

    var body: some View {
        let s = slot
        AudioVisualiser(isPlaying: service.isPlaying, color: service.accent,
                        color2: service.accent2, height: Self.baseHeight)
            .scaleEffect(x: s.visible ? 1 : 0.6, y: (s.visible ? 1 : 0.6) * s.height / Self.baseHeight)
            .opacity(s.visible ? 1 : 0)
            .blur(radius: s.visible ? 0 : 3)
            .offset(x: s.x, y: s.y - Self.baseHeight / 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .animation(Motion.expand, value: s)
            .allowsHitTesting(false)
    }
}

// MARK: - Compact

/// Compact wings: art in the left wing, visualiser in the right.
struct NowPlayingCompactView: View {
    @ObservedObject var service: NowPlayingService
    let layout: IslandLayout
    let namespace: Namespace.ID

    var body: some View {
        let h = layout.compactHeight
        // Same inset from the island's side and bottom edge, so the art's
        // corner runs parallel to the island's bottom corner.
        let p = layout.compactArtInset
        let art = h - p * 2
        HStack(spacing: 0) {
            // The art itself is drawn by `FlyingArtwork` at this spot.
            Color.clear.frame(width: art, height: art)
                .padding(.leading, layout.compactSideInset)
                .frame(width: layout.wingWidth, height: h, alignment: .leading)

            Color.clear.frame(width: layout.notch.width, height: h)

            // Mirrors the art: `FlyingVisualiser` is centred in the same
            // square on the right.
            Color.clear.frame(width: art, height: h)
                .padding(.trailing, layout.compactSideInset)
                .frame(width: layout.wingWidth, height: h, alignment: .trailing)
        }
        .frame(width: layout.compact.width, height: h)
    }
}

// MARK: - Peek

/// "Track changed": a short drop-down with art, title and artist.
struct NowPlayingPeekView: View {
    @ObservedObject var service: NowPlayingService
    let layout: IslandLayout
    let namespace: Namespace.ID

    var body: some View {
        let width = layout.peek.width
        let p = layout.peekSideInset
        let art: CGFloat = 32
        VStack(spacing: 0) {
            Color.clear.frame(height: layout.notch.height)
            HStack(spacing: 12) {
                Color.clear.frame(width: art, height: art)  // FlyingArtwork
                VStack(alignment: .leading, spacing: 1) {
                    MarqueeText(text: service.snapshot?.title ?? "",
                                font: .system(size: 13, weight: .semibold), lineHeight: 16)
                    MarqueeText(text: service.snapshot?.artist ?? "",
                                font: .system(size: 11.5, weight: .regular), lineHeight: 14,
                                color: .white.opacity(0.55))
                }
                Color.clear.frame(width: FlyingVisualiser.width, height: 14)  // FlyingVisualiser
            }
            .padding(.horizontal, p)
            .frame(height: layout.peekRow - 14)
            Spacer(minLength: 0)
        }
        .frame(width: width, height: layout.peek.height)
    }
}

// MARK: - Expanded

struct NowPlayingExpandedView: View {
    @ObservedObject var service: NowPlayingService
    let layout: IslandLayout
    let namespace: Namespace.ID
    private let titleHover = State(initialValue: false)

    var body: some View {
        let art = layout.expandedArtSize
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                ZStack {
                    ArtworkGlow(color: service.accent, isPlaying: service.isPlaying, size: art, corner: 14)
                    Color.clear  // FlyingArtwork draws the cover here.
                }
                .frame(width: art, height: art)
                .onTapGesture { service.openSourceApp() }

                VStack(alignment: .leading, spacing: 2) {
                    MarqueeText(text: service.snapshot?.title ?? "",
                                font: .system(size: 17, weight: .semibold), lineHeight: 22)
                    MarqueeText(text: subtitle, font: .system(size: 15), lineHeight: 19,
                                color: .white.opacity(0.5))
                }
                // Like the artwork: click the title or artist to go to the
                // app that's playing.
                .contentShape(Rectangle())
                .opacity(titleHover.wrappedValue ? 0.8 : 1)
                .animation(Motion.small, value: titleHover.wrappedValue)
                .onHover { titleHover.wrappedValue = $0 }
                .onTapGesture { service.openSourceApp() }
                Color.clear.frame(width: 26, height: 18)  // FlyingVisualiser
            }
            .frame(height: art)
            Spacer(minLength: 10)
            ProgressScrubber(service: service, inline: true)
            Spacer(minLength: 8)
            TransportControls(service: service)
        }
        .padding(.horizontal, layout.nowPlayingSideInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var subtitle: String { service.snapshot?.artist ?? "" }
}

/// Elapsed / remaining with a draggable bar that thickens on hover.
struct ProgressScrubber: View {
    @ObservedObject var service: NowPlayingService
    /// Times on either side of the bar instead of underneath.
    var inline = false

    private let dragFraction = State<CGFloat?>(initialValue: nil)
    private let hovering = State(initialValue: false)

    var body: some View {
        let dragging = dragFraction.wrappedValue != nil
        TimelineView(.animation(minimumInterval: 0.25, paused: !service.isPlaying || dragging)) { ctx in
            let duration = service.snapshot?.duration ?? 0
            let live = service.snapshot?.elapsed(at: ctx.date) ?? 0
            let elapsed = dragFraction.wrappedValue.map { Double($0) * duration } ?? live
            let fraction = duration > 0 ? CGFloat(elapsed / duration) : 0
            let thick = hovering.wrappedValue || dragging

            let bar = GeometryReader { g in
                    let h: CGFloat = dragging ? 10 : thick ? 7 : 5
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.16))
                        Capsule().fill(inline ? service.accent.opacity(thick ? 1 : 0.85) : .white.opacity(thick ? 1 : 0.85))
                            .frame(width: max(h, g.size.width * min(max(fraction, 0), 1)))
                            .animation(dragging ? .interactiveSpring(response: 0.2, dampingFraction: 0.86) : nil,
                                       value: fraction)
                    }
                    .frame(height: h)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                guard duration > 0 else { return }
                                dragFraction.wrappedValue = min(max(v.location.x / g.size.width, 0), 1)
                            }
                            .onEnded { _ in
                                if let f = dragFraction.wrappedValue, duration > 0 {
                                    Haptics.tap()
                                    service.seek(to: Double(f) * duration)
                                }
                                dragFraction.wrappedValue = nil
                            }
                    )
                }
                .frame(height: 12)
                .animation(Motion.small, value: thick)
                .animation(Motion.small, value: dragging)
                .onHover { hovering.wrappedValue = $0 }
            let left = Text(Self.format(elapsed))
            let right = Text(duration > 0 ? "-" + Self.format(max(0, duration - elapsed)) : "--:--")

            Group {
                if inline {
                    HStack(spacing: 10) {
                        left.frame(minWidth: 34, alignment: .leading)
                        bar
                        right.frame(minWidth: 38, alignment: .trailing)
                    }
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                } else {
                    VStack(spacing: 5) {
                        bar
                        HStack { left; Spacer(); right }
                            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    }
                }
            }
            .foregroundStyle(.white.opacity(dragging ? 0.9 : 0.45))
            .animation(Motion.small, value: dragging)
            .opacity(duration > 0 ? 1 : 0.5)
        }
    }

    static func format(_ t: TimeInterval) -> String {
        let s = Int(t.rounded(.down))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}

struct TransportControls: View {
    @ObservedObject var service: NowPlayingService

    var body: some View {
        let s = service.snapshot
        let shuffleOn = s?.shuffle?.isOn ?? false
        let repeatMode = s?.repeatMode ?? .off

        HStack(spacing: 0) {
            TransportButton(symbol: "shuffle", size: 17,
                            tint: shuffleOn ? service.accent : .white.opacity(0.5),
                            label: "Shuffle", feel: .bounce) { service.toggleShuffle() }
            Spacer(minLength: 4)
            TransportButton(symbol: "backward.fill", size: 22, label: "Previous",
                            feel: .skip(-1)) { service.previous() }
            Spacer(minLength: 4)
            PlayPauseButton(service: service)
            Spacer(minLength: 4)
            TransportButton(symbol: "forward.fill", size: 22, label: "Next",
                            feel: .skip(1)) { service.next() }
            Spacer(minLength: 4)
            TransportButton(symbol: repeatMode == .one ? "repeat.1" : "repeat", size: 17,
                            tint: repeatMode == .off ? .white.opacity(0.5) : service.accent,
                            label: "Repeat", feel: .bounce) { service.cycleRepeat() }
            Spacer(minLength: 4)
            if service.showsSave {
                TransportButton(symbol: service.isSaved ? "checkmark.circle.fill" : "plus.circle", size: 17,
                                tint: service.isSaved ? service.accent : .white.opacity(0.5),
                                label: service.saveDestination?.label(saved: service.isSaved) ?? "Save",
                                feel: .bounce) { service.toggleSave() }
                    .onAppear { service.refreshSavedState() }
            } else {
                AirPlayPicker()
                    .frame(width: 26, height: 26)
                    .opacity(0.6)
                    .help("Audio Output")
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 38)
        .onAppear { service.refreshModes() }
    }
}

/// What a click looks like: skips lunge the way they go, toggles bounce.
private enum TransportFeel: Equatable {
    case skip(CGFloat)  // -1 previous, +1 next
    case bounce
}

/// One frame of a click: the symbol's nudge and squash, and the soft
/// highlight blooming behind it.
private struct ClickFrame {
    var x: CGFloat = 0
    var scale: CGFloat = 1
    var glow: Double = 0
    var glowScale: CGFloat = 0.6
}

private struct TransportButton: View {
    let symbol: String
    let size: CGFloat
    var tint: Color = .white
    let label: String
    let feel: TransportFeel
    let action: () -> Void

    // Counts clicks; each one replays the animation, even mid-flight.
    private let taps = State(initialValue: 0)

    private var skipDirection: CGFloat {
        if case .skip(let dir) = feel { return dir }
        return 0
    }

    var body: some View {
        Button {
            taps.wrappedValue += 1
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(tint)
                .symbolEffect(.bounce, options: .speed(1.4), value: feel == .bounce ? taps.wrappedValue : 0)
                .keyframeAnimator(initialValue: ClickFrame(), trigger: taps.wrappedValue) { content, f in
                    content
                        .offset(x: f.x)
                        .scaleEffect(f.scale)
                        .background {
                            Circle()
                                .fill(.white.opacity(0.16))
                                .frame(width: 34, height: 34)
                                .scaleEffect(f.glowScale)
                                .opacity(f.glow)
                        }
                } keyframes: { _ in
                    KeyframeTrack(\.x) {
                        SpringKeyframe(7 * skipDirection, duration: 0.12, spring: .snappy)
                        SpringKeyframe(0, duration: 0.4, spring: .bouncy)
                    }
                    KeyframeTrack(\.scale) {
                        SpringKeyframe(skipDirection == 0 ? 1 : 0.86, duration: 0.1, spring: .snappy)
                        SpringKeyframe(1, duration: 0.4, spring: .bouncy)
                    }
                    KeyframeTrack(\.glow) {
                        LinearKeyframe(1, duration: 0.08)
                        LinearKeyframe(1, duration: 0.12)
                        CubicKeyframe(0, duration: 0.35)
                    }
                    KeyframeTrack(\.glowScale) {
                        SpringKeyframe(1, duration: 0.2, spring: .snappy)
                        SpringKeyframe(1.15, duration: 0.35, spring: .smooth)
                    }
                }
                .frame(width: 36, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle())
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Play/Pause: the glass button squashes and springs back as the symbol
/// swaps, so the state change lands with a physical "click".
private struct PlayPauseButton: View {
    @ObservedObject var service: NowPlayingService
    private let taps = State(initialValue: 0)

    var body: some View {
        Button {
            taps.wrappedValue += 1
            service.togglePlayPause()
        } label: {
            Image(systemName: service.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 20, weight: .semibold))
                .contentTransition(.symbolEffect(.replace.downUp))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background { GlassCircle() }
                .contentShape(Circle())
                .keyframeAnimator(initialValue: CGFloat(1), trigger: taps.wrappedValue) { content, s in
                    content.scaleEffect(s)
                } keyframes: { _ in
                    SpringKeyframe(0.84, duration: 0.1, spring: .snappy)
                    SpringKeyframe(1.06, duration: 0.18, spring: .snappy)
                    SpringKeyframe(1, duration: 0.35, spring: .bouncy)
                }
        }
        .buttonStyle(IslandButtonStyle())
        .accessibilityLabel(service.isPlaying ? "Pause" : "Play")
    }
}

// MARK: - Split bubble

/// Now playing as the secondary activity: a round art bubble.
struct NowPlayingBubbleView: View {
    @ObservedObject var service: NowPlayingService
    let size: CGFloat

    var body: some View {
        // Art inset by 3pt and rounded to match, so it sits concentric with
        // the pill's round ends.
        HStack(spacing: 5) {
            ArtworkView(service: service, size: size - 6, corner: (size - 6) / 2)
            AudioVisualiser(isPlaying: service.isPlaying, color: service.accent,
                            color2: service.accent2, bars: 4, height: (size * 0.4).rounded())
        }
        .padding(.leading, 3)
        .padding(.trailing, 9)
    }
}
