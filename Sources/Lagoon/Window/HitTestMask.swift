import AppKit
import SwiftUI

/// Decides whether a global mouse location is "on" the island.
///
/// The panel is a large transparent canvas; AppKit would swallow clicks on
/// its transparent parts. Instead the panel ignores mouse events by default and
/// `IslandWindowManager` only turns them on while the cursor is inside the
/// island's outline (the same `NotchShape` path, slightly padded).
enum HitTestMask {
    /// - Parameters:
    ///   - point: global screen coordinates (`NSEvent.mouseLocation`).
    ///   - panelFrame: the island panel's frame in global coordinates.
    ///   - metrics: the island's *target* metrics (where it is heading).
    ///   - padding: extra tolerance around the outline.
    static func contains(_ point: CGPoint, panelFrame: CGRect, metrics: IslandMetrics,
                         padding: CGFloat, bottomPadding: CGFloat, shift: CGFloat = 0) -> Bool {
        guard panelFrame.contains(point) || abs(point.y - panelFrame.maxY) < 1 else { return false }
        // Convert to the SwiftUI canvas space (top-left origin).
        let local = CGPoint(x: point.x - panelFrame.minX - shift, y: panelFrame.maxY - point.y)
        let canvas = CGRect(origin: .zero, size: panelFrame.size)
        let padded = metrics.inset(by: padding, bottom: bottomPadding)
        // Clamp y so a cursor pinned to the very top edge still counts.
        let probe = CGPoint(x: local.x, y: max(local.y, 0.5))
        return NotchShape(padded).path(in: canvas).contains(probe)
    }
}
