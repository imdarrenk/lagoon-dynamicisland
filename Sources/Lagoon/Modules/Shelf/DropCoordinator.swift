import AppKit
import Combine
import SwiftUI

/// Geometry of the split drop target, in canvas coordinates (top-left origin)
/// or, with `local`, relative to the island's own frame.
struct DropLayout {
    let layout: IslandLayout
    var local = false

    static let padding: CGFloat = 20
    static let gap: CGFloat = 10
    static let tileGap: CGFloat = 8
    /// Left column share of the inner width (the user's 30 / 70 split).
    static let leftFraction: CGFloat = 0.3

    private var metrics: IslandMetrics { layout.drop }
    private var originX: CGFloat { local ? 0 : (layout.canvasSize.width - metrics.width) / 2 }

    var island: CGRect { CGRect(x: originX, y: 0, width: metrics.width, height: metrics.height) }

    var inner: CGRect {
        let top = layout.notch.height + 8
        return CGRect(x: originX + Self.padding, y: top,
                      width: metrics.width - Self.padding * 2, height: metrics.height - top - 16)
    }

    var leftWidth: CGFloat { ((inner.width - Self.gap) * Self.leftFraction).rounded() }

    /// Convert is only there for files that can become something else.
    var modes: [DropCoordinator.Mode] {
        layout.dropConverts ? [.airDrop, .share, .hold, .convert] : [.airDrop, .share, .hold]
    }

    /// The modes, stacked in the left column.
    private func tile(_ row: Int) -> CGRect {
        let rows = CGFloat(modes.count)
        let h = (inner.height - Self.tileGap * (rows - 1)) / rows
        return CGRect(x: inner.minX, y: inner.minY + CGFloat(row) * (h + Self.tileGap), width: leftWidth, height: h)
    }

    func tile(for mode: DropCoordinator.Mode) -> CGRect {
        switch mode {
        case .airDrop: tile(0)
        case .share: tile(1)
        case .hold: tile(2)
        case .convert: tile(3)
        }
    }

    var zone: CGRect {
        CGRect(x: inner.minX + leftWidth + Self.gap, y: inner.minY,
               width: inner.width - leftWidth - Self.gap, height: inner.height)
    }

    static let chipColumns = 3
    static let chipHeight: CGFloat = 44
    static let chipHeader: CGFloat = 26

    /// One of `count` formats in the zone, in centred rows under a heading.
    func chip(_ index: Int, of count: Int) -> CGRect {
        let columns = Self.chipColumns, gap = Self.tileGap, z = zone
        let row = index / columns, rows = (count + columns - 1) / columns
        let inRow = CGFloat(min(columns, count - row * columns))
        let w = (z.width - 28 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let rowWidth = inRow * w + (inRow - 1) * gap
        return CGRect(x: z.midX - rowWidth / 2 + CGFloat(index % columns) * (w + gap),
                      y: chipTop(rows) + Self.chipHeader + CGFloat(row) * (Self.chipHeight + gap),
                      width: w, height: Self.chipHeight)
    }

    /// The top of the heading above the formats.
    func chipTop(_ rows: Int) -> CGFloat {
        let h = Self.chipHeader + CGFloat(rows) * Self.chipHeight + CGFloat(rows - 1) * Self.tileGap
        return zone.midY - h / 2
    }

    /// Where dropped things fly to: the camera housing.
    var gullet: CGPoint { CGPoint(x: island.midX, y: layout.notch.height * 0.45) }
}

/// Drives the drop target: which half is hovered, the chosen mode, the
/// absorb animation, and what happens with the dropped content (held on the
/// Shelf, or handed to a sharing service).
@MainActor
final class DropCoordinator: ObservableObject {
    enum Mode: Equatable {
        case airDrop, share, hold, convert

        var tint: Color {
            switch self {
            case .airDrop: Color(nsColor: .systemBlue)
            case .share: Color(nsColor: .systemCyan)
            case .hold: Color(nsColor: .systemOrange)
            case .convert: Color(nsColor: .systemYellow)
            }
        }
        var symbol: String {
            switch self {
            case .airDrop: "dot.radiowaves.up.forward"
            case .share: "square.and.arrow.up"
            case .hold: "tray.and.arrow.down"
            case .convert: "arrow.triangle.2.circlepath"
            }
        }
        var title: String {
            switch self {
            case .airDrop: "AirDrop"
            case .share: "Share"
            case .hold: "Hold"
            case .convert: "Convert"
            }
        }
    }

    enum Target: Equatable {
        case tile(Mode), zone, format(Converter.Format)
    }

    enum Phase: Equatable {
        /// Waiting; nothing over the island yet.
        case idle
        /// A drag is over the island.
        case hovering
        /// The dropped content is flying into the notch.
        case absorbing
        /// Held on the Shelf (checkmark).
        case saved
        /// Pick a sharing service.
        case sharing
        /// Dropped on Convert without picking a format: pick one now.
        case choosing
        /// A format's picked: how fine should the picture be, or how small the PDF?
        case tuning
        case converting
        /// The converted files are on the Shelf.
        case converted
        case failed(String)
    }

    struct Flight: Identifiable {
        let id = UUID()
        let start: CGPoint
        let end: CGPoint
        let image: NSImage?
        let symbol: String
        let delay: Double
    }

    @Published private(set) var mode: Mode?
    @Published private(set) var hovered: Target?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var flights: [Flight] = []
    @Published private(set) var shareServices: [NSSharingService] = []
    /// What was dropped, e.g. "3 items" (for the saved / share prompts).
    @Published private(set) var summary = ""
    /// Files are still being copied onto the Shelf (only once it takes a moment).
    @Published private(set) var copying = false

    /// What the dragged files can become; empty when they can't be converted.
    @Published private(set) var formats: [Converter.Format] = []
    /// The format being made, how far along it is, and anything to know about
    /// the result.
    @Published private(set) var target: Converter.Format?
    @Published private(set) var progress: Double = 0
    @Published private(set) var note: String?
    /// Only PDFs were dropped, so making a PDF means making a smaller one.
    @Published private(set) var allPDFs = false
    /// Only pictures were dropped. Their pixels are kept whatever the resolution.
    @Published private(set) var allPictures = false
    var fileCount: Int { convertFiles.count }

    /// The file size a PDF can be kept under, in bytes.
    static let limits = [500_000] + [1, 2, 3, 4, 5, 8, 10, 15, 20, 25, 50, 100].map { $0 * 1_000_000 }
    @Published private(set) var limit = 5_000_000

    var tapOpensShelf: Bool { phase == .saved || phase == .converted }

    /// A drag that started from our own Shelf; never turns into a drop target.
    private(set) var internalDrag = false
    private(set) var dragActive = false

    weak var hostView: NSView?

    private let controller: IslandController
    private let store: ShelfStore
    private var shareItems: [Any] = []
    private var leaveTask: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?
    private var releaseTask: Task<Void, Never>?
    private var phaseTask: Task<Void, Never>?
    private var convertFiles: [URL] = []
    /// Conversions outlive the island closing, so they aren't a `phaseTask`.
    /// `conversionID` is the latest; one it replaced finishes quietly.
    private var conversion: Task<Void, Never>?
    private var conversionID: UUID?
    private var convertHoldTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    init(controller: IslandController, store: ShelfStore) {
        self.controller = controller
        self.store = store
        controller.$state
            .removeDuplicates()
            .sink { [weak self] state in
                MainActor.assumeIsolated { self?.stateChanged(state) }
            }
            .store(in: &cancellables)
        store.$items
            .map { $0.contains { $0.copyState == .copying } }
            .removeDuplicates()
            .debounce(for: .seconds(0.25), scheduler: RunLoop.main)
            .sink { [weak self] on in
                MainActor.assumeIsolated {
                    guard let self, self.copying != on else { return }
                    withAnimation(Motion.small) { self.copying = on }
                }
            }
            .store(in: &cancellables)
    }

    private var dropLayout: DropLayout { DropLayout(layout: controller.layout) }
    private static let tileSlack = DropLayout.tileGap / 2

    // MARK: Drag lifecycle (from the window manager's global monitors)

    func dragApproached(_ pb: NSPasteboard) {
        guard !internalDrag else { return }
        leaveTask?.cancel()
        leaveTask = nil
        // Another file, while the last one's result is still showing.
        let again = !dragActive && controller.state == .drop && showsConversion
        dragActive = true
        controller.setHold(.drop, true)
        if controller.state != .drop || again {
            resetTask?.cancel()
            if phase != .hovering { withAnimation(Motion.small) { resetNow() } }
            controller.setHold(.sharePicker, false)
            look(at: Self.files(on: pb))
            controller.setDropConverts(!formats.isEmpty)
            controller.enterDrop()
        }
    }

    private var showsConversion: Bool {
        switch phase {
        case .choosing, .tuning, .converting, .converted, .failed: true
        default: false
        }
    }

    private func look(at files: [URL]) {
        formats = Converter.formats(for: files)
        let kinds = files.map(Converter.kind(of:))
        allPDFs = !formats.isEmpty && kinds.allSatisfy { $0 == .pdf }
        allPictures = !formats.isEmpty && kinds.allSatisfy { $0 == .image }
    }

    private static func files(on pb: NSPasteboard) -> [URL] {
        pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    /// The drag wandered away; close unless it comes back quickly.
    func dragLeftArea() {
        guard dragActive, leaveTask == nil, phase == .idle || phase == .hovering else { return }
        leaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled else { return }
            self.leaveTask = nil
            self.controller.setHold(.drop, false)
            if self.controller.state == .drop { self.controller.collapse() }
        }
    }

    func dragCameBack() {
        leaveTask?.cancel()
        leaveTask = nil
    }

    /// Mouse button released somewhere. If nothing was dropped on us, close.
    func mouseReleased() {
        guard dragActive else { return }
        dragActive = false
        leaveTask?.cancel()
        leaveTask = nil
        // performDragOperation can arrive just after the button goes up.
        releaseTask?.cancel()
        releaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.controller.setHold(.drop, false)
            if self.phase == .idle || self.phase == .hovering {
                self.hovered = nil
                if self.controller.state == .drop { self.controller.collapse() }
            }
        }
    }

    /// Dragging a Shelf item out. The island may collapse underneath (so the
    /// user can drop onto whatever is below); it just must not turn into a
    /// drop target for its own item.
    func beginInternalDrag() { internalDrag = true }

    func endInternalDrag() { internalDrag = false }

    // MARK: NSDraggingDestination (forwarded by the hosting view)

    func draggingUpdated(at p: CGPoint) -> NSDragOperation {
        guard controller.state == .drop, !internalDrag,
              phase == .idle || phase == .hovering else { return [] }
        let l = dropLayout
        // Tiles get a few points of slack (half the gap between them).
        let tile = l.modes.first { l.tile(for: $0).insetBy(dx: -5, dy: -Self.tileSlack).contains(p) }
        let format = tile != nil || mode != .convert ? nil : formats.indices.first {
            l.chip($0, of: formats.count).insetBy(dx: -Self.tileSlack, dy: -Self.tileSlack).contains(p)
        }.map { formats[$0] }
        let target: Target? = tile.map { .tile($0) } ?? format.map { .format($0) }
            ?? (l.island.contains(p) ? .zone : nil)
        if target != hovered {
            withAnimation(Motion.small) {
                hovered = target
                if let tile { mode = tile }
            }
            if tile != nil || format != nil { Haptics.tap() }
        }
        if phase != .hovering { phase = .hovering }
        return target == nil ? [] : .copy
    }

    func draggingExited() {
        withAnimation(Motion.small) { hovered = nil }
    }

    func performDrop(_ pb: NSPasteboard, at p: CGPoint) -> Bool {
        guard controller.state == .drop, let raw = ShelfCapture.read(pb) else { return false }
        let chosen: Mode = if case .tile(let m) = hovered { m } else { mode ?? .hold }
        let format: Converter.Format? = if case .format(let f) = hovered { f } else { nil }
        if chosen == .convert {
            // Taken from what was dropped, not from what was first seen.
            convertFiles = Self.files(on: pb)
            look(at: convertFiles)
        }
        releaseTask?.cancel()
        dragActive = false
        withAnimation(Motion.small) {
            mode = chosen
            hovered = nil
            phase = .absorbing
            summary = raw.summary
        }
        launchFlights(for: raw, from: p)

        phaseTask?.cancel()
        phaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 480_000_000)
            guard let self, !Task.isCancelled else { return }
            self.controller.gulp()
            Haptics.heavy()
            switch chosen {
            case .hold:
                self.store.ingest(raw, source: .held, app: nil, copyToClipboard: true)
                withAnimation(Motion.bouncy) { self.phase = .saved }
                self.controller.setHold(.drop, false)
            case .airDrop:
                // Straight to AirDrop's own sheet; if it can't take these, the
                // share row instead.
                self.shareItems = raw.shareItems
                if let airDrop = NSSharingService(named: .sendViaAirDrop),
                   airDrop.canPerform(withItems: self.shareItems) {
                    withAnimation(Motion.bouncy) { self.phase = .sharing }
                    self.controller.setHold(.drop, false)
                    self.share(with: airDrop)
                } else {
                    self.shareServices = Self.services(for: self.shareItems)
                    withAnimation(Motion.bouncy) { self.phase = .sharing }
                    self.controller.setHold(.sharePicker, true)
                    self.controller.setHold(.drop, false)
                }
            case .convert:
                self.controller.setHold(.sharePicker, true)
                self.controller.setHold(.drop, false)
                if let format, self.formats.contains(format) {
                    self.pick(format)
                } else {
                    withAnimation(Motion.bouncy) { self.phase = .choosing }
                }
            case .share:
                self.shareItems = raw.shareItems
                self.shareServices = Self.services(for: self.shareItems)
                withAnimation(Motion.bouncy) { self.phase = .sharing }
                // Stay open while the user picks where to send it.
                self.controller.setHold(.sharePicker, true)
                self.controller.setHold(.drop, false)
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
            self.flights.removeAll()
        }
        return true
    }

    // MARK: Sharing

    private static let preferredServices: [NSSharingService.Name] = [
        .sendViaAirDrop, .composeEmail, .composeMessage,
        NSSharingService.Name("com.apple.Notes.SharingExtension"),
        NSSharingService.Name("com.apple.reminders.sharingextension"),
    ]

    private static func services(for items: [Any]) -> [NSSharingService] {
        preferredServices.compactMap(NSSharingService.init(named:)).filter { $0.canPerform(withItems: items) }
    }

    func share(with service: NSSharingService) {
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: shareItems)
        finishSharing()
    }

    /// The full system picker (every service, including third-party ones).
    func showMoreServices() {
        guard let host = hostView else { return }
        let l = dropLayout
        // Anchor under the drop zone (AppKit coordinates are bottom-up).
        let z = l.zone
        let rect = NSRect(x: z.midX - 1, y: host.bounds.height - z.maxY, width: 2, height: 2)
        let picker = NSSharingServicePicker(items: shareItems)
        NSApp.activate(ignoringOtherApps: true)
        picker.show(relativeTo: rect, of: host, preferredEdge: .minY)
        finishSharing(delay: 0.6)
    }

    func cancelSharing() { finishSharing() }

    private func finishSharing(delay: Double = 0.15) {
        controller.setHold(.sharePicker, false)
        phaseTask?.cancel()
        phaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.controller.collapse()
        }
    }

    // MARK: Converting

    /// Pictures and PDFs have something to choose first; the rest just start.
    func pick(_ format: Converter.Format) {
        switch format {
        case .png, .jpeg, .heic, .tiff, .pdf:
            withAnimation(Motion.bouncy) {
                target = format
                phase = .tuning
            }
        default: convert(to: format)
        }
    }

    func backToFormats() {
        guard phase == .tuning else { return }
        withAnimation(Motion.bouncy) {
            target = nil
            phase = .choosing
        }
    }

    func canStepLimit(_ by: Int) -> Bool {
        Self.limits.firstIndex(of: limit).map { Self.limits.indices.contains($0 + by) } ?? false
    }

    func stepLimit(_ by: Int) {
        guard canStepLimit(by), let i = Self.limits.firstIndex(of: limit) else { return }
        withAnimation(Motion.small) { limit = Self.limits[i + by] }
    }

    func convert(to format: Converter.Format, options: Converter.Options = .init()) {
        let files = convertFiles, id = UUID(), name = summary, shrinks = allPDFs
        guard !files.isEmpty else { return }
        conversionID = id
        withAnimation(Motion.bouncy) {
            target = format
            progress = 0
            note = nil
            phase = .converting
        }
        // Quick ones finish in view. A long film doesn't keep the island open
        // over your work: it closes, and comes back when it's done.
        holdOpen(for: 4)

        conversion = Task { @MainActor [weak self] in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("Lagoon-Convert-" + id.uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            var made: [URL] = [], note: String?, detail: String?, problem: String?
            for (i, file) in files.enumerated() {
                guard !Task.isCancelled else { return }
                do {
                    // A folder each, as a.png and a.jpg both become a.pdf.
                    let own = folder.appendingPathComponent("\(i)", isDirectory: true)
                    try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
                    let out = try await Converter.convert(file, to: format, options: options, in: own) { part in
                        let whole = (Double(i) + min(max(part, 0), 1)) / Double(files.count)
                        DispatchQueue.main.async {
                            MainActor.assumeIsolated {
                                guard let self, self.conversionID == id, whole > self.progress else { return }
                                self.progress = whole
                            }
                        }
                    }
                    made.append(out.url)
                    note = out.note ?? note
                    if files.count == 1 { detail = out.detail }
                } catch {
                    problem = (error as? Converter.Failure)?.message ?? error.localizedDescription
                }
            }
            guard let self, !Task.isCancelled else { return }
            if !made.isEmpty {
                do { try self.store.addConverted(made) } catch {
                    made = []
                    problem = error.localizedDescription
                }
            }
            let missed = files.count - made.count
            if made.isEmpty {
                self.show(.failed(problem ?? "Something went wrong"), id: id, format: format, name: name, note: nil,
                          shrinks: shrinks)
            } else {
                self.show(.converted, id: id, format: format, name: name,
                          note: missed > 0 ? "\(missed) of \(files.count) couldn’t be converted" : note ?? detail, shrinks: shrinks)
            }
        }
    }

    func cancelConversion() {
        conversion?.cancel()
        conversionID = nil
        controller.setHold(.sharePicker, false)
        controller.collapse()
    }

    /// Shows how a conversion ended, opening the island again if it had
    /// closed. Stays quiet if you've moved on to something else in there.
    private func show(_ result: Phase, id: UUID, format: Converter.Format, name: String, note: String?,
                      shrinks: Bool) {
        guard conversionID == id else { return }
        conversionID = nil
        let inView = controller.state == .drop
        guard inView ? phase == .converting
            : controller.state < .drop && !dragActive && !controller.screenLocked else { return }
        if !inView {
            resetTask?.cancel()
            resetNow()
            controller.setDropConverts(true)
        }
        withAnimation(Motion.bouncy) {
            mode = .convert
            target = format
            allPDFs = shrinks
            summary = name
            self.note = note
            phase = result
        }
        if inView { Haptics.heavy() } else { controller.enterDrop() }
        holdOpen(for: 3)
    }

    /// Keeps the island open for a while, after which it closes once the
    /// pointer has left.
    private func holdOpen(for seconds: Double) {
        controller.setHold(.sharePicker, true)
        convertHoldTask?.cancel()
        convertHoldTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.controller.setHold(.sharePicker, false)
        }
    }

    // MARK: Absorb flights

    private func launchFlights(for raw: RawCapture, from p: CGPoint) {
        let end = dropLayout.gullet
        var specs: [(NSImage?, String)] = []
        switch raw {
        case .files(let urls):
            specs = urls.prefix(4).map { (NSWorkspace.shared.icon(forFile: $0.path), "doc") }
        case .image(let d, _): specs = [(NSImage(data: d), "photo")]
        case .link: specs = [(nil, "link")]
        case .color: specs = [(nil, "paintpalette")]
        case .text, .richText: specs = [(nil, "text.alignleft")]
        }
        flights = specs.enumerated().map { i, spec in
            let jitter = CGFloat(i) * 9
            return Flight(start: CGPoint(x: p.x + jitter, y: p.y - jitter * 0.5), end: end,
                          image: spec.0, symbol: spec.1, delay: Double(i) * 0.05)
        }
    }

    // MARK: Reset

    private func stateChanged(_ state: IslandState) {
        if state == .drop {
            resetTask?.cancel()
            return
        }
        controller.setHold(.sharePicker, false)
        resetTask?.cancel()
        resetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, !Task.isCancelled, self.controller.state != .drop else { return }
            self.resetNow()
        }
    }

    private func resetNow() {
        phaseTask?.cancel()
        convertHoldTask?.cancel()
        formats = []
        allPDFs = false
        allPictures = false
        convertFiles = []
        target = nil
        progress = 0
        note = nil
        mode = nil
        hovered = nil
        phase = .idle
        flights = []
        shareItems = []
        shareServices = []
        summary = ""
    }
}
