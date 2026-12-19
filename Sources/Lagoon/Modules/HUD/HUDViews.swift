import SwiftUI

extension HUDKind {
    func symbol(level: Float, muted: Bool) -> String {
        switch self {
        case .volume:
            if muted || level <= 0.001 { return "speaker.slash.fill" }
            if level < 0.34 { return "speaker.wave.1.fill" }
            if level < 0.67 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        case .brightness:
            return level < 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .keyboard:
            return level <= 0.001 ? "light.min" : "light.max"
        }
    }

    var label: String {
        switch self {
        case .volume: "Volume"
        case .brightness: "Brightness"
        case .keyboard: "Keyboard Brightness"
        }
    }
}

/// Icon that swaps (with the replace symbol effect) as the level changes.
struct HUDIcon: View {
    @ObservedObject var hud: HUDService
    var size: CGFloat = 13

    var body: some View {
        Image(systemName: hud.kind.symbol(level: hud.level, muted: hud.muted))
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(.white.opacity(hud.muted ? 0.6 : 1))
            .contentTransition(.symbolEffect(.replace.downUp))
            .symbolEffect(.bounce, value: hud.limitBump)
            .frame(width: size * 1.7, alignment: .center)
    }
}

/// Slim level bar. The fill springs to each new step, so holding the key
/// down reads as one fluid motion.
struct HUDBar: View {
    @ObservedObject var hud: HUDService
    var width: CGFloat
    var height: CGFloat = 5

    var body: some View {
        let fill = CGFloat(hud.muted ? 0 : hud.level)
        ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.2))
            Capsule()
                .fill(.white)
                .frame(width: max(fill > 0 ? height : 0, width * fill))
        }
        .frame(width: width, height: height)
        .animation(Motion.small, value: hud.level)
        .animation(Motion.small, value: hud.muted)
        .accessibilityElement()
        .accessibilityLabel(hud.kind.label)
        .accessibilityValue(hud.muted ? "Muted" : "\(Int((hud.level * 100).rounded())) percent")
    }
}

/// Compact wings: icon on the left, level bar on the right.
struct HUDCompactView: View {
    @ObservedObject var hud: HUDService
    let layout: IslandLayout

    var body: some View {
        let h = layout.compactHeight
        let w = layout.hudWingWidth
        HStack(spacing: 0) {
            HUDIcon(hud: hud)
                .frame(width: w, height: h)
                .offset(y: -layout.compactContentLift)
            Color.clear.frame(width: layout.notch.width, height: h)
            HUDBar(hud: hud, width: w - 20, height: 4)
                .frame(width: w, height: h)
                .offset(y: -layout.compactContentLift)
        }
        .frame(width: layout.compactHUD.width, height: h)
    }
}

/// Shown over the expanded island / drop target, which have no wings.
struct HUDBadge: View {
    @ObservedObject var hud: HUDService

    var body: some View {
        HStack(spacing: 8) {
            HUDIcon(hud: hud, size: 12)
            HUDBar(hud: hud, width: 110)
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Capsule().fill(Color(white: 0.14)))
        .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.4), radius: 8, y: 3)
    }
}

/// Peek row: what's being adjusted on the left (the output device's own
/// artwork for volume, else the level glyph), its name and the value on one
/// line, and the level bar underneath spanning both.
struct HUDPeekView: View {
    @ObservedObject var hud: HUDService
    @ObservedObject var bluetooth: BluetoothService
    let layout: IslandLayout
    private let hovering = State(initialValue: false)
    private let dragging = State(initialValue: false)

    var body: some View {
        let pad = layout.peek.bottomRadius * 0.8
        let percent = hud.muted ? 0 : Int((hud.level * 100).rounded())
        VStack(spacing: 0) {
            Color.clear.frame(height: layout.notch.height)
            HStack(spacing: 12) {
                // Flush with the padding, as the bar's end is on the right,
                // so both sides sit the same distance from the edge.
                leading
                    .frame(width: 28, height: 36, alignment: .leading)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(hud.target?.name ?? hud.kind.label)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .contentTransition(.opacity)
                            .animation(Motion.small, value: hud.target?.name)
                        Spacer(minLength: 0)
                        Text(hud.muted ? "Muted" : "\(percent)%")
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                            .contentTransition(.numericText(value: Double(percent)))
                            .animation(Motion.small, value: percent)
                    }
                    GeometryReader { g in
                        HUDBar(hud: hud, width: g.size.width, height: active ? 10 : 6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onChanged { d in drag(to: d.location.x, width: g.size.width) }
                                .onEnded { d in
                                    drag(to: d.location.x, width: g.size.width)
                                    dragging.wrappedValue = false
                                    hud.endDrag()
                                })
                            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: active)
                    }
                    .frame(height: 10)
                }
            }
            .padding(.horizontal, pad)
            .frame(height: layout.peekRow - 14)
            Spacer(minLength: 0)
        }
        .frame(width: layout.peek.width, height: layout.peek.height)
        .onHover { hovering.wrappedValue = $0 }
    }

    /// Volume on headphones or a speaker shows that device (the product
    /// photo when Bluetooth knows it), dimmed while muted; anything else
    /// keeps the glyph that tracks the level.
    @ViewBuilder
    private var leading: some View {
        if hud.kind == .volume, let target = hud.target, let art = art(for: target) {
            DeviceArtView(art: art, size: 22, weight: .medium)
                .opacity(hud.muted ? 0.4 : 1)
                .overlay(alignment: .bottomTrailing) {
                    if hud.muted {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(3)
                            .background(Circle().fill(Color(white: 0.22)))
                            .offset(x: 6, y: 4)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                }
                .animation(Motion.small, value: hud.muted)
                .transition(.opacity)
                .accessibilityHidden(true)
        } else {
            HUDIcon(hud: hud, size: 18)
        }
    }

    private func art(for target: HUDTarget) -> DeviceArt? {
        guard let art = target.art else { return nil }
        // The connected Bluetooth device carries the exact model photo.
        if let d = bluetooth.device, d.name == target.name { return d.art }
        return art
    }

    /// Hovered or dragged: the bar thickens into a slider.
    private var active: Bool { hovering.wrappedValue || dragging.wrappedValue }

    /// The bar follows the pointer 1:1; one tap when it hits either end.
    private func drag(to x: CGFloat, width: CGFloat) {
        dragging.wrappedValue = true
        let v = Float(min(max(x / max(width, 1), 0), 1))
        let atEnd = v == 0 || v == 1
        if atEnd && hud.level != v { Haptics.tap() }
        hud.setLevel(v)
    }
}
