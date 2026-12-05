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

/// The Shelf's peek (hovering it while tucked, or swiping to it): what's
/// held, with icons of the first few files.
struct ShelfPeekView: View {
    @ObservedObject var store: ShelfStore
    let layout: IslandLayout

    var body: some View {
        let size = layout.peekDevice
        let count = store.heldCount
        let files = store.held.flatMap { item -> [FileRef] in
            if case .files(let refs) = item.content { return refs }
            return []
        }
        VStack(spacing: 0) {
            Color.clear.frame(height: layout.notch.height)
            HStack(spacing: 12) {
                ShelfFolderIcon(count: count, size: 14)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(.white.opacity(0.08)))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Shelf")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(subtitle(count))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                // The first few files, fanned slightly like a stack.
                HStack(spacing: -10) {
                    ForEach(Array(files.prefix(3).enumerated()), id: \.offset) { i, ref in
                        Image(nsImage: NSWorkspace.shared.icon(forFile: ref.path))
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 28, height: 28)
                            .rotationEffect(.degrees(Double(i - 1) * 6))
                            .zIndex(Double(3 - i))
                    }
                }
                .fixedSize()
            }
            .padding(.horizontal, size.bottomRadius * 0.8)
            .frame(height: layout.peekRow - 14)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
        }
        .frame(width: size.width, height: size.height)
    }

    private func subtitle(_ count: Int) -> String {
        let items = count == 1 ? "1 item" : "\(count) items"
        guard let first = store.held.first?.title, !first.isEmpty else { return items }
        return count == 1 ? first : "\(first) and \(count - 1) more"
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
