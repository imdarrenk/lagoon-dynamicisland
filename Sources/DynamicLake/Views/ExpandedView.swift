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
            tabBody(controller.selectedTab)
                .id(controller.selectedTab)
                .transition(.tabContent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The mirror runs edge to edge, up behind the notch.
        .padding(.horizontal, controller.selectedTab == .mirror ? 0 : layout.expandedInset)
        .padding(.bottom, controller.selectedTab == .mirror ? 0 : layout.expandedBottomInset)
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
        }
    }
}

/// Liquid-glass pill under the expanded island: one button per tab, the
/// selected one on a brighter inner capsule; the Shelf shows its count.
struct IslandTabBar: View {
    @ObservedObject var controller: IslandController
    @ObservedObject var shelf: ShelfStore
    @Namespace private var glassSpace
    /// Finger x while pressing the bar (nil when not touched). `@State` is
    /// a macro, unavailable with the Command Line Tools.
    private let pressX = State<CGFloat?>(initialValue: nil)

    private static let inset: CGFloat = 4
    private static let spacing: CGFloat = 2
    private static let lensScale: CGFloat = 1.18

    /// Native Liquid Glass throughout: the track and the selection lens are
    /// both system glass in one `GlassEffectContainer`, so the lens melts
    /// into the track as it slides and bulges out of it while pressed.
    var body: some View {
        let size = controller.layout.tabBarSize
        let tabs = IslandTab.allCases
        let slot = (size.width - Self.inset * 2 - Self.spacing * CGFloat(tabs.count - 1)) / CGFloat(tabs.count)
        let index = tabs.firstIndex(of: controller.selectedTab) ?? 0
        let pressing = pressX.wrappedValue != nil
        let glass = controller.tabGlass
        let first = center(0, slot), last = center(tabs.count - 1, slot)
        // The lens rides under the finger while pressed (clamped to the
        // bar), then settles on the selected tab.
        let lensX = pressX.wrappedValue.map { min(max($0, first), last) } ?? center(index, slot)
        let lensSize = CGSize(width: slot, height: size.height - Self.inset * 2)

        ZStack(alignment: .topLeading) {
            // Glass from the moment the bar appears (see
            // `IslandController.tabGlass`); `.identity` only for the frame
            // before closing, so no live glass is frozen into the close.
            GlassEffectContainer(spacing: 8) {
                ZStack(alignment: .topLeading) {
                    Color.clear
                        .frame(width: size.width, height: size.height)
                        .glassEffect(glass ? .clear : .identity, in: Capsule(style: .continuous))
                        .glassEffectID("track", in: glassSpace)
                    Color.clear
                        .frame(width: lensSize.width, height: lensSize.height)
                        .glassEffect(glass ? .clear.tint(.white.opacity(pressing ? 0.06 : 0.12)).interactive()
                                           : .identity,
                                     in: Capsule(style: .continuous))
                        .glassEffectID("lens", in: glassSpace)
                        .scaleEffect(pressing ? Self.lensScale : 1)
                        .position(x: lensX, y: size.height / 2)
                }
            }
            .steadyGlass()
            .allowsHitTesting(false)

            HStack(spacing: Self.spacing) {
                ForEach(tabs) { tab in label(tab, slot: slot) }
            }
            .padding(Self.inset)
            .allowsHitTesting(false)
        }
        .animation(pressing ? .interactiveSpring(response: 0.2, dampingFraction: 0.82)
                            : .spring(response: 0.35, dampingFraction: 0.75), value: lensX)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: pressing)
        .frame(width: size.width, height: size.height)
        .contentShape(Capsule())
        // Press anywhere, then slide across the icons: the tab under the
        // finger is picked as it's crossed, one tap per change.
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { g in
                pressX.wrappedValue = g.location.x
                pick(at: g.location.x, slot: slot)
            }
            .onEnded { g in
                pick(at: g.location.x, slot: slot)
                pressX.wrappedValue = nil
            })
    }

    private func center(_ i: Int, _ slot: CGFloat) -> CGFloat {
        Self.inset + slot / 2 + CGFloat(i) * (slot + Self.spacing)
    }

    private func pick(at x: CGFloat, slot: CGFloat) {
        let tabs = IslandTab.allCases
        let i = min(max(Int(((x - Self.inset) / (slot + Self.spacing)).rounded(.down)), 0), tabs.count - 1)
        guard tabs[i] != controller.selectedTab else { return }
        Haptics.tap()
        controller.selectTab(tabs[i])
    }

    private func label(_ tab: IslandTab, slot: CGFloat) -> some View {
        let selected = controller.selectedTab == tab
        let count = tab == .shelf ? shelf.held.count : 0
        return HStack(spacing: 5) {
            Image(systemName: tab.symbol)
                .font(.system(size: 12.5, weight: .semibold))
            if count > 0 {
                Text("\(count)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .contentTransition(.numericText(value: Double(count)))
            }
        }
        .foregroundStyle(.white.opacity(selected ? 1 : 0.7))
        .shadow(color: .black.opacity(0.35), radius: 2, y: 0.5)
        .frame(width: slot)
        .frame(maxHeight: .infinity)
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
                           subtitle: "Music, Spotify and browser audio will appear here.")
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
