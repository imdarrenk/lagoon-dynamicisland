import AppKit

/// Physical notch description for one screen, in points.
///
/// On notched MacBooks the notch is the strip between `auxiliaryTopLeftArea`
/// and `auxiliaryTopRightArea`; its height equals `safeAreaInsets.top`.
/// Screens without a notch get a *virtual* notch the size of a small pill that
/// sits in the menu bar (the full floating-pill mode arrives in Phase 6).
struct NotchGeometry: Equatable {
    /// The screen's frame in global (bottom-left origin) coordinates.
    var screenFrame: CGRect
    /// Size of the hardware (or virtual) notch.
    var notchSize: CGSize
    /// Global x coordinate of the notch centre.
    var notchCenterX: CGFloat
    var hasNotch: Bool
    var backingScale: CGFloat
    var displayID: CGDirectDisplayID

    static let fallbackNotchSize = CGSize(width: 190, height: 24)

    static func detect(for screen: NSScreen) -> NotchGeometry {
        let frame = screen.frame
        let scale = screen.backingScaleFactor
        let topInset = screen.safeAreaInsets.top

        if topInset > 0,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            // Widths are robust to whichever coordinate space the aux rects use.
            let notchWidth = frame.width - left.width - right.width
            let centerX = frame.minX + left.width + notchWidth / 2
            return NotchGeometry(
                screenFrame: frame,
                notchSize: CGSize(width: pixelAlign(notchWidth, scale), height: pixelAlign(topInset, scale)),
                notchCenterX: centerX,
                hasNotch: true,
                backingScale: scale,
                displayID: screen.displayID
            )
        }

        // No notch: use the menu bar height so the virtual notch sits inside it.
        let menuBar = frame.maxY - screen.visibleFrame.maxY
        let height = menuBar > 0 ? menuBar : fallbackNotchSize.height
        return NotchGeometry(
            screenFrame: frame,
            notchSize: CGSize(width: fallbackNotchSize.width, height: pixelAlign(height, scale)),
            notchCenterX: frame.midX,
            hasNotch: false,
            backingScale: scale,
            displayID: screen.displayID
        )
    }

    private static func pixelAlign(_ v: CGFloat, _ scale: CGFloat) -> CGFloat {
        (v * scale).rounded() / scale
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    var hasNotch: Bool { safeAreaInsets.top > 0 && auxiliaryTopLeftArea != nil }

    /// Built-in panels are named e.g. "Built-in Liquid Retina XDR Display".
    var displayName: String { localizedName }
}
