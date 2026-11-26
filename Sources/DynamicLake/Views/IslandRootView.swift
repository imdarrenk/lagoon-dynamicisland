import SwiftUI

/// Root of the island panel: the black notch shape, the state's content
/// clipped to the same (animated) shape, the split bubble, plus hover
/// breathe, takeover squish and shadow.
struct IslandRootView: View {
    @ObservedObject var controller: IslandController
    @ObservedObject private var prefs = Preferences.shared
    let modules: ModuleHub
    @Namespace private var namespace

    var body: some View {
        let shape = NotchShape(controller.shape, floor: controller.layout.notch)
        let layout = controller.layout
        let expanded = controller.state >= .drop
        let breathe = controller.breatheScale

        ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                // The mirror covers the whole island, so it sits on plain
                // black: glass behind it only showed through as grey while
                // the camera faded out on close.
                IslandSurface(shape: shape, glass: IslandController.glassy(controller.state)
                                  && (controller.surfaceGlass || controller.bodyGlass)
                                  && !(controller.state == .expanded && controller.selectedTab == .mirror),
                              present: controller.state != .idle,
                              notchFraction: layout.notch.height / max(controller.targetMetrics.height, 1))

                ZStack(alignment: .top) {
                    content(layout: layout)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    FlyingArtwork(service: modules.nowPlaying, controller: controller)
                    FlyingVisualiser(service: modules.nowPlaying, controller: controller)
                }
                .mask(shape.fill(Color.black))
            }
            .contentShape(shape)
            .onTapGesture {
                // While picking a share service, a stray click must not
                // turn the drop target into the expanded island.
                if controller.state == .drop, modules.drop.phase != .saved { return }
                controller.handleTap()
            }
            // Press and hold a closed event heads-up to peek at it.
            .gesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in controller.holdPeek() },
                     including: controller.state == .compact ? .all : .subviews)
            .scaleEffect(x: controller.squish.width * breathe, y: controller.squish.height * breathe,
                         anchor: .top)

            // Expanded / drop have no wings: the HUD floats just below.
            if expanded, controller.isActive(.hud) {
                HUDBadge(hud: modules.hud)
                    .offset(y: controller.shape.height + 8
                            + (controller.state == .expanded ? layout.tabBarGap + layout.tabBarSize.height : 0))
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }

            if controller.state == .expanded {
                IslandTabBar(controller: controller, shelf: modules.shelf)
                    .offset(y: controller.expandedHeight + layout.tabBarGap)
                    .animation(Motion.expand, value: controller.expandedHeight)
                    .transition(.asymmetric(
                        // No scale: glass ignores it and would sit full size
                        // inside a shrunken bar.
                        insertion: .opacity.combined(with: .offset(y: -8)).animation(Motion.expand.delay(0.08)),
                        removal: .opacity.animation(.easeOut(duration: 0.1))))
            }

            AbsorbLayer(drop: modules.drop)
        }
        .animation(Motion.small, value: expanded && controller.isActive(.hud))
        .animation(Motion.expand, value: controller.state == .expanded)
        .opacity(controller.islandOpacity)
        .animation(Motion.small, value: controller.islandOpacity)
        .frame(width: layout.canvasSize.width, height: layout.canvasSize.height, alignment: .top)
        .environment(\.colorScheme, .dark)
        .environment(\.islandHovering, controller.isHovering)
        .environment(\.glassReady, controller.surfaceGlass)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Dynamic Lake")
    }

    @ViewBuilder
    private func content(layout: IslandLayout) -> some View {
        switch controller.state {
        case .idle:
            EmptyView()
        case .compact:
            ZStack(alignment: .top) {
            if let primary = controller.primary {
                ActivityCompactView(activity: primary, modules: modules, controller: controller, layout: layout, namespace: namespace)
                    .id(primary.id)
                    .transition(.wingContent)
                    // Swipe-up dismissal: drawn back toward the notch.
                    .opacity(controller.dismissing ? 0 : 1)
                    .blur(radius: controller.dismissing ? 4 : 0)
                    .scaleEffect(controller.dismissing ? 0.8 : 1, anchor: .top)
                    .scaleEffect(controller.switcherContentScale, anchor: .top)
            }
            if controller.switcherOpen {
                SwitcherDots(ids: controller.ongoing.map(\.id), current: controller.primary?.id)
                    .padding(.top, layout.compactHeight + 2)
                    .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .top)))
            }
            }
            .animation(Motion.small, value: controller.switcherOpen)
        case .peek:
            if let id = controller.peekActivity {
                ActivityPeekView(activity: id, modules: modules, layout: layout, namespace: namespace)
                    .transition(.islandContent)
            }
        case .drop:
            DropTargetView(drop: modules.drop, layout: layout)
                .frame(width: layout.drop.width, height: layout.drop.height)
                .transition(.islandContent)
        case .expanded:
            ExpandedView(controller: controller, modules: modules, layout: layout, namespace: namespace)
                // The mirror also runs under the top flares, or they show
                // the surface (grey over a light menu bar) beside the camera.
                .frame(width: controller.expandedWidth
                           + (controller.selectedTab == .mirror ? controller.shape.topRadius * 2 : 0),
                       height: controller.expandedHeight)
                .transition(controller.selectedTab == .mirror
                            ? .mirrorClose(scale: layout.notch.width
                                           / max(1, controller.expandedWidth + controller.shape.topRadius * 2))
                            : .islandContent)
        }
    }

    /// Secondary activity, beside the compact island.
    @ViewBuilder
    private func bubble(layout: IslandLayout) -> some View {
        let size = layout.bubbleSize
        ZStack {
            if controller.state == .compact, let secondary = controller.secondary {
                SplitBubble(activity: secondary, modules: modules, size: size)
                    .transition(.droplet(size: size))
            }
        }
        .frame(width: size, height: size)
        .offset(x: controller.shape.outerWidth / 2 + 6 + size / 2, y: 1)
    }
}

/// Page dots under the wings while the hover switcher is open: one per
/// ongoing activity, the shown one brighter and wider.
private struct SwitcherDots: View {
    let ids: [ActivityID]
    let current: ActivityID?

    var body: some View {
        HStack(spacing: 4) {
            if ids.count > 1 {
                ForEach(ids, id: \.self) { id in
                    Capsule()
                        .fill(.white.opacity(id == current ? 0.9 : 0.3))
                        .frame(width: id == current ? 10 : 4, height: 4)
                }
            }
        }
        .animation(Motion.small, value: current)
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}
