import AppKit
import SwiftUI

/// AppKit overlay on each Shelf card: click to copy, ⌘ / ⇧-click to
/// select, drag out (the whole selection when the card is part of it),
/// right-click menu and hover. AppKit because the island never becomes the
/// active app, and SwiftUI's hover and drag APIs assume an active window.
struct ShelfItemInteraction: NSViewRepresentable {
    let item: ShelfItem
    let store: ShelfStore
    let ui: ShelfUIState
    /// Visible items in order, for ⇧-click ranges and multi-item drags.
    let visible: [ShelfItem]
    let drop: DropCoordinator
    let controller: IslandController
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> ShelfItemNSView {
        let v = ShelfItemNSView()
        update(v)
        return v
    }

    func updateNSView(_ v: ShelfItemNSView, context: Context) { update(v) }

    private func update(_ v: ShelfItemNSView) {
        v.item = item
        v.store = store
        v.ui = ui
        v.visible = visible
        v.drop = drop
        v.controller = controller
        v.onHover = onHover
    }
}

/// A view that shows its own right-click menu, so the island's menu stays away.
protocol OwnsContextMenu: NSView {}

final class ShelfItemNSView: NSView, OwnsContextMenu {
    var item: ShelfItem?
    weak var store: ShelfStore?
    weak var ui: ShelfUIState?
    var visible: [ShelfItem] = []
    weak var drop: DropCoordinator?
    weak var controller: IslandController?
    var onHover: ((Bool) -> Void)?

    private var downPoint: NSPoint?
    private var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func mouseDown(with event: NSEvent) {
        downPoint = convert(event.locationInWindow, from: nil)
        dragging = false
    }

    /// The selection, in shelf order, when this card is part of it.
    private var group: [ShelfItem] {
        guard let item else { return [] }
        guard let ui, ui.selection.count > 1, ui.selection.contains(item.id) else { return [item] }
        return visible.filter { ui.selection.contains($0.id) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let start = downPoint, let store else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        dragging = true
        ShelfDrag.begin(group, store: store, drop: drop, from: self, at: p, event: event) { [weak ui] in
            ui?.selection.removeAll()
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil }
        guard !dragging, let item, let store else { return }
        let mods = event.modifierFlags
        if mods.contains(.command) {
            ui?.toggle(item.id)
        } else if mods.contains(.shift) {
            ui?.extend(to: item.id, in: visible.map(\.id))
        } else if event.clickCount >= 2, item.canOpen {
            store.open(item)
            controller?.collapse()
        } else {
            ui?.selection.removeAll()
            store.copy(item)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let item, let store else { return }
        let controller = controller
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ action: @escaping () -> Void) {
            let mi = ClosureMenuItem(title: title, action: action)
            mi.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(mi)
        }
        func addShare(_ items: [ShelfItem]) {
            guard let share = ShelfShare(items, store: store, controller: controller)?.menuItem else { return }
            share.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: nil)
            menu.addItem(share)
        }
        let group = group
        if group.count > 1 {
            let ui = ui
            add("Copy \(group.count) Items", "doc.on.doc") { store.copy(group) }
            if group.contains(where: \.isFileLike) {
                add("Show in Finder", "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting(group.flatMap { i -> [URL] in
                        if case .files(let refs) = i.content { return refs.map(\.workingURL) }
                        return []
                    })
                }
            }
            addShare(group)
            menu.addItem(.separator())
            add("Deselect", "checkmark.circle") { ui?.selection.removeAll() }
            add("Delete \(group.count) Items", "trash") {
                store.remove(ids: Set(group.map(\.id)))
                ui?.selection.removeAll()
            }
        } else {
            add("Copy", "doc.on.doc") { store.copy(item) }
            if item.canOpen { add("Open", "arrow.up.forward.app") { store.open(item) } }
            if item.isFileLike { add("Show in Finder", "folder") { store.reveal(item) } }

            addShare([item])

            menu.addItem(.separator())
            add(item.pinned ? "Unpin" : "Pin", item.pinned ? "pin.slash" : "pin") { store.togglePin(item) }
            add("Delete", "trash") { store.remove(item) }
        }

        // Keep the island open while the menu (or a share sheet from it) is up.
        controller?.setHold(.sharePicker, true)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { controller?.setHold(.sharePicker, false) }
    }
}

/// Starts a drag of one or more Shelf items. Drags only ever copy, so the
/// Shelf keeps its own file; held items then prompt "Remove from Shelf?".
@MainActor
enum ShelfDrag {
    static func begin(_ items: [ShelfItem], store: ShelfStore, drop: DropCoordinator?,
                      from view: NSView, at p: NSPoint, event: NSEvent, onDropped: (() -> Void)? = nil) {
        let size = NSSize(width: 56, height: 56)
        var dragItems: [NSDraggingItem] = []
        for item in items {
            let image = dragImage(for: item, store: store)
            for writer in store.writers(for: item) {
                let di = NSDraggingItem(pasteboardWriter: writer)
                let o = CGFloat(min(dragItems.count, 6)) * 4
                di.setDraggingFrame(NSRect(x: p.x - size.width / 2 + o, y: p.y - size.height / 2 - o,
                                           width: size.width, height: size.height), contents: image)
                dragItems.append(di)
            }
        }
        guard !dragItems.isEmpty else { return }
        drop?.beginInternalDrag()
        let source = ShelfDragSource.shared
        source.drop = drop
        source.store = store
        source.held = Set(items.filter { $0.source == .held }.map(\.id))
        source.onDropped = onDropped
        let session = view.beginDraggingSession(with: dragItems, event: event, source: source)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .stack
    }

    static func dragImage(for item: ShelfItem, store: ShelfStore) -> NSImage {
        switch item.content {
        case .files(let refs):
            if let first = refs.first { return NSWorkspace.shared.icon(forFile: first.url.path) }
        case .image(let b, _, _):
            if let img = ThumbnailCache.shared.cached("i:\(b):\(ShelfCardSize.tile)") ?? NSImage(contentsOf: store.blobURL(b)) {
                return img
            }
        default: break
        }
        let symbol: String = switch item.content {
        case .link: "link"
        case .color: "paintpalette"
        default: "text.alignleft"
        }
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: 32, height: 32))
    }
}

enum ShelfCardSize { static let tile: CGFloat = 74 }

/// Long-lived drag source (the card view may disappear mid-drag when the
/// island collapses).
final class ShelfDragSource: NSObject, NSDraggingSource {
    static let shared = ShelfDragSource()
    weak var drop: DropCoordinator?
    weak var store: ShelfStore?
    /// The dragged items that are held (not clipboard history).
    var held: Set<UUID> = []
    var onDropped: (() -> Void)?

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        MainActor.assumeIsolated {
            drop?.endInternalDrag()
            if !held.isEmpty, !operation.isEmpty {
                store?.lend(ids: held)
                onDropped?()
                store?.onHandOff?(held)
            }
            onDropped = nil
        }
    }
}

final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler() }
}

// MARK: Search field

/// AppKit text field (SwiftUI focus APIs are macro-based and unavailable
/// with the Command Line Tools). Clicking it, or ⌃⌘V, lets the panel take
/// key status; Return copies the first result, Esc closes the island.
struct ShelfSearchField: NSViewRepresentable {
    @ObservedObject var ui: ShelfUIState
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> SearchTextField {
        let f = SearchTextField(placeholder: "Search")
        f.delegate = context.coordinator
        f.onMouseDown = { [weak ui] in ui?.wantsKeyboard?() }
        context.coordinator.lastToken = ui.focusToken
        return f
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SearchTextField, context: Context) -> CGSize? {
        SearchTextField.size(for: proposal)
    }

    func updateNSView(_ f: SearchTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != ui.query { f.stringValue = ui.query }
        if context.coordinator.lastToken != ui.focusToken {
            context.coordinator.lastToken = ui.focusToken
            f.focusWhenPossible()
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ShelfSearchField
        var lastToken = 0

        init(_ parent: ShelfSearchField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let f = note.object as? NSTextField else { return }
            let text = f.stringValue
            MainActor.assumeIsolated { parent.ui.query = text }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            MainActor.assumeIsolated {
                switch sel {
                case #selector(NSResponder.insertNewline(_:)): parent.onSubmit(); return true
                case #selector(NSResponder.cancelOperation(_:)):
                    if parent.ui.query.isEmpty { parent.onCancel() } else { parent.ui.query = "" }
                    return true
                default: return false
                }
            }
        }
    }
}

/// The one text field style in the island: as tall as the 30 pt circle
/// buttons beside it, a capsule, padded text centred vertically.
final class SearchTextField: NSTextField {
    static let height: CGFloat = 30
    static let fontSize: CGFloat = 12.5

    var onMouseDown: (() -> Void)?
    private var pendingFocus = false

    convenience init(placeholder: String) {
        self.init(frame: NSRect(x: 0, y: 0, width: 120, height: Self.height))
        let font = NSFont.systemFont(ofSize: Self.fontSize, weight: .medium)
        self.font = font
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        textColor = .white
        cell?.usesSingleLineMode = true
        cell?.lineBreakMode = .byTruncatingTail
        wantsLayer = true
        layer?.cornerRadius = Self.height / 2
        layer?.cornerCurve = .continuous
        // The glass capsule behind it is drawn by SwiftUI (`glassField()`).
        layer?.backgroundColor = NSColor.clear.cgColor
        placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .foregroundColor: NSColor.white.withAlphaComponent(0.35), .font: font,
        ])
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    /// Fill the offered width; the height is always the button height
    /// (AppKit's own intrinsic height, ~16 pt, otherwise wins).
    static func size(for proposal: ProposedViewSize) -> CGSize {
        CGSize(width: proposal.width ?? 120, height: height)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.height)
    }

    override class var cellClass: AnyClass? {
        get { PaddedTextFieldCell.self }
        set {}
    }

    override func mouseDown(with event: NSEvent) {
        if (window as? IslandPanel)?.hasKeyboard != true { onMouseDown?() }
        super.mouseDown(with: event)
    }

    func focusWhenPossible() {
        pendingFocus = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.applyFocus() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if pendingFocus { DispatchQueue.main.async { [weak self] in self?.applyFocus() } }
    }

    private func applyFocus() {
        guard pendingFocus, let window else { return }
        pendingFocus = false
        window.makeFirstResponder(self)
    }
}

/// Text field cell with horizontal padding inside its rounded background.
final class PaddedTextFieldCell: NSTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        var r = super.drawingRect(forBounds: rect.insetBy(dx: 12, dy: 0))
        let h = cellSize(forBounds: r).height
        if h < r.height {
            r.origin.y += ((r.height - h) / 2).rounded()
            r.size.height = h
        }
        return r
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor: NSText,
                       delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: drawingRect(forBounds: rect), in: controlView, editor: editor,
                   delegate: delegate, event: event)
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor: NSText,
                         delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: drawingRect(forBounds: rect), in: controlView, editor: editor,
                     delegate: delegate, start: start, length: length)
    }
}

/// One trip to the system share picker, from a card's menu or the header's
/// Share button. Once the items have been sent, held ones prompt
/// "Remove from Shelf?".
@MainActor
final class ShelfShare: NSObject, NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    private let ids: Set<UUID>
    private let picker: NSSharingServicePicker
    private weak var store: ShelfStore?
    private weak var controller: IslandController?

    /// AppKit only holds its delegates weakly. The latest picker, and
    /// anything still being sent.
    private static var latest: ShelfShare?
    private static var sending: Set<ShelfShare> = []

    init?(_ items: [ShelfItem], store: ShelfStore, controller: IslandController?) {
        let things = items.flatMap { store.shareItems(for: $0) }
        guard !things.isEmpty else { return nil }
        ids = Set(items.filter { $0.source == .held }.map(\.id))
        picker = NSSharingServicePicker(items: things)
        self.store = store
        self.controller = controller
        super.init()
        picker.delegate = self
        Self.latest = self
    }

    var menuItem: NSMenuItem { picker.standardShareMenuItem }

    /// Opens the picker under a button, keeping the island open until a
    /// service is chosen or it's dismissed.
    func show(from view: NSView) {
        controller?.setHold(.sharePicker, true)
        NSApp.activate(ignoringOtherApps: true)
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    nonisolated func sharingServicePicker(_ picker: NSSharingServicePicker,
                                          delegateFor service: NSSharingService) -> NSSharingServiceDelegate? { self }

    nonisolated func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        MainActor.assumeIsolated {
            controller?.setHold(.sharePicker, false)
            guard service != nil else { return }
            store?.lend(ids: ids)
            Self.sending.insert(self)
        }
    }

    nonisolated func sharingService(_ service: NSSharingService, didShareItems items: [Any]) {
        MainActor.assumeIsolated {
            Self.sending.remove(self)
            guard !ids.isEmpty else { return }
            store?.lend(ids: ids)
            store?.onHandOff?(ids)
        }
    }

    nonisolated func sharingService(_ service: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        MainActor.assumeIsolated { _ = Self.sending.remove(self) }
    }
}

/// Hands SwiftUI the NSView behind a button, to anchor AppKit popovers on.
struct ViewAnchor: NSViewRepresentable {
    let box: AnchorBox
    func makeNSView(context: Context) -> NSView { let v = NSView(); box.view = v; return v }
    func updateNSView(_ nsView: NSView, context: Context) { box.view = nsView }
}

final class AnchorBox { weak var view: NSView? }
