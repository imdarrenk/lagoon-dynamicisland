import AppKit
import SwiftUI

/// The global motion spec. Every animation in the app comes from here, so
/// "animation speed" and Reduce Motion are handled in one place.
///
/// SwiftUI springs are interruptible by construction: retargeting a property
/// mid-flight keeps its current position and velocity.
enum Motion {
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    private static var speed: Double { Preferences.shared.animationSpeed }

    private static func spring(_ response: Double, _ damping: Double) -> Animation {
        if reduceMotion { return crossFade }
        return .spring(response: response / speed, dampingFraction: damping)
    }

    /// Reduce Motion replacement: a short critically damped fade (no morph bounce).
    static var crossFade: Animation { .smooth(duration: 0.18) }

    /// Expand / collapse of the island shape. Underdamped so the island
    /// carries its momentum a little past the target and settles back,
    /// like something with weight; springs keep velocity when retargeted.
    static var expand: Animation { spring(0.44, 0.72) }
    /// Artwork and visualiser settle to this size while media is paused.
    static let pausedScale: CGFloat = 0.86
    /// How long a width / height spring takes to come to rest closely enough
    /// for Liquid Glass (which jumps straight to the final shape) to appear.
    static let glassSettle: Double = 0.45
    /// The island's glass handing back to black as it closes.
    static let glassOutDuration: Double = 0.26
    static var glassOut: Animation { .easeInOut(duration: glassOutDuration) }
    /// Shrinking back towards the notch: a touch of rebound as it lands.
    /// Any undershoot is clamped by the notch floor, so it never shows a gap.
    static var collapse: Animation { spring(0.4, 0.86) }
    /// Compact wings sliding out of the notch.
    static var wings: Animation { spring(0.35, 0.82) }
    /// Bouncy alerts (charging, AirPods).
    static var bouncy: Animation { spring(0.5, 0.62) }
    /// Small UI: buttons, icons, hover.
    static var small: Animation { spring(0.25, 0.9) }

    /// Content appearing after the shape has started to open.
    static var contentIn: Animation {
        reduceMotion ? crossFade : spring(0.38, 0.86).delay(0.1 / speed)
    }
    /// Content leaving: quick, so it is gone before the shape shrinks.
    static var contentOut: Animation { reduceMotion ? crossFade : spring(0.2, 1.0) }

    /// Delay between the width and height phases of the morph (spec: 40 ms).
    static var morphStagger: Double { reduceMotion ? 0 : 0.04 / speed }
    /// Opening: how far the sideways stretch leads the drop, so details
    /// spread out of the notch to the sides before the island grows down.
    static var openStagger: Double { reduceMotion ? 0 : 0.11 / speed }
    /// How long the content gets to fade/blur out before the shape collapses.
    static var collapseLead: Double { reduceMotion ? 0 : 0.07 / speed }
}
