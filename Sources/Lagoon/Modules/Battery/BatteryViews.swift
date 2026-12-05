import SwiftUI

extension BatteryInfo {
    /// Low Power Mode wins over every other state, as in Control Center.
    var tint: Color {
        if lowPowerMode { return .yellow }
        if isPluggedIn { return .green }
        if percent <= 20 { return .red }
        return .white
    }
}

/// Drawn battery: outline, fill to the level and an optional bolt. The fill
/// animates from its previous width, the bolt pops in with a bounce.
struct BatteryGlyph: View {
    let fraction: Double
    let tint: Color
    var bolt = false
    var width: CGFloat = 26
    var outline: Color = .white.opacity(0.4)
    /// Changing this replays the bolt animation.
    var trigger = 0

    var body: some View {
        let h = width * 0.48
        let inset: CGFloat = 2
        HStack(spacing: 1.2) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: h * 0.3, style: .continuous)
                    .strokeBorder(outline, lineWidth: 1.1)
                RoundedRectangle(cornerRadius: h * 0.3 - inset, style: .continuous)
                    .fill(tint)
                    .frame(width: max(2, (width - inset * 2) * CGFloat(min(1, max(0, fraction)))))
                    .padding(inset)
                if bolt {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: h * 0.82, weight: .heavy))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.5), radius: 1)
                        .frame(width: width)
                        .symbolEffect(.bounce.up, value: trigger)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: width, height: h)
            RoundedRectangle(cornerRadius: 1)
                .fill(outline)
                .frame(width: 1.6, height: h * 0.36)
        }
        .animation(Motion.wings, value: fraction)
        .animation(Motion.bouncy, value: bolt)
    }
}

/// Plugged in / low battery peek: glyph, headline, percentage.
struct BatteryPeekView: View {
    @ObservedObject var battery: BatteryService
    let layout: IslandLayout
    private let shown = State(initialValue: 0.0)

    var body: some View {
        if case .low = battery.event {
            LowBatteryPeekView(battery: battery, layout: layout)
        } else {
            chargePeek
        }
    }

    private var chargePeek: some View {
        let info = battery.info
        return VStack(spacing: 0) {
            Color.clear.frame(height: layout.notch.height)
            HStack(spacing: 12) {
                BatteryGlyph(fraction: shown.wrappedValue, tint: info.tint,
                             bolt: info.isPluggedIn, width: 34, trigger: battery.eventSerial)
                VStack(alignment: .leading, spacing: 1) {
                    Text(headline)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("\(info.percent)%")
                    .font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundStyle(info.tint)
                    .contentTransition(.numericText(value: Double(info.percent)))
            }
            .padding(.horizontal, layout.peek.bottomRadius * 0.8)
            .frame(height: layout.peekRow - 14)
            Spacer(minLength: 0)
        }
        .frame(width: layout.peek.width, height: layout.peek.height)
        .onAppear {
            // Fill up from empty so the charge "pours in".
            shown.wrappedValue = Motion.reduceMotion ? info.fraction : 0
            withAnimation(Motion.expand.delay(0.12)) { shown.wrappedValue = info.fraction }
        }
        .onChange(of: info.percent) { _, _ in shown.wrappedValue = battery.info.fraction }
        .accessibilityElement(children: .combine)
    }

    private var headline: String {
        switch battery.event {
        case .low(let t): "Battery Low · \(t)%"
        default: battery.info.isPluggedIn ? "Charging" : "Battery"
        }
    }

    private var detail: String {
        let info = battery.info
        if case .low = battery.event {
            return info.lowPowerMode ? "Low Power Mode is on" : "Plug in soon, or turn on Low Power Mode"
        }
        if info.isCharged || info.percent >= 100 { return "Fully charged" }
        if let m = info.minutesToFull { return "\(m.durationText) until full" }
        return info.isCharging ? "Power adapter connected" : "Not charging"
    }
}

/// Low battery, as on iPhone: "10% Battery" with a pulsing red squircle
/// around the battery. Tapping anywhere turns on Low Power Mode; the
/// squircle fills yellow and the line underneath confirms it.
struct LowBatteryPeekView: View {
    @ObservedObject var battery: BatteryService
    let layout: IslandLayout
    private let ripple = State(initialValue: false)

    var body: some View {
        let info = battery.info
        let on = info.lowPowerMode
        VStack(spacing: 0) {
            Color.clear.frame(height: layout.notch.height)
            Button {
                guard !on else { return }
                Haptics.tap()
                battery.setLowPowerMode(true)
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(info.percent)% Battery")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .contentTransition(.numericText(value: Double(info.percent)))
                        Text(on ? "Low Power Mode enabled"
                                : battery.switchingLowPower ? "Turning on Low Power Mode…"
                                : "Tap to turn on Low Power Mode")
                            .font(.system(size: 12.5))
                            .foregroundStyle(on ? Color.yellow : .white.opacity(0.5))
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    }
                    Spacer(minLength: 8)
                    squircle(on: on, fraction: info.fraction)
                }
                .padding(.horizontal, layout.peek.bottomRadius * 0.8)
                .frame(height: layout.peekRow - 14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
        }
        .frame(width: layout.peek.width, height: layout.peek.height)
        .animation(Motion.expand, value: on)
        .onAppear {
            guard !Motion.reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.5).repeatForever(autoreverses: false)) {
                ripple.wrappedValue = true
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [] : .isButton)
    }

    private func squircle(on: Bool, fraction: Double) -> some View {
        // iOS-style: a solid capsule holding the battery; while waiting, a
        // thin ring ripples out from the sliver of charge that's left.
        let w: CGFloat = 30, h: CGFloat = 14, inset: CGFloat = 2
        let sliver = max(4, (w - inset * 2) * CGFloat(min(1, max(0, fraction))))
        let charge = on ? Color.black : Color(red: 1, green: 0.3, blue: 0.38)
        let body = on ? Color.black.opacity(0.0) : Color.red.opacity(0.38)
        let r = ripple.wrappedValue
        return HStack(spacing: 1.2) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(body)
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(on ? Color.black : .clear, lineWidth: 1.4)
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(charge)
                    .frame(width: sliver)
                    .padding(inset)
            }
            .frame(width: w, height: h)
            // The ripple is an overlay so it never sizes the battery.
            .overlay(alignment: .leading) {
                if !on {
                    Circle()
                        .strokeBorder(charge.opacity(0.9), lineWidth: 1)
                        .frame(width: 26, height: 26)
                        .scaleEffect(r ? 1.25 : 0.3)
                        .opacity(r ? 0 : 0.9)
                        .offset(x: inset + sliver / 2 - 13)
                        .allowsHitTesting(false)
                }
            }
            RoundedRectangle(cornerRadius: 1)
                .fill(on ? Color.black : Color.red.opacity(0.38))
                .frame(width: 1.8, height: h * 0.38)
        }
        .frame(width: 54, height: 34)
        .background(Capsule(style: .continuous)
            .fill(on ? Color.yellow : Color.red.opacity(0.24)))
        .scaleEffect(on ? 1.04 : 1)
    }
}

/// Charger plugged in / unplugged / full: wide wings, the battery on the
/// left of the notch and the percentage on the right, green while charging.
struct BatteryCompactView: View {
    @ObservedObject var battery: BatteryService
    let layout: IslandLayout

    var body: some View {
        let info = battery.info
        let full = battery.event == .full
        let tint: Color = info.lowPowerMode ? .yellow : full || info.isPluggedIn ? .green : info.percent <= 20 ? .red : .white
        WingsView(layout: layout, wide: true) {
            BatteryGlyph(fraction: info.fraction, tint: tint == .white ? .white.opacity(0.9) : tint,
                         bolt: info.isPluggedIn, width: 28, trigger: battery.eventSerial)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
        } trailing: {
            HStack(spacing: 3) {
                if info.isPluggedIn {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 10, weight: .bold))
                        .transition(.scale.combined(with: .opacity))
                }
                Text("\(info.percent)%")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText(value: Double(info.percent)))
            }
            .foregroundStyle(tint)
            .animation(Motion.small, value: info.percent)
            .animation(Motion.bouncy, value: info.isPluggedIn)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 12)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(full ? "Fully charged" : info.isPluggedIn
                            ? "Charging, \(info.percent) percent" : "On battery, \(info.percent) percent")
    }
}

/// Permanent percentage (ambient): small glyph + number, normal wings.
struct BatteryWingView: View {
    @ObservedObject var battery: BatteryService
    let layout: IslandLayout

    var body: some View {
        let info = battery.info
        WingsView(layout: layout) {
            BatteryGlyph(fraction: info.fraction, tint: info.tint, bolt: info.isPluggedIn, width: 20)
        } trailing: {
            Text("\(info.percent)")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(info.tint == .white ? .white.opacity(0.85) : info.tint)
                .contentTransition(.numericText(value: Double(info.percent)))
                .animation(Motion.small, value: info.percent)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Battery \(info.percent) percent")
    }
}
