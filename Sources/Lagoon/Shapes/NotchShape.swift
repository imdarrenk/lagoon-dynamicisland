import SwiftUI

/// Size and corner description of the island. All four values animate.
struct IslandMetrics: Equatable {
    /// Width of the body (between the two inverted top corners).
    var width: CGFloat
    var height: CGFloat
    /// Radius of the inverted ("flared") corners where the island meets the screen edge.
    var topRadius: CGFloat
    /// Radius of the continuous bottom corners.
    var bottomRadius: CGFloat

    /// Total horizontal extent including the flares.
    var outerWidth: CGFloat { width + topRadius * 2 }

    func inset(by pad: CGFloat, bottom: CGFloat? = nil) -> IslandMetrics {
        IslandMetrics(width: width + pad * 2, height: height + (bottom ?? pad),
                      topRadius: topRadius, bottomRadius: bottomRadius + pad)
    }
}

/// The notch outline: a body hanging from the top edge of its rect (centred
/// horizontally) with continuous "squircle" bottom corners and inverted outer
/// top corners, so it melts into the screen edge like the hardware notch.
///
/// Everything is drawn as ONE closed outline (no overlapping sub-paths), which
/// avoids anti-aliasing seams between the flares and the body.
struct NotchShape: Shape {
    var width: CGFloat
    var height: CGFloat
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    init(_ m: IslandMetrics, floor: CGSize = .zero) {
        self.floor = floor
        width = m.width
        height = m.height
        topRadius = m.topRadius
        bottomRadius = m.bottomRadius
    }

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(width, height), AnimatablePair(topRadius, bottomRadius)) }
        set {
            width = newValue.first.first
            height = newValue.first.second
            topRadius = newValue.second.first
            bottomRadius = newValue.second.second
        }
    }

    /// How far the continuous corner's curve starts before the corner point,
    /// relative to its nominal radius (Apple's continuous corners use ~1.28).
    private static let continuousFactor: CGFloat = 1.28

    /// Never smaller than this (the hardware notch), even mid-spring.
    var floor: CGSize = .zero

    func path(in rect: CGRect) -> Path {
        let w = max(width, floor.width - topRadius * 2, 0)
        let h = max(height, floor.height, 0)
        guard w > 0.5, h > 0.5 else { return Path() }

        let tr = max(0, min(topRadius, h / 2))
        // The continuous corner needs `k` points on each side.
        let maxK = max(0, min(h - tr, w / 2))
        let k = min(max(bottomRadius, 0) * Self.continuousFactor, maxK)

        let minX = rect.midX - w / 2
        let maxX = rect.midX + w / 2
        let top = rect.minY
        let bottom = rect.minY + h

        var p = Path()
        // Left flare: from the screen edge, curving down into the body side.
        p.move(to: CGPoint(x: minX - tr, y: top))
        p.addQuadCurve(to: CGPoint(x: minX, y: top + tr), control: CGPoint(x: minX, y: top))
        p.addLine(to: CGPoint(x: minX, y: bottom - k))
        // Bottom-left continuous corner.
        p.addCurve(to: CGPoint(x: minX + k, y: bottom),
                   control1: CGPoint(x: minX, y: bottom - k * 0.33),
                   control2: CGPoint(x: minX + k * 0.33, y: bottom))
        p.addLine(to: CGPoint(x: maxX - k, y: bottom))
        // Bottom-right continuous corner.
        p.addCurve(to: CGPoint(x: maxX, y: bottom - k),
                   control1: CGPoint(x: maxX - k * 0.33, y: bottom),
                   control2: CGPoint(x: maxX, y: bottom - k * 0.33))
        p.addLine(to: CGPoint(x: maxX, y: top + tr))
        // Right flare back up to the screen edge.
        p.addQuadCurve(to: CGPoint(x: maxX + tr, y: top), control: CGPoint(x: maxX, y: top))
        p.closeSubpath()
        return p
    }
}
