import AppKit
import SwiftUI

private let folderBlue = Color(red: 0.42, green: 0.72, blue: 1.0)

extension ShelfStore {
    /// Files count one each; snippets, images and links count as one.
    var heldCount: Int {
        held.reduce(0) { n, item in
            if case .files(let refs) = item.content { return n + refs.count }
            return n + 1
        }
    }
}

/// Wings while something is held: a folder on the left, how many things
/// are in it on the right. Dragging anywhere on it pulls everything out.
struct ShelfCompactView: View {
    @ObservedObject var store: ShelfStore
    let drop: DropCoordinator
    let controller: IslandController
    let layout: IslandLayout

    var body: some View {
        let count = store.heldCount
        WingsView(layout: layout) {
            ShelfFolderIcon(count: count, size: 17)
        } trailing: {
            Text("\(count)")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(folderBlue)
                .contentTransition(.numericText())
                .animation(Motion.small, value: count)
        }
        .overlay(ShelfFolderDrag(store: store, drop: drop, controller: controller))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Shelf, \(count) \(count == 1 ? "item" : "items"). Drag to take them all out.")
    }
}

struct ShelfBubbleView: View {
    @ObservedObject var store: ShelfStore
    let size: CGFloat

    var body: some View {
        ShelfFolderIcon(count: store.heldCount, size: size * 0.42)
    }
}

/// Folder glyph that fills as items arrive and bounces on each change.
private struct ShelfFolderIcon: View {
    let count: Int
    let size: CGFloat

    var body: some View {
        Image(systemName: count > 0 ? "folder.fill" : "folder")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(folderBlue)
            .symbolEffect(.bounce, value: count)
    }
}

/// AppKit overlay on the folder wings: a click opens the Shelf, a drag
/// takes every held item out at once (moved, like the cards).
private struct ShelfFolderDrag: NSViewRepresentable {
    let store: ShelfStore
    let drop: DropCoordinator
    let controller: IslandController

    func makeNSView(context: Context) -> ShelfFolderNSView { update(ShelfFolderNSView()) }
    func updateNSView(_ v: ShelfFolderNSView, context: Context) { _ = update(v) }

    private func update(_ v: ShelfFolderNSView) -> ShelfFolderNSView {
        v.store = store
        v.drop = drop
        v.controller = controller
        return v
    }
}

final class ShelfFolderNSView: NSView {
    weak var store: ShelfStore?
    weak var drop: DropCoordinator?
    weak var controller: IslandController?
    private var downPoint: NSPoint?
    private var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        downPoint = convert(event.locationInWindow, from: nil)
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let start = downPoint, let store else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard hypot(p.x - start.x, p.y - start.y) > 4 else { return }
        dragging = true
        ShelfDrag.begin(store.held, store: store, drop: drop, from: self, at: p, event: event)
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil }
        guard !dragging else { return }
        controller?.showShelf()
    }
}
