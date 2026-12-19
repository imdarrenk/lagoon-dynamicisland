import SwiftUI

/// Root of the island panel: the black notch shape, the state's content
/// clipped to the same (animated) shape, the split bubble, plus hover
/// breathe, takeover squish and shadow.
struct IslandRootView: View {
    @ObservedObject var controller: IslandController
    @ObservedObject private var prefs = Preferences.shared
    let modules: ModuleHub
    @Namespace private var namespace

    private var showsTabBar: Bool { controller.state == .expanded && !controller.showsLockPanel && !controller.tuning }

    var body: some View {
        let shape = NotchShape(controller.trimmed(controller.shape), floor: controller.layout.notch)
        let layout = controller.layout
        let expanded = controller.state >= .drop
        let breathe = controller.breatheScale
        let shift = controller.islandShift()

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
                // Dragged up towards the notch: the content goes with it.
                // Trimmed beside the bubble: the content stays where it was,
                // and the shorter outline cuts off the right wing.
                .offset(x: -shift)
                .opacity(1 - controller.tuckProgress)
                .blur(radius: controller.tuckProgress * 4)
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
            // Tab pull: the far side reaches after the fingers, the near
            // side stays put.
            .scaleEffect(x: 1 + abs(controller.tabPull) / max(controller.shape.width, 1), y: 1, anchor: .top)
            .offset(x: controller.tabPull / 2 + shift)
            .animation(Motion.wings, value: shift)

            // No wings and no tab bar (drop target, lock panel): the HUD
            // floats just below. With the tab bar, the bar itself shows it.
            if expanded, controller.isActive(.hud), !showsTabBar {
                HUDBadge(hud: modules.hud)
                    .offset(y: controller.shape.height + 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
            }

            if showsTabBar {
                IslandTabBar(controller: controller, shelf: modules.shelf, hud: modules.hud)
                    .offset(y: controller.expandedHeight + layout.tabBarGap)
                    .animation(Motion.expand, value: controller.expandedHeight)
                    .transition(.asymmetric(
                        // No scale: glass ignores it and would sit full size
                        // inside a shrunken bar.
                        insertion: .opacity.combined(with: .offset(y: -8)).animation(Motion.expand.delay(0.08)),
                        removal: .opacity.animation(.easeOut(duration: 0.1))))
            }

            AbsorbLayer(drop: modules.drop)

            // Island Height: grab the island (or the card) and drag its edge.
            if controller.tuning {
                HeightTunerDragArea(controller: controller)
                HeightTunerCard(controller: controller)
                    .offset(y: controller.shape.height + HeightTunerCard.gap)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: -10))
                            .combined(with: .scale(scale: 0.92, anchor: .top)),
                        removal: .opacity.combined(with: .offset(y: -10))
                            .combined(with: .scale(scale: 0.92, anchor: .top))))
            }

            // Music beside Claude Code's wings.
            bubble(layout: layout)

            // Tucked-away activities wait as a small pill beside the notch.
            ZStack {
                if controller.traceVisible {
                    TuckedTrace(ids: controller.tuckedIDs, modules: modules,
                                height: layout.sideHeight, radius: layout.sideRadius) {
                        if let id = controller.topTucked { controller.restore(id) }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.5, anchor: .leading)))
                }
            }
            .frame(width: layout.canvasSize.width, alignment: .topLeading)
            .offset(x: controller.traceRect(canvasWidth: layout.canvasSize.width, metrics: controller.shape).minX,
                    y: controller.traceRect(canvasWidth: layout.canvasSize.width).minY)
            .animation(Motion.wings, value: controller.traceVisible)
        }
        .animation(Motion.expand, value: controller.tuning)
        .animation(Motion.small, value: expanded && controller.isActive(.hud))
        .animation(Motion.expand, value: controller.state == .expanded)
        .opacity(controller.islandOpacity)
        .animation(Motion.small, value: controller.islandOpacity)
        .frame(width: layout.canvasSize.width, height: layout.canvasSize.height, alignment: .top)
        .environment(\.colorScheme, .dark)
        .environment(\.islandHovering, controller.isHovering)
        .environment(\.islandTrimmed, controller.trimsWing)
        .environment(\.glassReady, controller.surfaceGlass)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lagoon")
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
            ZStack(alignment: .top) {
                if let id = controller.peekActivity {
                    ActivityPeekView(activity: id, modules: modules, controller: controller, layout: layout, namespace: namespace)
                        .transition(.islandContent)
                }
                // Hovered with others running: page dots along the bottom
                // edge say a swipe will step to them.
                if controller.peekShowsDots {
                    SwitcherDots(ids: controller.ongoing.map(\.id), current: controller.peekActivity)
                        .padding(.top, controller.peekDotsTop)
                        .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .top)))
                }
            }
            .animation(Motion.small, value: controller.peekShowsDots)
        case .drop:
            DropTargetView(drop: modules.drop, layout: layout)
                .frame(width: layout.drop.width, height: layout.drop.height)
                .transition(.islandContent)
        case .expanded where controller.showsLockPanel:
            LockedExpandedView(unlocked: !controller.screenLocked, layout: layout)
                .frame(width: controller.expandedWidth, height: controller.expandedHeight)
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
        let size = layout.sideHeight
        let width = layout.bubbleWidth(controller.secondary?.id)
        ZStack {
            if controller.bubbleVisible, let secondary = controller.secondary {
                SplitBubble(activity: secondary, modules: modules, size: size,
                            width: width, radius: layout.sideRadius)
                    .scaleEffect(controller.bubbleHovered ? 1.08 : 1)
                    .animation(Motion.small, value: controller.bubbleHovered)
                    .onTapGesture { controller.openSecondary() }
                    .id(secondary.id)
                    // Hovered into the island: tiles slide along the menu
                    // bar to and from the notch instead of popping.
                    .transition(controller.bubbleSliding
                                ? .offset(x: -(controller.shape.outerWidth / 2 - controller.islandTrim() + 6 + width / 2))
                                    .combined(with: .scale(scale: 0.5))
                                    .combined(with: .opacity)
                                : .droplet(size: width))
            }
        }
        .frame(width: width, height: size)
        .offset(x: controller.shape.outerWidth / 2 - controller.islandTrim() + 6 + width / 2,
                y: layout.sideTop(size))
        .animation(Motion.wings, value: controller.bubbleVisible)
        .animation(Motion.wings, value: controller.islandShift())
        .animation(Motion.expand, value: controller.secondary?.id)
    }
}

/// The tucked trace: one small glyph per activity tucked into the notch,
/// in its own colour, on a black pill that reads as part of the island.
private struct TuckedTrace: View {
    let ids: [ActivityID]
    let modules: ModuleHub
    let height: CGFloat
    let radius: CGFloat
    let restore: () -> Void

    var body: some View {
        let size = IslandController.traceSize(count: ids.count, height: height)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        HStack(spacing: 4) {
            ForEach(ids, id: \.self) { id in
                Image(systemName: Self.symbol(id))
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(color(id))
                    .frame(width: 12, height: 12)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(width: size.width, height: size.height)
        .background(shape.fill(Color.black))
        .contentShape(shape)
        .onTapGesture(perform: restore)
        .animation(Motion.small, value: ids)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hidden activities")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Show", restore)
    }

    private static func symbol(_ id: ActivityID) -> String {
        switch id {
        case .nowPlaying: "music.note"
        case .calendar: "calendar"
        case .agent: "asterisk"
        case .drive: "externaldrive.fill"
        default: "circle.fill"
        }
    }

    private func color(_ id: ActivityID) -> Color {
        switch id {
        case .nowPlaying: modules.nowPlaying.accent
        case .calendar: modules.calendar.upcoming?.tint ?? .blue
        case .agent: .orange
        default: .white
        }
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
