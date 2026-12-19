import SwiftUI
import ImageIO

func batteryColor(_ v: Int) -> Color {
    v <= 10 ? .red : v <= 20 ? .orange : .green
}

/// Device icon inside a ring that fills to the battery level. On appear the
/// icon slides in from the left and the ring sweeps up from empty.
struct DeviceRing: View {
    let art: DeviceArt
    let level: Int?
    var size: CGFloat = 34
    var dimmed = false
    var trigger = 0
    private let arrivedState = State(initialValue: false)
    private let shownState = State(initialValue: 0.0)

    private var arrived: Bool {
        get { arrivedState.wrappedValue }
        nonmutating set { arrivedState.wrappedValue = newValue }
    }
    private var shown: Double {
        get { shownState.wrappedValue }
        nonmutating set { shownState.wrappedValue = newValue }
    }

    var body: some View {
        let line: CGFloat = 2.6
        ZStack {
            // Drawn inside the frame, so nothing that clips to it (a
            // scrolling list) cuts the ring's outer edge.
            Circle().inset(by: line / 2).stroke(.white.opacity(0.14), lineWidth: line)
            if let level {
                Circle().inset(by: line / 2)
                    .trim(from: 0, to: shown)
                    .stroke(batteryColor(level), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            DeviceArtView(art: art, size: size * 0.44, weight: .medium)
                .opacity(dimmed ? 0.45 : 1)
                .offset(x: arrived ? 0 : -size * 0.9)
                .opacity(arrived ? 1 : 0)
                // Clip at the ring's size, not the art's own frame, or a
                // tall photo (Magic Mouse) is cut to a small disc.
                .frame(width: size, height: size)
                .clipShape(Circle().inset(by: line))
        }
        .frame(width: size, height: size)
        .onAppear { play() }
        .onChange(of: trigger) { _, _ in play() }
        .onChange(of: level) { _, new in
            withAnimation(Motion.wings) { shown = Double(new ?? 0) / 100 }
        }
    }

    private func play() {
        let target = Double(level ?? 0) / 100
        if Motion.reduceMotion {
            arrived = true
            shown = target
            return
        }
        arrived = false
        shown = 0
        withAnimation(Motion.bouncy.delay(0.08)) { arrived = true }
        withAnimation(.easeOut(duration: 0.7).delay(0.22)) { shown = target }
    }
}

/// Small battery ring: a track with the level swept in `batteryColor`.
struct BatteryRing: View {
    let level: Int
    var size: CGFloat = 18
    var line: CGFloat = 3
    var trigger = 0
    private let shownState = State(initialValue: 0.0)

    private var shown: Double {
        get { shownState.wrappedValue }
        nonmutating set { shownState.wrappedValue = newValue }
    }

    var body: some View {
        ZStack {
            Circle().stroke(batteryColor(level).opacity(0.22), lineWidth: line)
            Circle()
                .trim(from: 0, to: shown)
                .stroke(batteryColor(level), style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(line / 2)
        .frame(width: size, height: size)
        .onAppear { play() }
        .onChange(of: trigger) { _, _ in play() }
        .onChange(of: level) { _, new in
            withAnimation(Motion.wings) { shown = Double(new) / 100 }
        }
        .accessibilityHidden(true)
    }

    private func play() {
        let target = Double(level) / 100
        if Motion.reduceMotion { shown = target; return }
        shown = 0
        withAnimation(.easeOut(duration: 0.7).delay(0.15)) { shown = target }
    }
}

/// "AirPods Pro · Connected" peek with L / R / Case levels.
struct DevicePeekView: View {
    @ObservedObject var bluetooth: BluetoothService
    let layout: IslandLayout

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: layout.notch.height)
            if let d = bluetooth.device {
                HStack(spacing: 12) {
                    DeviceRing(art: d.art, level: d.battery.headline, trigger: bluetooth.eventSerial)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Group {
                            switch bluetooth.event {
                            case .connected: Text("Connected").foregroundStyle(.white.opacity(0.55))
                            case .disconnected: Text("Disconnected").foregroundStyle(.white.opacity(0.55))
                            case .lowBattery: Text("Low Battery").foregroundStyle(Color(red: 1, green: 0.42, blue: 0.38))
                            }
                        }
                        .font(.system(size: 11.5))
                    }
                    Spacer(minLength: 8)
                    // The readings never truncate; the name gives way first.
                    BatteryLevels(battery: d.battery)
                        .fixedSize()
                        .layoutPriority(1)
                }
                .padding(.horizontal, layout.peekDevice.bottomRadius * 0.8)
                .frame(height: layout.peekRow - 14)
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
        }
        .frame(width: layout.peekDevice.width, height: layout.peekDevice.height)
    }
}

struct BatteryLevels: View {
    let battery: DeviceBattery

    var body: some View {
        HStack(spacing: 10) {
            if let l = battery.left { level("L", l) }
            if let r = battery.right { level("R", r) }
            if let c = battery.caseLevel { level("Case", c) }
            if battery.left == nil && battery.right == nil, let s = battery.single { level(nil, s) }
        }
        .transition(.opacity)
    }

    private func level(_ label: String?, _ v: Int) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .trailing, spacing: 0) {
                Text("\(v)%")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(batteryColor(v))
                    .contentTransition(.numericText(value: Double(v)))
                if let label {
                    Text(label)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
            BatteryRing(level: v, size: 18, line: 2.8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label ?? "Battery") \(v) percent")
    }
}

/// Connected: device name left, "85%" and a battery ring right.
/// Disconnected: dimmed icon and a short label in wide wings.
struct DeviceCompactView: View {
    @ObservedObject var bluetooth: BluetoothService
    let layout: IslandLayout

    private let inset: CGFloat = 12

    var body: some View {
        let connected = bluetooth.event.isLinked
        let level = bluetooth.device?.battery.headline
        WingsView(layout: layout, wide: true) {
            Group {
                if let d = bluetooth.device {
                    DeviceArtView(art: d.art, size: 16, weight: .regular)
                        .frame(height: 18)
                        .symbolEffect(.bounce, value: bluetooth.eventSerial)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, inset)
        } trailing: {
            Group {
                if connected, let level {
                    HStack(spacing: 7) {
                        Text("\(level)%")
                            .font(.system(size: 13, weight: .semibold).monospacedDigit())
                            .foregroundStyle(batteryColor(level))
                            .contentTransition(.numericText(value: Double(level)))
                        BatteryRing(level: level, size: 18, line: 3, trigger: bluetooth.eventSerial)
                    }
                } else {
                    Text(connected ? "Connected" : "Disconnected")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(connected ? Color.green : Color(red: 1, green: 0.42, blue: 0.38))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, inset)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(bluetooth.device?.name ?? "Device") \(connected ? "connected" : "disconnected")")
    }
}

struct DeviceBubbleView: View {
    @ObservedObject var bluetooth: BluetoothService
    let size: CGFloat

    var body: some View {
        DeviceArtView(art: bluetooth.device?.art ?? .symbol("headphones"),
                      size: size * 0.42, weight: .medium)
    }
}

/// The device itself: its model glyph, or a drawn Magic Keyboard / Magic
/// Trackpad (macOS ships no glyph for those). `size` is the glyph's point
/// size; drawn devices keep roughly the same visual weight.
struct DeviceArtView: View {
    let art: DeviceArt
    var size: CGFloat
    var weight: Font.Weight = .medium

    var body: some View {
        switch art {
        case .photo(let path):
            if let image = DevicePhotoCache.image(path) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .scaledToFit()
                    .frame(maxWidth: size * 1.7, maxHeight: size * 1.15)
            } else {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: size, weight: weight))
                    .foregroundStyle(.white)
            }
        case .symbol(let name):
            Image(systemName: name)
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: size, weight: weight))
                .foregroundStyle(.white)
        case .magicKeyboard(let numpad):
            MagicKeyboardShape(numpad: numpad)
                .frame(width: size * (numpad ? 1.85 : 1.6), height: size * (numpad ? 0.58 : 0.66))
        case .magicTrackpad:
            MagicTrackpadShape()
                .frame(width: size * 1.3, height: size * 0.92)
        }
    }
}

/// Product photos, decoded once at a small size and trimmed to their
/// visible pixels so every device fills its slot the same way. The source
/// icns files are up to 1024 px; keeping a 256 px copy holds memory down.
@MainActor
enum DevicePhotoCache {
    private static var cache: [String: NSImage] = [:]

    static func image(_ path: String) -> NSImage? {
        if let hit = cache[path] { return hit }
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 256,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        let trimmed = trim(thumb) ?? thumb
        let image = NSImage(cgImage: trimmed, size: NSSize(width: trimmed.width / 2, height: trimmed.height / 2))
        cache[path] = image
        return image
    }

    /// Crops away fully transparent margins.
    private static func trim(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where px[(y * w + x) * 4 + 3] > 12 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // Bitmap rows run top-down, as does CGImage cropping.
        return image.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
    }
}

/// Top-down Magic Keyboard: a light aluminium slab with white keys, a
/// half-height function row, wide space bar and inverted-T arrows.
private struct MagicKeyboardShape: View {
    let numpad: Bool

    var body: some View {
        Canvas { ctx, sz in
            let h = sz.height
            let body = CGRect(origin: .zero, size: sz)
            ctx.fill(Path(roundedRect: body, cornerRadius: h * 0.13, style: .continuous),
                     with: .color(Color(white: 0.62)))
            let pad = h * 0.09
            let gap = max(0.55, h * 0.045)
            let inner = body.insetBy(dx: pad, dy: pad)
            // Main block and, optionally, the keypad to its right.
            let keypadW = numpad ? inner.width * 0.2 : 0
            let main = CGRect(x: inner.minX, y: inner.minY,
                              width: inner.width - keypadW - (numpad ? gap * 2.5 : 0), height: inner.height)
            // Row heights: function row is half height.
            let units: [CGFloat] = [0.55, 1, 1, 1, 1, 1]
            let unit = (main.height - gap * CGFloat(units.count - 1)) / units.reduce(0, +)
            let cols: CGFloat = 12
            let key = (main.width - gap * (cols - 1)) / cols
            func cap(_ r: CGRect) {
                ctx.fill(Path(roundedRect: r, cornerRadius: min(r.height, r.width) * 0.22, style: .continuous),
                         with: .color(.white))
            }
            var y = main.minY
            for (i, u) in units.enumerated() {
                let rh = unit * u
                if i == units.count - 1 {
                    // Bottom row: fn ctrl opt cmd [space] cmd opt, arrows.
                    var x = main.minX
                    for _ in 0..<4 { cap(CGRect(x: x, y: y, width: key, height: rh)); x += key + gap }
                    let arrows = key * 3 + gap * 2
                    let space = main.maxX - x - (key + gap) * 2 - arrows - gap
                    cap(CGRect(x: x, y: y, width: space, height: rh)); x += space + gap
                    for _ in 0..<2 { cap(CGRect(x: x, y: y, width: key, height: rh)); x += key + gap }
                    let half = (rh - gap) / 2
                    cap(CGRect(x: x + key + gap, y: y, width: key, height: half))
                    for c in 0..<3 {
                        cap(CGRect(x: x + CGFloat(c) * (key + gap), y: y + half + gap, width: key, height: half))
                    }
                } else {
                    for c in 0..<Int(cols) {
                        cap(CGRect(x: main.minX + CGFloat(c) * (key + gap), y: y, width: key, height: rh))
                    }
                }
                y += rh + gap
            }
            if numpad {
                let kx = main.maxX + gap * 2.5
                let kc: CGFloat = 4
                let kk = (keypadW - gap * (kc - 1)) / kc
                var ky = main.minY
                for u in units {
                    let rh = unit * u
                    for c in 0..<Int(kc) {
                        cap(CGRect(x: kx + CGFloat(c) * (kk + gap), y: ky, width: kk, height: rh))
                    }
                    ky += rh + gap
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Top-down Magic Trackpad: one glass slab, lit from the top edge.
private struct MagicTrackpadShape: View {
    var body: some View {
        GeometryReader { geo in
            let r = geo.size.height * 0.16
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(LinearGradient(colors: [.white, Color(white: 0.78)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(
                    RoundedRectangle(cornerRadius: r, style: .continuous)
                        .strokeBorder(Color(white: 0.55), lineWidth: max(0.6, geo.size.height * 0.05))
                )
        }
        .accessibilityHidden(true)
    }
}
