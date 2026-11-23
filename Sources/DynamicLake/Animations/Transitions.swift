import SwiftUI

/// scale + blur + opacity, driven by a single 0…1 progress.
private struct BlurScaleModifier: ViewModifier {
    var visible: Bool
    var scale: CGFloat
    var blur: CGFloat
    var anchor: UnitPoint

    func body(content: Content) -> some View {
        content
            .scaleEffect(visible ? 1 : scale, anchor: anchor)
            .blur(radius: visible ? 0 : blur)
            .opacity(visible ? 1 : 0)
    }
}

/// Wings: squeezed sideways toward the notch centre (both wings pull in
/// under the notch), height untouched.
private struct WingSlideModifier: ViewModifier {
    var visible: Bool
    var blur: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: visible ? 1 : 0.55, y: 1, anchor: .center)
            .blur(radius: visible ? 0 : blur)
            .opacity(visible ? 1 : 0)
    }
}

/// Horizontal spread from the notch: narrow and tucked up under it, opening
/// out to both sides (and a touch downward) as it comes in.
private struct SpreadModifier: ViewModifier {
    var visible: Bool
    var blur: CGFloat

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: visible ? 1 : 0.45, y: visible ? 1 : 0.82, anchor: .top)
            .offset(y: visible ? 0 : -6)
            .blur(radius: visible ? 0 : blur)
            .opacity(visible ? 1 : 0)
    }
}

extension AnyTransition {
    /// Island content: in = spreads sideways out of the notch, blur 6→0
    /// (after the shape starts to widen); out = pulls back in toward the
    /// notch, blur 0→8 (before the shape shrinks).
    static var islandContent: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: SpreadModifier(visible: false, blur: 6),
                identity: SpreadModifier(visible: true, blur: 6)
            ).animation(Motion.contentIn),
            removal: .modifier(
                active: SpreadModifier(visible: false, blur: 8),
                identity: SpreadModifier(visible: true, blur: 8)
            ).animation(Motion.contentOut)
        )
    }

    /// Compact wing content: slides out of the notch to both sides with the
    /// wings (horizontal only, no vertical movement), and back in on removal.
    static var wingContent: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: WingSlideModifier(visible: false, blur: 4),
                identity: WingSlideModifier(visible: true, blur: 4)
            ).animation(Motion.reduceMotion ? Motion.crossFade : Motion.wings.delay(0.05)),
            removal: .modifier(
                active: WingSlideModifier(visible: false, blur: 6),
                identity: WingSlideModifier(visible: true, blur: 6)
            ).animation(Motion.contentOut)
        )
    }

    /// Switching between tabs inside the expanded island.
    static var tabContent: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: BlurScaleModifier(visible: false, scale: 0.96, blur: 6, anchor: .center),
                identity: BlurScaleModifier(visible: true, scale: 0.96, blur: 6, anchor: .center)
            ).animation(Motion.small.delay(0.04)),
            removal: .modifier(
                active: BlurScaleModifier(visible: false, scale: 0.96, blur: 6, anchor: .center),
                identity: BlurScaleModifier(visible: true, scale: 0.96, blur: 6, anchor: .center)
            ).animation(Motion.contentOut)
        )
    }
}

/// Buttons inside the island: press-down scale + hover brighten, on the small spring.
struct IslandButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        IslandButtonBody(configuration: configuration)
    }

    private struct IslandButtonBody: View {
        let configuration: ButtonStyle.Configuration
        // `@State` is a macro in current SDKs and the Command Line Tools ship
        // without SwiftUI's macro plugin, so State is used as a plain value.
        private let hovering = State(initialValue: false)

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? 0.9 : 1)
                .brightness(hovering.wrappedValue ? 0.12 : 0)
                .animation(Motion.small, value: configuration.isPressed)
                .animation(Motion.small, value: hovering.wrappedValue)
                // No haptics on hover or click: they're reserved for the island
                // itself opening, tab swipes and drop/alert moments.
                .onHover { hovering.wrappedValue = $0 }
        }
    }
}
