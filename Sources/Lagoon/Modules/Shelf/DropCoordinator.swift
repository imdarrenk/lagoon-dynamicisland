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

    /// AirDrop, Share and Hold, stacked in the left column.
    private func tile(_ row: Int) -> CGRect {
        let h = (inner.height - Self.tileGap * 2) / 3
        return CGRect(x: inner.minX, y: inner.minY + CGFloat(row) * (h + Self.tileGap), width: leftWidth, height: h)
    }

    var airDropTile: CGRect { tile(0) }
    var shareTile: CGRect { tile(1) }
    var holdTile: CGRect { tile(2) }

    func tile(for mode: DropCoordinator.Mode) -> CGRect {
        switch mode {
        case .airDrop: airDropTile
        case .share: shareTile
        case .hold: holdTile
        }
    }

    var zone: CGRect {
        CGRect(x: inner.minX + leftWidth + Self.gap, y: inner.minY,
               width: inner.width - leftWidth - Self.gap, height: inner.height)
    }

    /// Where dropped things fly to: the camera housing.
    var gullet: CGPoint { CGPoint(x: island.midX, y: layout.notch.height * 0.45) }
}

/// Drives the drop target: which half is hovered, the chosen mode, the
/// absorb animation, and what happens with the dropped content (held on the
/// Shelf, or handed to a sharing service).
@MainActor
final class DropCoordinator: ObservableObject {
    enum Mode: Equatable, CaseIterable {
        case airDrop, share, hold

        var tint: Color {
            switch self {
            case .airDrop: Color(nsColor: .systemBlue)
            case .share: Color(nsColor: .systemCyan)
            case .hold: Color(nsColor: .systemOrange)
            }
        }
        var symbol: String {
            switch self {
            case .airDrop: "dot.radiowaves.up.forward"
            case .share: "square.and.arrow.up"
            case .hold: "tray.and.arrow.down"
            }
        }
        var title: String {
            switch self {
            case .airDrop: "AirDrop"
            case .share: "Share"
            case .hold: "Hold"
            }
        }
    }

    enum Target: Equatable {
        case tile(Mode), zone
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

    func dragApproached() {
        guard !internalDrag else { return }
        leaveTask?.cancel()
        leaveTask = nil
        dragActive = true
        controller.setHold(.drop, true)
        if controller.state != .drop {
            resetTask?.cancel()
            if phase != .hovering { resetNow() }
            controller.enterDrop()
        }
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
        let tile = Mode.allCases.first { l.tile(for: $0).insetBy(dx: -5, dy: -Self.tileSlack).contains(p) }
        let target: Target? = tile.map { .tile($0) } ?? (l.island.contains(p) ? .zone : nil)
        if target != hovered {
            withAnimation(Motion.small) {
                hovered = target
                if let tile { mode = tile }
            }
            if tile != nil { Haptics.tap() }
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
        mode = nil
        hovered = nil
        phase = .idle
        flights = []
        shareItems = []
        shareServices = []
        summary = ""
    }
}
