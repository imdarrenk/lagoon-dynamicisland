import AppKit
import SwiftUI

/// The island while something is dragged towards it: AirDrop, Share and
/// Hold tiles on the left (30 %), with Convert for files that can become
/// something else, and the drop zone on the right (70 %). On appear the zone
/// starts full width and springs aside as the tiles slide in ("split").
struct DropTargetView: View {
    @ObservedObject var drop: DropCoordinator
    let layout: IslandLayout

    private let split = State(initialValue: false)

    var body: some View {
        let l = DropLayout(layout: layout, local: true)
        let isSplit = split.wrappedValue || Motion.reduceMotion
        let zone = isSplit ? l.zone : l.inner

        ZStack(alignment: .topLeading) {
            ForEach(Array(l.modes.enumerated()), id: \.offset) { i, mode in
                let t = l.tile(for: mode)
                OptionTile(mode: mode, drop: drop)
                    .frame(width: t.width, height: t.height)
                    .offset(x: t.minX - (isSplit ? 0 : 24), y: t.minY)
                    .opacity(isSplit ? 1 : 0)
                    .blur(radius: isSplit ? 0 : 6)
                    // Each tile slides in a beat after the one above it.
                    .animation(Motion.bouncy.delay(Double(i) * 0.04), value: isSplit)
            }

            DropZone(drop: drop, layout: l)
                .frame(width: zone.width, height: zone.height)
                .offset(x: zone.minX, y: zone.minY)
        }
        .frame(width: l.island.width, height: l.island.height, alignment: .topLeading)
        .onAppear {
            // Let the island finish dropping open, then split.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                withAnimation(Motion.bouncy) { split.wrappedValue = true }
            }
        }
    }
}

private struct OptionTile: View {
    let mode: DropCoordinator.Mode
    @ObservedObject var drop: DropCoordinator

    var body: some View {
        let hovered = drop.hovered == .tile(mode)
        let chosen = drop.mode == mode
        let dimmed = drop.mode != nil && !chosen
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        HStack(spacing: 8) {
            ModeIcon(mode: mode, size: 14, color: chosen ? mode.tint : .white.opacity(0.75))
                .frame(width: 18)
            Text(mode.title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(chosen ? 1 : 0.75))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(chosen ? mode.tint.opacity(hovered ? 0.32 : 0.2) : .white.opacity(hovered ? 0.14 : 0.07)))
        .overlay(shape.strokeBorder(chosen ? mode.tint.opacity(0.7) : .white.opacity(0.1), lineWidth: 1))
        .scaleEffect(hovered ? 1.04 : 1)
        .opacity(dimmed ? 0.55 : 1)
        .animation(Motion.small, value: hovered)
        .animation(Motion.small, value: chosen)
    }
}

private struct DropZone: View {
    @ObservedObject var drop: DropCoordinator
    let layout: DropLayout

    var body: some View {
        let tint = drop.mode?.tint ?? .white
        // The formats are the targets when converting, so they light up instead.
        let over = drop.hovered == .zone && drop.mode != .convert
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let showBorder = drop.phase == .idle || drop.phase == .hovering

        ZStack {
            shape.fill(tint.opacity(drop.mode == nil ? 0.04 : over ? 0.18 : 0.09))
            shape.strokeBorder(tint.opacity(showBorder ? (drop.mode == nil ? 0.25 : 0.7) : 0),
                               style: StrokeStyle(lineWidth: over ? 2 : 1.5, dash: [6, 5]))
            content
                .id(contentKey)
                .transition(.tabContent)
        }
        .scaleEffect(over ? 1.02 : 1)
        .animation(Motion.small, value: over)
        .animation(Motion.small, value: drop.mode)
        .animation(Motion.bouncy, value: drop.phase)
    }

    private var contentKey: String {
        switch drop.phase {
        case .idle, .hovering: "prompt-\(drop.mode?.title ?? "none")"
        case .absorbing: "absorbing"
        case .saved: "saved"
        case .sharing: "sharing"
        case .choosing: "choosing"
        case .tuning: "tuning"
        case .converting: "converting"
        case .converted: "converted"
        case .failed: "failed"
        }
    }

    @ViewBuilder
    private var content: some View {
        switch drop.phase {
        case .idle, .hovering:
            if let mode = drop.mode {
                switch mode {
                case .airDrop:
                    prompt(symbol: nil, title: "Drop to AirDrop",
                           subtitle: "Send to nearby iPhone, iPad and Mac", tint: mode.tint)
                case .share:
                    prompt(symbol: "square.and.arrow.up.on.square", title: "Drop to Share",
                           subtitle: "Send with Mail, Messages and more", tint: mode.tint)
                case .hold:
                    prompt(symbol: "tray.and.arrow.down.fill", title: "Drop to Hold",
                           subtitle: "Add to your Shelf for later", tint: mode.tint)
                case .convert:
                    FormatGrid(drop: drop, layout: layout, title: "Drop on a Format")
                }
            } else {
                prompt(symbol: "hand.point.left", title: layout.modes.contains(.convert) ? "Choose an Option" : "Choose AirDrop, Share or Hold",
                       subtitle: "Or drop here to add to your Shelf", tint: .white.opacity(0.7))
            }
        case .absorbing:
            Color.clear
        case .saved:
            prompt(symbol: drop.copying ? "arrow.down.circle" : "checkmark.circle.fill", title: "\(drop.copying ? "Copying" : "Added") \(drop.summary)",
                   subtitle: drop.copying ? "Wait before ejecting the disk" : "Click to open your Shelf", tint: DropCoordinator.Mode.hold.tint)
        case .sharing:
            ShareServiceRow(drop: drop)
        case .choosing:
            FormatGrid(drop: drop, layout: layout, title: "Convert \(drop.summary) to",
                       pick: { drop.pick($0) })
        case .tuning:
            OptionGrid(drop: drop, layout: layout)
        case .converting:
            converting
        case .converted:
            prompt(symbol: "checkmark.circle.fill", title: compresses ? "PDF Compressed" : "Converted to \(drop.target?.title ?? "")",
                   subtitle: drop.note ?? "Click to open your Shelf", tint: DropCoordinator.Mode.convert.tint)
        case .failed(let message):
            prompt(symbol: "exclamationmark.triangle.fill", title: compresses ? "Couldn’t Compress the PDF" : "Couldn’t Convert to \(drop.target?.title ?? "")",
                   subtitle: message, tint: Color(nsColor: .systemYellow))
        }
    }

    private var compresses: Bool { drop.allPDFs && drop.target == .pdf }

    private var converting: some View {
        VStack(spacing: 8) {
            Text(compresses ? "Compressing…" : "Converting to \(drop.target?.title ?? "")…")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
            Text(drop.summary)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .truncationMode(.middle)
            Capsule().fill(.white.opacity(0.14))
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        Capsule().fill(DropCoordinator.Mode.convert.tint)
                            .frame(width: max(g.size.height, g.size.width * drop.progress))
                    }
                }
                .frame(width: 180, height: 5)
                .animation(Motion.small, value: drop.progress)
                .accessibilityElement()
                .accessibilityLabel("Progress")
                .accessibilityValue("\(Int(drop.progress * 100)) per cent")
            Button { drop.cancelConversion() } label: {
                Text("Cancel")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.white.opacity(0.12)))
                    .contentShape(Capsule())
            }
            .buttonStyle(IslandButtonStyle())
        }
        .padding(.horizontal, 14)
    }

    /// `symbol: nil` draws the AirDrop glyph.
    private func prompt(symbol: String?, title: String, subtitle: String, tint: Color) -> some View {
        VStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(tint)
            } else {
                AirDropGlyph(color: tint).frame(width: 22, height: 22)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.5))
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .padding(.horizontal, 10)
    }
}

/// What the files can become. While dragging these are places to drop;
/// afterwards, with `pick`, they're buttons.
private struct FormatGrid: View {
    @ObservedObject var drop: DropCoordinator
    let layout: DropLayout
    let title: String
    var pick: ((Converter.Format) -> Void)?

    var body: some View {
        let zone = layout.zone, count = drop.formats.count
        let rows = (count + DropLayout.chipColumns - 1) / DropLayout.chipColumns
        ZStack(alignment: .topLeading) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: zone.width - 28)
                .offset(x: 14, y: layout.chipTop(rows) - zone.minY)
            ForEach(Array(drop.formats.enumerated()), id: \.element) { i, format in
                let r = layout.chip(i, of: count)
                Group {
                    if let pick {
                        Button { pick(format) } label: { chip(format) }
                            .buttonStyle(IslandButtonStyle())
                    } else {
                        chip(format)
                    }
                }
                .frame(width: r.width, height: r.height)
                .offset(x: r.minX - zone.minX, y: r.minY - zone.minY)
            }
        }
        .frame(width: zone.width, height: zone.height, alignment: .topLeading)
    }

    private func chip(_ format: Converter.Format) -> some View {
        let hovered = drop.hovered == .format(format)
        let tint = DropCoordinator.Mode.convert.tint
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Text(format == .pdf && drop.allPDFs ? "Smaller PDF" : format.title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white.opacity(hovered ? 1 : 0.85))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.fill(hovered ? tint.opacity(0.38) : .white.opacity(0.09)))
            .overlay(shape.strokeBorder(hovered ? tint.opacity(0.8) : .white.opacity(0.1), lineWidth: 1))
            .contentShape(shape)
            .scaleEffect(hovered ? 1.05 : 1)
            .animation(Motion.small, value: hovered)
    }
}

/// What to settle once a format's picked: a resolution for pictures, or how
/// far to compress a PDF. One click on any of them starts the conversion.
private struct OptionGrid: View {
    @ObservedObject var drop: DropCoordinator
    let layout: DropLayout

    private var format: Converter.Format { drop.target ?? .pdf }
    private static let height = DropLayout.chipHeight

    var body: some View {
        let zone = layout.zone, first = layout.chip(0, of: 6), last = layout.chip(5, of: 6)
        VStack(spacing: 0) {
            header.frame(height: DropLayout.chipHeader, alignment: .top)
            VStack(spacing: DropLayout.tileGap) {
                if format == .pdf { sizes(column: first.width) } else { resolutions }
            }
        }
        .frame(width: last.maxX - first.minX)
        .frame(width: zone.width, height: zone.height)
    }

    private var header: some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .overlay(alignment: .leading) {
                Button { drop.backToFormats() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 24, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(IslandButtonStyle())
                .accessibilityLabel("Back")
            }
    }

    private var title: String {
        if format == .pdf { return drop.fileCount > 1 ? "Choose a size for each PDF" : "Choose a size for the PDF" }
        return drop.allPictures ? "\(format.title) print resolution, every pixel is kept" : "Choose a resolution for \(format.title)"
    }

    // MARK: Pictures

    @ViewBuilder
    private var resolutions: some View {
        let choices: [Double?] = drop.allPictures ? [nil, 72, 96, 150, 300, 600] : [72, 100, 150, 200, 300, 600]
        ForEach([0, 3], id: \.self) { start in
            HStack(spacing: DropLayout.tileGap) {
                ForEach(choices[start..<start + 3], id: \.self) { ppi in
                    OptionChip(title: ppi.map { "\(Int($0)) ppi" } ?? "Original") {
                        drop.convert(to: format, options: .init(ppi: ppi))
                    }
                }
            }
        }
    }

    // MARK: PDFs

    @ViewBuilder
    private func sizes(column: CGFloat) -> some View {
        HStack(spacing: DropLayout.tileGap) {
            if !drop.allPDFs { size("Uncompressed", "Full quality", .uncompressed) }
            size("Compressed", "Good quality", .compressed)
            size("Smallest", "Softer pictures", .smallest)
        }
        HStack(spacing: DropLayout.tileGap) {
            HStack(spacing: 0) {
                step("minus", "Smaller limit", -1)
                Text("Under \(Converter.megabytes(drop.limit))")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))
                    .contentTransition(.numericText())
                    .frame(maxWidth: .infinity)
                step("plus", "Larger limit", 1)
            }
            .frame(height: Self.height)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.1), lineWidth: 1))
            OptionChip(title: drop.allPDFs ? "Compress" : "Convert") {
                drop.convert(to: .pdf, options: .init(pdf: .under(drop.limit)))
            }
            .frame(width: column)
        }
    }

    private func size(_ title: String, _ caption: String, _ size: Converter.PDFSize) -> some View {
        OptionChip(title: title, caption: caption) { drop.convert(to: .pdf, options: .init(pdf: size)) }
    }

    private func step(_ symbol: String, _ label: String, _ by: Int) -> some View {
        Button { drop.stepLimit(by) } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(drop.canStepLimit(by) ? 0.85 : 0.25))
                .frame(width: 40, height: Self.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle())
        .disabled(!drop.canStepLimit(by))
        .accessibilityLabel(label)
    }
}

private struct OptionChip: View {
    let title: String
    var caption: String?
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .minimumScaleFactor(0.8)
                if let caption {
                    Text(caption)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.5))
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .frame(height: DropLayout.chipHeight)
            .background(shape.fill(.white.opacity(0.09)))
            .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(IslandButtonStyle())
    }
}

/// A mode's icon: SF Symbols for the others, the drawn glyph for AirDrop.
private struct ModeIcon: View {
    let mode: DropCoordinator.Mode
    let size: CGFloat
    let color: Color

    var body: some View {
        if mode == .airDrop {
            AirDropGlyph(color: color).frame(width: size + 4, height: size + 4)
        } else {
            Image(systemName: mode.symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(color)
        }
    }
}

/// The AirDrop mark without its tile: an outer ring, an inner ring and a
/// dot, the rings opening downwards in a V. Thin gaps keep the three
/// parts apart; each gets brighter towards the centre, like the icon.
struct AirDropGlyph: View {
    let color: Color

    var body: some View {
        ZStack {
            OpenRing(outer: 1, inner: 0.7).fill(color.opacity(0.4))
            OpenRing(outer: 0.6, inner: 0.33).fill(color.opacity(0.7))
            Circle().fill(color).scaleEffect(0.24)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// A ring with a V cut out of the bottom, the V's apex at the centre.
private struct OpenRing: Shape {
    /// Radii as fractions of the half-width.
    let outer: CGFloat
    let inner: CGFloat
    /// Half the V's opening, in degrees.
    var gap: Double = 28

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let half = min(rect.width, rect.height) / 2
        // y-down: 90° points straight down. Walk round the long way from
        // one side of the V to the other, out along the outer edge and
        // back along the inner.
        let start = 90 + gap, end = 450 - gap
        var angles = Array(stride(from: start, to: end, by: 4))
        angles.append(end)
        func point(_ a: Double, _ r: CGFloat) -> CGPoint {
            let rad = a * .pi / 180
            return CGPoint(x: c.x + r * cos(rad), y: c.y + r * sin(rad))
        }
        var p = Path()
        p.move(to: point(start, half * outer))
        for a in angles { p.addLine(to: point(a, half * outer)) }
        for a in angles.reversed() { p.addLine(to: point(a, half * inner)) }
        p.closeSubpath()
        return p
    }
}

/// AirDrop / Mail / Messages … plus "More" (the full system picker).
private struct ShareServiceRow: View {
    @ObservedObject var drop: DropCoordinator

    var body: some View {
        VStack(spacing: 8) {
            Text("Share \(drop.summary)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
            HStack(spacing: 6) {
                ForEach(Array(drop.shareServices.enumerated()), id: \.offset) { _, service in
                    serviceButton(title: service.title, image: service.image) { drop.share(with: service) }
                }
                serviceButton(title: "More", image: nil) { drop.showMoreServices() }
            }
        }
        .padding(.horizontal, 8)
    }

    private func serviceButton(title: String, image: NSImage?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    } else {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Circle().fill(.white.opacity(0.14)))
                    }
                }
                .frame(width: 30, height: 30)
                Text(title)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }
            .frame(width: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle())
        .help(title)
    }
}

// MARK: Absorb animation

/// Icons of the dropped items flying into the notch along a curve: they
/// shrink, spin a little, blur and fade as they are "swallowed".
struct AbsorbLayer: View {
    @ObservedObject var drop: DropCoordinator

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(drop.flights) { flight in
                AbsorbFlightView(flight: flight)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

private struct AbsorbFlightView: View {
    let flight: DropCoordinator.Flight
    private let progress = State(initialValue: CGFloat(0))

    var body: some View {
        icon
            .frame(width: 44, height: 44)
            .modifier(FlightPath(progress: progress.wrappedValue, start: flight.start, end: flight.end))
            .onAppear {
                let anim: Animation = Motion.reduceMotion
                    ? .easeIn(duration: 0.25)
                    : .timingCurve(0.5, 0, 0.9, 0.4, duration: 0.5)
                withAnimation(anim.delay(flight.delay)) { progress.wrappedValue = 1 }
            }
    }

    @ViewBuilder
    private var icon: some View {
        if let image = flight.image {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.4), radius: 4, y: 2)
        } else {
            Image(systemName: flight.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.18)))
        }
    }
}

/// Position along a quadratic curve (up and in towards the notch), with
/// shrink / spin / blur / fade, all from one animatable progress value.
private struct FlightPath: ViewModifier, Animatable {
    var progress: CGFloat
    let start: CGPoint
    let end: CGPoint

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let t = progress
        let control = CGPoint(x: start.x + (end.x - start.x) * 0.25, y: end.y + 10)
        let u = 1 - t
        let x = u * u * start.x + 2 * u * t * control.x + t * t * end.x
        let y = u * u * start.y + 2 * u * t * control.y + t * t * end.y
        return content
            .scaleEffect(1 - 0.85 * t)
            .rotationEffect(.degrees(Double(t) * 25))
            .blur(radius: t * 3)
            .opacity(t < 0.7 ? 1 : Double((1 - t) / 0.3))
            .position(x: x, y: y)
    }
}
