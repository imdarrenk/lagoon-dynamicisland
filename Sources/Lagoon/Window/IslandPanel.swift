import AppKit
import SwiftUI

/// Borderless, non-activating panel that sits above the menu bar, centred on
/// the notch. It is transparent everywhere; `IslandWindowManager` toggles
/// `ignoresMouseEvents` so only the visible island shape receives clicks.
final class IslandPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        isMovableByWindowBackground = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
    }

    /// Key status only while the Shelf search field is in use, so the island
    /// never steals keyboard focus otherwise.
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    /// Liquid Glass draws flat and matte in a window that isn't key, and the
    /// island almost never is (it must not take the keyboard). Report it as
    /// key so the glass always refracts. Key status itself is untouched:
    /// typing still goes to the app underneath. Use `hasKeyboard` for the
    /// real answer.
    override var isKeyWindow: Bool { true }
    var hasKeyboard: Bool { super.isKeyWindow }

    /// AppKit normally pushes windows below the menu bar; the island must not move.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Hosting view that accepts the first click even though the panel never
/// becomes key, so a single click on the notch expands it.
///
/// It is also the drag destination for the drop target; events are forwarded
/// to `dropHandler` in canvas coordinates (top-left origin).
final class IslandHostingView<Content: View>: NSHostingView<Content> {
    weak var dropHandler: DropCoordinator?
    /// Called on every drag move over the panel (keeps click-through in sync).
    var onDragMoved: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    required init(rootView: Content) {
        super.init(rootView: rootView)
        sizingOptions = []
        wantsLayer = true
        layer?.backgroundColor = .clear
        registerForDraggedTypes(ShelfCapture.acceptedTypes)
    }

    private func canvasPoint(_ sender: NSDraggingInfo) -> CGPoint {
        let p = convert(sender.draggingLocation, from: nil)
        return CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDragMoved?()
        return dropHandler?.draggingUpdated(at: canvasPoint(sender)) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        dropHandler?.draggingExited()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHandler?.draggingUpdated(at: canvasPoint(sender)) != []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHandler?.performDrop(sender.draggingPasteboard, at: canvasPoint(sender)) ?? false
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {}

    @MainActor required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
