import SwiftUI

/// The expanded panel. Each tab owns the full island: the band beside the
/// camera housing is free for a tab's own buttons (the Shelf's), and the
/// tab switcher floats below the island as a glass pill (`IslandTabBar`).
struct ExpandedView: View {
    @ObservedObject var controller: IslandController
    let modules: ModuleHub
    let layout: IslandLayout
    let namespace: Namespace.ID

    var body: some View {
        ZStack {
            let tab = controller.selectedTab
            tabBody(tab)
                .id(tab)
                // The mirror fills the island edge to edge: scaled or slid,
                // its glass rim and the black body would show inside the
                // mask, so it only fades.
                .transition(tab == .mirror ? .mirrorTab : .tabContent(direction: controller.tabDirection))
        }
        // Mid-swipe the content leans after the fingers, a little further
        // than the island itself stretches (not the mirror: it is the island).
        .offset(x: controller.selectedTab == .mirror ? 0 : controller.tabPull * 0.9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The mirror runs edge to edge, up behind the notch.
        .padding(.horizontal, controller.selectedTab == .mirror ? 0 : layout.expandedInset)
        .padding(.bottom, bottomInset)
    }

    private var bottomInset: CGFloat {
        switch controller.selectedTab {
        case .mirror: 0
        // Cards with their own rounded backgrounds: the same gap below as
        // beside them, so they sit evenly in the island's corners.
        case .drives: layout.expandedInset
        default: layout.expandedBottomInset
        }
    }

    @ViewBuilder
    private func tabBody(_ tab: IslandTab) -> some View {
        switch tab {
        case .mirror:
            MirrorTabView(service: modules.mirror, controller: controller, layout: layout)
        case .nowPlaying:
            NowPlayingTab(service: modules.nowPlaying, layout: layout, namespace: namespace)
                .padding(.top, layout.expandedContentTop)
        case .shelf:
            ShelfView(store: modules.shelf, ui: modules.shelfUI, drop: modules.drop,
                      controller: controller, layout: layout)
        case .calendar:
            CalendarTabView(service: modules.calendar)
                .padding(.top, layout.expandedContentTop)
        case .drives:
            DrivesTabView(service: modules.drives, controller: controller)
                .padding(.top, layout.expandedContentTop)
        case .agents:
            AgentTabView(service: modules.agents,
                         onOpen: { host in
                             if modules.agents.reveal(host: host) { controller.collapse() }
                         },
                         onContentHeight: { controller.setAgentContent($0) })
                .padding(.top, layout.expandedContentTop)
        case .battery:
            BatteryTabView(battery: modules.battery)
                .padding(.top, layout.expandedContentTop)
        case .device:
            DeviceTabView(bluetooth: modules.bluetooth)
                .padding(.top, layout.expandedContentTop)
        case .download:
            DownloadTabView(service: modules.downloads)
                .padding(.top, layout.expandedContentTop)
        case .prompter:
            TeleprompterTabView(service: modules.teleprompter, layout: layout)
        }
    }
}

/// Opened on the lock screen: a padlock and a line saying why nothing
/// else shows. On unlock the shackle pops up and swings open.
struct LockedExpandedView: View {
    let unlocked: Bool
    let layout: IslandLayout

    static let circle: CGFloat = 40

    var body: some View {
        HStack(spacing: 12) {
            Padlock(open: unlocked ? 1 : 0, size: 19)
                .foregroundStyle(unlocked ? Color.green : .white)
                .animation(Padlock.spring, value: unlocked)
                .frame(width: Self.circle, height: Self.circle)
                .background(Circle().fill(unlocked ? Color.green.opacity(0.18) : .white.opacity(0.12)))
            VStack(alignment: .leading, spacing: 2) {
                Text(unlocked ? "Unlocked" : "Locked")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.opacity)
                Text(unlocked ? "Your Mac is ready to use" : "Use Touch ID or enter your password")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .animation(Motion.bouncy, value: unlocked)
        // The tabs' own insets (ExpandedView), so it lines up with them.
        .padding(.top, layout.expandedContentTop)
        .padding(.horizontal, layout.expandedInset)
        .padding(.bottom, layout.expandedBottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .combine)
    }
}

/// The tab switcher under the expanded island, built the way Apple's own
/// Liquid Glass tab bar is: one system glass capsule, the selected tab on
/// a soft fill inside it, and, while pressed, an interactive glass lens
/// that lifts out of the bar and follows the finger. No hand-drawn rims or
/// shadows: the system glass does the light. (AppKit's segmented control
/// can't do this in a panel that's never key: it drew grey and divided.)
struct IslandTabBar: View {
    @ObservedObject var controller: IslandController
    @ObservedObject var shelf: ShelfStore
    /// While volume or brightness changes, the bar becomes its slider in
    /// place rather than stacking another pill underneath.
    @ObservedObject var hud: HUDService
    /// Finger x while pressing the bar (nil when not touched). `@State` is
    /// a macro, unavailable with the Command Line Tools.
    private let pressX = State<CGFloat?>(initialValue: nil)

    private static let inset: CGFloat = 4

    var body: some View {
        let size = controller.layout.tabBarSize
        let tabs = controller.layout.tabs
        let slot = (size.width - Self.inset * 2) / CGFloat(tabs.count)
        let index = tabs.firstIndex(of: controller.selectedTab) ?? 0
        let pressing = pressX.wrappedValue != nil
        let glass = controller.tabGlass
        let first = center(0, slot), last = center(tabs.count - 1, slot)
        let lensX = pressX.wrappedValue.map { min(max($0, first), last) } ?? center(index, slot)
        let rest = CGSize(width: slot, height: size.height - Self.inset * 2)
        let lifted = CGSize(width: slot + 18, height: size.height + 12)
        let level = controller.isActive(.hud)
        let bar = levelBar(width: size.width)
        // While it's a slider, the glass grows down a row to name what's
        // being adjusted (AirPods, MacBook Pro Speakers, the display).
        let height = size.height + (level ? Self.captionRow : 0)
        let shape = RoundedRectangle(cornerRadius: size.height / 2, style: .continuous)

        ZStack(alignment: .topLeading) {
            // The bar: one system glass capsule. `.identity` only for the
            // frame before closing, so no live glass is frozen into it.
            Color.clear
                .frame(width: size.width, height: height)
                .glassEffect(glass ? .regular : .identity, in: shape)
            ZStack(alignment: .topLeading) {
            // At rest the selection is just a fill inside the glass.
            Capsule(style: .continuous)
                .fill(.white.opacity(pressing ? 0 : 0.14))
                .frame(width: rest.width, height: rest.height)
                .position(x: lensX, y: size.height / 2)
            // Held: a clear interactive lens lifts out of the bar.
            Color.clear
                .frame(width: pressing ? lifted.width : rest.width,
                       height: pressing ? lifted.height : rest.height)
                .glassEffect(glass && pressing ? .clear.interactive() : .identity,
                             in: Capsule(style: .continuous))
                .opacity(pressing ? 1 : 0)
                .position(x: lensX, y: size.height / 2)
            HStack(spacing: 0) {
                ForEach(tabs) { tab in label(tab, slot: slot) }
            }
            .padding(.horizontal, Self.inset)
            .frame(height: size.height)
            }
            .opacity(level ? 0 : 1)
            .blur(radius: level ? 5 : 0)
            .scaleEffect(level ? 0.94 : 1)

            levelRow(bar: bar)
                .frame(width: size.width, height: size.height)
                .opacity(level ? 1 : 0)
                .blur(radius: level ? 0 : 5)
                .scaleEffect(level ? 1 : 1.06)

            caption
                .frame(width: size.width - Self.levelPad * 2, height: Self.captionRow, alignment: .leading)
                .offset(x: Self.levelPad, y: size.height - 8)
                .opacity(level ? 1 : 0)
                .blur(radius: level ? 0 : 4)
                .offset(y: level ? 0 : -6)
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: level)
        .environment(\.colorScheme, .dark)
        .steadyGlass()
        .allowsHitTesting(true)
        .animation(pressing ? .interactiveSpring(response: 0.2, dampingFraction: 0.86)
                            : .spring(response: 0.35, dampingFraction: 0.8), value: lensX)
        .animation(.spring(response: 0.3, dampingFraction: 0.72), value: pressing)
        .frame(width: size.width, height: height, alignment: .top)
        .contentShape(shape)
        .onHover { controller.levelHovered = $0 }
        .onDisappear { controller.levelHovered = false }
        // Press anywhere, then slide across the icons: the tab under the
        // finger is picked as it's crossed, one tap per change.
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { g in
                if level {
                    hud.setLevel(Float((g.location.x - bar.minX) / bar.width))
                    return
                }
                // The press itself already clicks the trackpad; only
                // sliding onto another tab taps.
                let sliding = pressX.wrappedValue != nil
                pressX.wrappedValue = g.location.x
                pick(at: g.location.x, slot: slot, haptic: sliding)
            }
            .onEnded { g in
                if level {
                    hud.endDrag()
                    pressX.wrappedValue = nil
                    return
                }
                pick(at: g.location.x, slot: slot, haptic: true)
                pressX.wrappedValue = nil
            })
    }

    private static let levelPad: CGFloat = 14
    private static let levelGap: CGFloat = 10
    private static let iconSize: CGFloat = 13
    private static let percentWidth: CGFloat = 30
    static let captionRow: CGFloat = 22

    /// What the level controls: the device's own artwork or glyph, then its
    /// name, lined up under the level icon.
    private var caption: some View {
        HStack(spacing: 6) {
            Group {
                if let art = hud.target?.art {
                    DeviceArtView(art: art, size: 11, weight: .medium)
                } else {
                    Image(systemName: hud.target?.symbol ?? "speaker.wave.2.fill")
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .frame(width: Self.iconSize * 1.7)
            Text(hud.target?.name ?? hud.kind.label)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(.opacity)
        }
        .foregroundStyle(.white.opacity(0.6))
        .animation(Motion.small, value: hud.target?.name)
        .accessibilityElement(children: .combine)
    }

    /// Where the level bar sits in the capsule, so a drag maps onto it.
    private func levelBar(width: CGFloat) -> (minX: CGFloat, width: CGFloat) {
        let minX = Self.levelPad + Self.iconSize * 1.7 + Self.levelGap
        return (minX, max(width - minX - Self.levelGap - Self.percentWidth - Self.levelPad, 40))
    }

    /// Icon, level and percent, in the same capsule the tabs use.
    private func levelRow(bar: (minX: CGFloat, width: CGFloat)) -> some View {
        let percent = hud.muted ? 0 : Int((hud.level * 100).rounded())
        return HStack(spacing: Self.levelGap) {
            HUDIcon(hud: hud, size: Self.iconSize)
            HUDBar(hud: hud, width: bar.width, height: 6)
            Text("\(percent)%")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
                .contentTransition(.numericText(value: Double(percent)))
                .animation(Motion.small, value: percent)
                .frame(width: Self.percentWidth, alignment: .trailing)
        }
        .padding(.horizontal, Self.levelPad)
        .foregroundStyle(.white)
    }

    private func center(_ i: Int, _ slot: CGFloat) -> CGFloat {
        Self.inset + slot / 2 + CGFloat(i) * slot
    }

    private func pick(at x: CGFloat, slot: CGFloat, haptic: Bool) {
        let tabs = controller.layout.tabs
        let i = min(max(Int(((x - Self.inset) / slot).rounded(.down)), 0), tabs.count - 1)
        guard tabs[i] != controller.selectedTab else { return }
        if haptic { Haptics.tap() }
        controller.selectTab(tabs[i], byClick: true)
    }

    private func label(_ tab: IslandTab, slot: CGFloat) -> some View {
        let selected = controller.selectedTab == tab
        let count = tab == .shelf ? shelf.held.count : 0
        return HStack(spacing: 4) {
            Image(systemName: tab.symbol)
                .font(.system(size: 15, weight: .medium))
                .symbolVariant(selected ? .fill : .none)
                // Filling in morphs rather than swaps, and the newly picked
                // icon gives a small springy pop (none when deselected).
                .contentTransition(.symbolEffect(.replace.magic(fallback: .downUp.byLayer)))
                .keyframeAnimator(initialValue: CGFloat(1), trigger: selected) { view, scale in
                    view.scaleEffect(scale)
                } keyframes: { _ in
                    if selected && !Motion.reduceMotion {
                        CubicKeyframe(1.16, duration: 0.11)
                        SpringKeyframe(1, duration: 0.32, spring: .init(response: 0.3, dampingRatio: 0.55))
                    } else {
                        LinearKeyframe(1, duration: 0.01)
                    }
                }
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .contentTransition(.numericText(value: Double(count)))
            }
        }
        .foregroundStyle(.white.opacity(selected ? 1 : 0.6))
        .frame(width: slot)
        .frame(maxHeight: .infinity)
        .allowsHitTesting(false)
        .help(tab.title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { controller.selectTab(tab) }
    }
}

/// Clear Liquid Glass capsule: see-through, refracting what's behind it,
/// with a light-catching rim. A behind-window blur stands in while the
/// island is still springing (see `IslandController.glassReady`).
struct GlassCapsule: View {
    var tint: Color = .clear
    var rim: Double = 0.4
    @Environment(\.glassReady) private var ready

    var body: some View {
        let shape = Capsule(style: .continuous)
        Group {
            if ready {
                Color.clear.glassEffect(.clear.tint(tint).interactive(), in: shape)
                    .steadyGlass()
            } else {
                BehindWindowBlur(material: .hudWindow).clipShape(shape)
            }
        }
        .animation(ready ? .easeOut(duration: 0.15) : nil, value: ready)
        .overlay(GlassRim(shape: shape, strength: rim))
    }
}

/// Liquid Glass circle for small icon buttons.
struct GlassCircle: View {
    @Environment(\.glassReady) private var ready

    var body: some View {
        Group {
            if ready {
                Color.clear.glassEffect(.clear.tint(.white.opacity(0.08)).interactive(), in: Circle())
                    .steadyGlass()
            } else {
                Circle().fill(.white.opacity(0.12))
            }
        }
        .animation(ready ? .easeOut(duration: 0.15) : nil, value: ready)
        .overlay(GlassRim(shape: Circle(), strength: 0.35))
    }
}

/// Specular edge: light caught on the top-left and bottom-right of the
/// glass, as if bent round its thickness.
private struct GlassRim<S: InsettableShape>: View {
    let shape: S
    let strength: Double

    var body: some View {
        shape.strokeBorder(
            LinearGradient(stops: [
                .init(color: .white.opacity(strength), location: 0),
                .init(color: .white.opacity(strength * 0.1), location: 0.4),
                .init(color: .white.opacity(strength * 0.05), location: 0.6),
                .init(color: .white.opacity(strength * 0.6), location: 1),
            ], startPoint: .topLeading, endPoint: .bottomTrailing),
            lineWidth: 0.8)
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.white.opacity(0.32))
                .padding(.bottom, 2)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.88))
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.45))
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Observes the service so the tab swaps between empty state and player.
private struct NowPlayingTab: View {
    @ObservedObject var service: NowPlayingService
    let layout: IslandLayout
    let namespace: Namespace.ID

    var body: some View {
        if service.hasTrack {
            NowPlayingExpandedView(service: service, layout: layout, namespace: namespace)
        } else {
            EmptyStateView(symbol: "music.note", title: "Nothing Playing",
                           subtitle: "Music, Spotify and browser audio appear here.")
        }
    }
}

extension View {
    /// Liquid Glass only refracts and catches light in an active window; in
    /// an inactive one it goes flat and matte. The island panel is almost
    /// never the key window (it takes the keyboard only for a text field),
    /// so tell the glass it is always active: it keeps its lensing at rest
    /// and doesn't change when search or a new event takes the keyboard.
    /// Text fields sit in a faint glass capsule, like the buttons beside them.
    func glassField() -> some View {
        background { GlassCapsule(tint: .white.opacity(0.06), rim: 0.3) }
    }

    func steadyGlass() -> some View {
        environment(\.appearsActive, true)
            .environment(\.controlActiveState, .key)
    }
}
