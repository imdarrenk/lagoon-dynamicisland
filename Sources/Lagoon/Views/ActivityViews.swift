import SwiftUI

/// Compact (wings) content for whichever activity is primary.
struct ActivityCompactView: View {
    let activity: Activity
    let modules: ModuleHub
    let controller: IslandController
    let layout: IslandLayout
    let namespace: Namespace.ID

    var body: some View {
        switch activity.id {
        case .nowPlaying:
            NowPlayingCompactView(service: modules.nowPlaying, layout: layout, namespace: namespace)
        case .hud:
            HUDCompactView(hud: modules.hud, layout: layout)
        case .battery:
            BatteryCompactView(battery: modules.battery, layout: layout)
        case .batteryWing:
            BatteryWingView(battery: modules.battery, layout: layout)
        case .device:
            DeviceCompactView(bluetooth: modules.bluetooth, layout: layout)
        case .drive:
            DriveCompactView(service: modules.drives, layout: layout)
        case .calendar:
            CalendarCompactView(service: modules.calendar, controller: controller, layout: layout)
        case .download:
            DownloadCompactView(service: modules.downloads, layout: layout)
        case .agent:
            AgentCompactView(service: modules.agents, layout: layout)
        case .shelf:
            ShelfCompactView(store: modules.shelf, drop: modules.drop, controller: controller, layout: layout)
        case .unlock:
            UnlockCompactView(service: modules.unlock, layout: layout)
        case .privacy:
            PrivacyCompactView(service: modules.privacy, layout: layout)
        case .demoAlert:
            WingsView(layout: layout) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.green)
                    .symbolEffect(.bounce, value: activity.since)
            } trailing: {
                Text("Alert")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.green)
            }
        }
    }
}

/// Left wing | notch gap | right wing.
struct WingsView<Leading: View, Trailing: View>: View {
    let layout: IslandLayout
    var wide = false
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @Environment(\.islandTrimmed) private var trimmed

    init(layout: IslandLayout, wide: Bool = false,
         @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.layout = layout
        self.wide = wide
        self.leading = leading()
        self.trailing = trailing()
    }

    var body: some View {
        let h = layout.compactHeight
        let w = wide ? layout.wideWingWidth : layout.wingWidth
        // Lifted like Now Playing's art: the bezel above the island makes
        // dead-centre content read low, so this evens out the bottom margin.
        HStack(spacing: 0) {
            // Trimmed beside the bubble, the island keeps only the usual
            // wing on the left, so the content fits that, next to the notch.
            leading.frame(width: trimmed ? layout.wingWidth : w, height: h)
                .frame(width: w, alignment: .trailing)
                .offset(y: -layout.compactContentLift)
            Color.clear.frame(width: layout.notch.width, height: h)
            trailing.frame(width: w, height: h).offset(y: -layout.compactContentLift)
        }
        .frame(width: wide ? layout.compactWide.width : layout.compact.width, height: h)
    }
}

/// Peek content for the activity that asked for it.
struct ActivityPeekView: View {
    let activity: ActivityID
    let modules: ModuleHub
    let controller: IslandController
    let layout: IslandLayout
    let namespace: Namespace.ID

    var body: some View {
        switch activity {
        case .nowPlaying:
            NowPlayingPeekView(service: modules.nowPlaying, layout: layout, namespace: namespace)
        case .battery:
            BatteryPeekView(battery: modules.battery, layout: layout)
        case .device:
            DevicePeekView(bluetooth: modules.bluetooth, layout: layout)
        case .drive:
            DrivePeekView(service: modules.drives, layout: layout)
        case .calendar:
            CalendarPeekView(service: modules.calendar, controller: controller, layout: layout)
        case .download:
            DownloadPeekView(service: modules.downloads, layout: layout)
        case .agent:
            AgentPeekView(service: modules.agents, layout: layout)
        case .hud:
            HUDPeekView(hud: modules.hud, bluetooth: modules.bluetooth, layout: layout)
        case .shelf:
            ShelfPeekView(store: modules.shelf, prompt: modules.shelfPrompt, controller: controller, layout: layout)
        case .demoAlert, .batteryWing, .unlock, .privacy:
            Color.clear
        }
    }
}

/// Content of the small detached bubble for the secondary activity.
struct ActivityBubbleContent: View {
    let activity: Activity
    let modules: ModuleHub
    let size: CGFloat

    var body: some View {
        switch activity.id {
        case .nowPlaying:
            NowPlayingBubbleView(service: modules.nowPlaying, size: size)
        case .device:
            DeviceBubbleView(bluetooth: modules.bluetooth, size: size)
        case .hud, .battery, .batteryWing, .unlock, .drive, .privacy:
            // Transient / ambient: never a secondary, but stay exhaustive.
            Image(systemName: "bolt.fill")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.green)
        case .calendar:
            CalendarBubbleView(service: modules.calendar, size: size)
        case .download:
            DownloadBubbleView(service: modules.downloads, size: size)
        case .agent:
            AgentBubbleView(service: modules.agents, size: size)
        case .shelf:
            ShelfBubbleView(store: modules.shelf, size: size)
        case .demoAlert:
            Image(systemName: "bolt.fill")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.green)
        }
    }
}

/// The split bubble: a black droplet that detaches from the island's right
/// edge and settles beside it. Insertion starts tucked inside the island,
/// stretched sideways, and springs out (bouncy) into a circle.
struct SplitBubble: View {
    let activity: Activity
    let modules: ModuleHub
    let size: CGFloat
    var width: CGFloat
    var radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.black)
            .frame(width: width, height: size)
            // Glyphs drawn at the indicator's weight (bubble views size them off this).
            .overlay(ActivityBubbleContent(activity: activity, modules: modules,
                                           size: activity.id == .nowPlaying ? size : size * 1.3))
            .id(activity.id)
    }
}

private struct DropletModifier: ViewModifier {
    var x: CGFloat
    var stretch: CGFloat
    var opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(x: 1 + stretch, y: 1 - stretch * 0.45, anchor: .leading)
            .offset(x: x)
            .opacity(opacity)
    }
}

extension AnyTransition {
    static func droplet(size: CGFloat) -> AnyTransition {
        if Motion.reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: DropletModifier(x: -size - 8, stretch: 0.7, opacity: 0),
                                 identity: DropletModifier(x: 0, stretch: 0, opacity: 1))
                .animation(Motion.bouncy.delay(0.05)),
            removal: .modifier(active: DropletModifier(x: -size - 8, stretch: 0.5, opacity: 0),
                               identity: DropletModifier(x: 0, stretch: 0, opacity: 1))
                .animation(Motion.wings)
        )
    }
}
