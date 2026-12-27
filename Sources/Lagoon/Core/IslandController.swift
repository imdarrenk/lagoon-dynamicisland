import AppKit
import OSLog
import SwiftUI

let islandLog = Logger(subsystem: "app.lagoon", category: "island")

enum IslandState: Int, Comparable {
    case idle = 0
    /// Wings beside the notch showing the primary activity.
    case compact = 1
    /// A brief, slightly larger "peek" (e.g. track changed), then back to compact.
    case peek = 2
    /// Something is being dragged towards the island: Share / Hold targets.
    case drop = 3
    case expanded = 4

    static func < (a: IslandState, b: IslandState) -> Bool { a.rawValue < b.rawValue }
}

enum IslandTab: String, CaseIterable, Identifiable {
    /// Live tabs, leftmost: in the bar only while their activity is running
    /// (Drives only while a drive is connected, Devices while an accessory
    /// is), Devices right beside Mirror.
    case battery, download, drives, device
    case mirror, nowPlaying, shelf, calendar, agents, prompter
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .mirror: "person.crop.square"
        case .nowPlaying: "music.note"
        case .shelf: "tray.full"
        case .calendar: "calendar"
        case .drives: "externaldrive"
        case .agents: "asterisk"
        case .battery: "battery.75percent"
        case .device: "headphones"
        case .download: "arrow.down.circle"
        case .prompter: "text.alignleft"
        }
    }

    var title: String {
        switch self {
        case .mirror: "Mirror"
        case .nowPlaying: "Now Playing"
        case .shelf: "Shelf"
        case .calendar: "Calendar"
        case .drives: "Drives"
        case .agents: "Claude Code"
        case .battery: "Battery"
        case .device: "Devices"
        case .download: "Downloads"
        case .prompter: "Teleprompter"
        }
    }
}

/// Fixed sizes for each state, derived from the notch.
struct IslandLayout: Equatable {
    /// The hardware notch (or the menu bar band on screens without one).
    let baseNotch: CGSize
    /// Island Height from Settings: points added below the notch.
    var extraHeight: CGFloat = 0
    static let extraHeights: ClosedRange<CGFloat> = -4...10
    /// The band everything is laid out against: the notch plus the extra.
    var notch: CGSize { CGSize(width: baseNotch.width, height: baseNotch.height + extraHeight) }
    /// Mirror size chosen in Settings (1 = standard).
    var mirrorScale: CGFloat = 1
    static let mirrorScales: ClosedRange<CGFloat> = 0.7...1.3

    /// Corner radius for something nested `inset` points inside a corner of
    /// radius `outer`, so both curves share one centre (concentric corners).
    static func concentric(_ outer: CGFloat, inset: CGFloat) -> CGFloat {
        max(3, outer - inset)
    }

    /// Equal side and bottom inset of the album art in each state.
    var compactArtInset: CGFloat { 5 }
    /// Compact art / visualiser distance from the island's outer side.
    var compactSideInset: CGFloat { 11 }
    /// Expanded content inset from the island's sides.
    var expandedInset: CGFloat { 20 }
    /// Expanded bottom inset: a little more than the sides, so content clears
    /// the wide bottom corners instead of crowding the lower lip.
    var expandedBottomInset: CGFloat { 24 }

    /// Closed (compact) island height: flush with the notch (plus the
    /// Island Height from Settings, already in `notch`).
    var compactHeight: CGFloat { notch.height }
    /// Collapsed Now Playing art and waveform sit this much above centre.
    var compactContentLift: CGFloat { 4 }

    /// Width of each compact wing beside the notch.
    var wingWidth: CGFloat { (notch.height + 22).rounded() }

    var idle: IslandMetrics {
        // Flares included, the idle outline is exactly the notch's footprint, so
        // it hides behind the hardware notch (pixels there do not exist).
        let tr: CGFloat = 6
        return IslandMetrics(width: notch.width - tr * 2, height: notch.height,
                             topRadius: tr, bottomRadius: 8)
    }

    var compact: IslandMetrics {
        IslandMetrics(width: notch.width + wingWidth * 2, height: compactHeight,
                      topRadius: 6, bottomRadius: min(12, notch.height / 2.6))
    }

    /// Wider wings for a level bar or a short label (HUD, battery, devices).
    var wideWingWidth: CGFloat { max(wingWidth, 84) }

    var compactWide: IslandMetrics {
        IslandMetrics(width: notch.width + wideWingWidth * 2, height: compactHeight,
                      topRadius: 6, bottomRadius: min(12, notch.height / 2.6))
    }

    /// Brightness / volume: just room for an icon and a short level bar.
    var hudWingWidth: CGFloat { max(wingWidth + 4, 58) }

    var compactHUD: IslandMetrics {
        IslandMetrics(width: notch.width + hudWingWidth * 2, height: compactHeight,
                      topRadius: 6, bottomRadius: min(12, notch.height / 2.6))
    }

    /// Height of the extra row a peek drops below the notch.
    var peekRow: CGFloat { 54 }
    /// Every peek's content: this far in from the sides, and centred in
    /// the row under the notch (leaving the same 14 pt below it).
    var peekSideInset: CGFloat { peek.bottomRadius * 0.8 }
    var peekRowCenter: CGFloat { notch.height + (peekRow - 14) / 2 }

    var peek: IslandMetrics {
        IslandMetrics(width: max(notch.width + 210, 400), height: notch.height + peekRow,
                      topRadius: 9, bottomRadius: 22)
    }

    /// Device peek: room for the name plus up to three battery readings
    /// (left, right, case) at full width.
    var peekDevice: IslandMetrics {
        var m = peek
        m.width = max(notch.width + 300, 500)
        return m
    }

    /// Agent peek: a header plus up to three recent steps.
    var peekAgent: IslandMetrics {
        var m = peek
        m.width = max(notch.width + 290, 490)
        // Header (28) between 12 above and 22 below, plus 20 per step line.
        let rows = CGFloat(min(agentRows, 3))
        m.height = notch.height + 62 + (rows > 0 ? 8 + rows * 20 - 5 : 0)
        return m
    }

    /// Step lines the agent peek shows (0–3); it grows with them.
    var agentRows = 0

    var expanded: IslandMetrics {
        IslandMetrics(width: max(notch.width + 348, 548), height: notch.height + 172,
                      topRadius: 12, bottomRadius: 32)
    }

    /// Expanded on the Music tab: about 73% of the full width.
    var expandedMusic: IslandMetrics {
        var m = expanded
        m.width = max((expanded.width * 0.73).rounded(), notch.width + 182)
        return m
    }

    /// Expanded on the Calendar tab: between Music and Shelf.
    var expandedCalendar: IslandMetrics {
        var m = expanded
        m.width = max((expanded.width * 0.86).rounded(), notch.width + 220)
        return m
    }

    /// Expanded on the Teleprompter tab: Calendar's width, a little taller
    /// so a few lines of the script show at once.
    var expandedPrompter: IslandMetrics {
        var m = expandedCalendar
        switch prompterRoom {
        // No script yet: one row, the prompt and its two buttons.
        case .empty: m.height = (expandedContentTop + 58 + 18).rounded()
        case .script: m.height += 28
        // Writing: room for a few more lines and the Done row.
        case .editing: m.height += 60
        }
        return m
    }

    /// Expanded on the Mirror tab: a broad window of camera, taller than
    /// the other tabs, with the notch sitting in its top edge.
    var expandedMirror: IslandMetrics { mirror(scale: mirrorScale) }

    private func mirror(scale: CGFloat) -> IslandMetrics {
        let base = max(expanded.height + 70, notch.width + 96)
        let height = (base * 1.3 * scale).rounded()
        // Landscape, like the webcam itself: more of the sides shows.
        return IslandMetrics(width: (height * 1.5).rounded(), height: height,
                             topRadius: 12, bottomRadius: (40 * min(1, scale)).rounded())
    }

    /// Expanded Now Playing: cover size and its top edge (just under the notch band).
    var expandedArtSize: CGFloat { 62 }
    /// Extra side margin so the Now Playing tab sits narrower than the island.
    var nowPlayingSideInset: CGFloat { 0 }
    var expandedContentTop: CGFloat { notch.height + 6 }

    /// Expanded on the Claude Code tab: as tall as the focus session's
    /// steps (up to 4) or the list of other sessions, whichever is taller.
    var expandedAgent: IslandMetrics {
        var m = expandedAgentSessions
        // Plan usage meters along the bottom.
        if agentUsage { m.height = (m.height + Self.agentUsageHeight).rounded() }
        return m
    }
    /// The plan usage row, with the gap above it.
    static let agentUsageHeight: CGFloat = ClaudeUsageStrip.height + 10
    var agentUsage = false

    private var expandedAgentSessions: IslandMetrics {
        var m = expanded
        // Measured by the tab itself: fit it exactly, whatever the text
        // (a long status, monospaced commands) makes of the rows.
        if agentContent > 0 {
            // As tall as it needs, up to what the window has room for.
            let ceiling = max(expanded.height + 90, mirror(scale: Self.mirrorScales.upperBound).height)
                - (agentUsage ? Self.agentUsageHeight : 0)
            m.height = min((expandedContentTop + agentContent + expandedBottomInset + 6).rounded(), ceiling)
            return m
        }
        // Nothing running: the latest finished runs under a "Recent"
        // heading, or just the empty message at Calendar's size.
        guard agentActive else {
            guard agentRecent > 0 else { return expandedCalendar }
            let r = CGFloat(agentRecent)
            m.height = min(expandedContentTop + 20 + r * 40 + (r - 1) * 6 + expandedBottomInset + 4,
                           expanded.height)
            return m
        }
        let steps = CGFloat(agentRows)
        let detail = 38 + (steps > 0 ? 8 + steps * 20 - 5 : 0)
        let others = CGFloat(agentOthers)
        let list = others > 0 ? others * 33 + (others - 1) * 6 : 0
        // No focus session means the empty message, even when idle sessions
        // exist (they only show beside a focus session).
        let content = agentActive ? max(detail, list) : 80
        // Content starts under the notch band; below it, the same bottom
        // margin the other tabs get, plus breathing room above the curve.
        m.height = min(expandedContentTop + content + expandedBottomInset + 10, expanded.height)
        return m
    }
    var agentOthers = 0
    /// The sessions' measured height on the Claude Code tab (0: not yet
    /// measured, or the empty message).
    var agentContent: CGFloat = 0
    /// Rows in the "Recent" list shown while nothing runs (0–3).
    var agentRecent = 0

    /// Expanded on the Drives tab: as tall as its cards (measured), up to
    /// the usual height, past which the list scrolls.
    var expandedDrives: IslandMetrics {
        var m = expanded
        let content = drivesContent > 0 ? drivesContent : 80
        // The cards sit as far from the bottom edge as from the sides.
        m.height = min((expandedContentTop + content + expandedInset).rounded(), expanded.height)
        return m
    }
    var drivesContent: CGFloat = 0
    /// Opened on the lock screen: just the padlock panel.
    var expandedLocked: IslandMetrics {
        var m = expandedCalendar
        // One 40pt row, with the same insets as every tab.
        m.height = min((expandedContentTop + 40 + expandedBottomInset).rounded(), expanded.height)
        return m
    }
    /// The Devices tab: a row per accessory (up to three, then it
    /// scrolls), then a row of buttons.
    var expandedDevices: IslandMetrics {
        guard deviceRows > 0 else { return expandedActivity }
        var m = expandedCalendar
        let r = CGFloat(min(deviceRows, 3))
        m.height = min((expandedContentTop + r * 40 + (r - 1) * 8 + 14 + 28 + expandedBottomInset).rounded(),
                       max(expanded.height, expandedContentTop + 3 * 40 + 16 + 14 + 28 + expandedBottomInset))
        return m
    }

    /// The battery, device and download tabs.
    var expandedActivity: IslandMetrics {
        var m = expandedCalendar
        // A 44pt row, then a row of buttons.
        m.height = min((expandedContentTop + 44 + 14 + 28 + expandedBottomInset).rounded(), expanded.height)
        return m
    }
    /// A session to show (otherwise the tab shows its empty state).
    var agentActive = false

    /// Glass tab pill floating under the expanded island.
    var tabBarSize: CGSize { CGSize(width: CGFloat(tabs.count) * 48 + 8, height: 42) }

    /// Tabs in the pill: Drives only while a drive is attached.
    var tabs: [IslandTab] {
        IslandTab.allCases.filter {
            switch $0 {
            case .drives: showDrives
            case .prompter: showPrompter
            case .device: showDevices || liveTabs.contains($0)
            case .battery, .download: liveTabs.contains($0)
            default: true
            }
        }
    }
    /// Battery / device / download tabs, picked as the island opens.
    var liveTabs: Set<IslandTab> = []
    var showDrives = false
    var showPrompter = true
    var prompterRoom: PrompterRoom = .empty
    /// What's being dragged can be converted: the drop target has a fourth tile.
    var dropConverts = false
    /// Connected accessories (headphones, keyboards…): the Devices tab
    /// stays while there are any, one row each.
    var showDevices: Bool { deviceRows > 0 }
    var deviceRows = 0
    var tabBarGap: CGFloat { 10 }

    /// The tab pill's frame in canvas coordinates (top-left origin).
    func tabBarRect(canvasWidth: CGFloat, islandHeight: CGFloat) -> CGRect {
        let s = tabBarSize
        return CGRect(x: (canvasWidth - s.width) / 2, y: islandHeight + tabBarGap,
                      width: s.width, height: s.height)
    }

    /// Drop target: as wide as expanded, a little shorter.
    var drop: IslandMetrics {
        IslandMetrics(width: expanded.width, height: notch.height + (dropConverts ? 180 : 146),
                      topRadius: 12, bottomRadius: 32)
    }

    /// Hover switcher: the closed island grown just a little, with room
    /// for page dots under the wings.
    func switcher(from base: IslandMetrics) -> IslandMetrics {
        IslandMetrics(width: base.width + 24, height: base.height + switcherRow,
                      topRadius: base.topRadius + 1, bottomRadius: base.bottomRadius + 4)
    }

    /// Extra depth of the hover switcher below the wings.
    var switcherRow: CGFloat { 13 }

    func metrics(for state: IslandState) -> IslandMetrics {
        switch state {
        case .idle: idle
        case .compact: compact
        case .peek: peek
        case .drop: drop
        case .expanded: expanded
        }
    }

    /// Height of the side pills beside the island (split tile, tucked
    /// pill): the proportions of the menu bar's camera indicator.
    /// Sized and centred on the menu bar itself, so Island Height never
    /// pushes them below it.
    var sideHeight: CGFloat { max(26, (baseNotch.height * 0.84).rounded()) }
    /// Top of a side pill of height `h`, centred in the menu bar.
    func sideTop(_ h: CGFloat) -> CGFloat { (baseNotch.height - h) / 2 }
    /// Fully round ends, like that indicator.
    var sideRadius: CGFloat { sideHeight / 2 }
    /// A lone glyph sits in a pill about twice as wide as it is tall.
    var sidePillWidth: CGFloat { (sideHeight * 1.5).rounded() }

    /// Width of the split pill: music carries its audio bars beside the art.
    func bubbleWidth(_ id: ActivityID?) -> CGFloat {
        if id == .nowPlaying { return sideHeight + 25 }
        // Calendar with several events at once carries a count beside it.
        if id == .calendar, calendarStacked { return (sidePillWidth + sideHeight * 0.6).rounded() }
        return sidePillWidth
    }
    var calendarStacked = false

    /// Size of the transparent panel: room for the expanded island, its
    /// overshoot and its shadow (and the split bubble beside compact).
    var canvasSize: CGSize {
        // Sized for the tallest Island Height, so adjusting it (even live,
        // mid-drag) never has to resize the window.
        var tallest = self
        tallest.extraHeight = Self.extraHeights.upperBound + 4
        return tallest.canvasSizeAsIs
    }

    private var canvasSizeAsIs: CGSize {
        let e = expanded
        // Sized for the largest mirror, so changing its size never has to
        // resize the window.
        let largestMirror = mirror(scale: Self.mirrorScales.upperBound)
        let tallest = max(e.height, largestMirror.height)
        let bubbleReach = max(compact.outerWidth, compactWide.outerWidth) + (sideHeight + 25 + 12) * 2 + 80
        return CGSize(width: (max(e.outerWidth, largestMirror.outerWidth, bubbleReach) + 80).rounded(),
                      height: (tallest + max(tabBarGap + tabBarSize.height,
                                             HeightTunerCard.gap + HeightTunerCard.height) + 40).rounded())
    }
}

/// Central state machine.
///
/// Two layers:
/// 1. **Activities** (now playing, timers, alerts…) registered by modules, each
///    with a priority. The highest one is `primary` and owns the compact
///    island; the runner-up is `secondary` and shows as the split bubble.
///    Transient activities expire, and the island falls back to whatever is
///    left, so a charging alert "takes over" and then hands back.
/// 2. **Visual state** (idle / compact / peek / expanded) with the staged
///    shape morphs between them.
/// Reasons the island must stay open even though the pointer left it.
/// How much the Teleprompter tab needs: a prompt, the script, or an editor.
enum PrompterRoom { case empty, script, editing }

enum HoldReason: Hashable {
    /// Dragging a Shelf item out to another app.
    case internalDrag
    /// A share sheet / service picker is on screen.
    case sharePicker
    /// The Shelf search field is being typed in.
    case search
    /// A drag is in progress over the drop target.
    case drop
    /// The teleprompter is presenting: it stays open to be read.
    case prompter
}

@MainActor
final class IslandController: ObservableObject {
    @Published private(set) var state: IslandState = .idle
    /// The *animated* shape. Width and height are updated in separate
    /// transactions so they can be staggered.
    @Published private(set) var shape: IslandMetrics
    @Published private(set) var isHovering = false
    @Published private(set) var geometry: NotchGeometry
    @Published var selectedTab: IslandTab = .nowPlaying {
        didSet {
            // Music is narrower than Shelf / Calendar: morph the width.
            guard state == .expanded, oldValue != selectedTab else { return }
            // A swipe to another tab mid-open (straight to Mirror): the
            // open's own staggered steps would land the old tab's height.
            cancelMorph()
            let t = targetMetrics
            // The glass stays put: the body glass is frame-sized, so it
            // resizes with the width instead of dropping out and coming
            // back (which flashed grey).
            withAnimation(Motion.expand) {
                shape.width = t.width
                shape.height = t.height
                shape.bottomRadius = t.bottomRadius
            }
        }
    }

    /// Liquid Glass is drawn by the system at its *final* geometry and
    /// ignores masks and springs, so while the island is still morphing it
    /// would show as a faint bar at the full expanded size. Glass views draw
    /// a stand-in until this turns true, once the shape has settled.
    @Published private(set) var glassReady = false
    /// The island body is glass: true from the first settle after opening
    /// until it closes. Unlike `glassReady` it stays up while a tab switch
    /// morphs the width (the body swaps to its blur stand-in meanwhile), so
    /// the black never floods back in between tabs.
    @Published private(set) var surfaceGlass = false
    /// Called just before the surface glass drops for a close, while live
    /// AppKit content (the mirror) is still on screen to snapshot.
    var willDropSurfaceGlass: (() -> Void)?
    /// The island body's glass while opening. The glass and frost panes
    /// are frame-sized, so they follow the open spring: on from the moment
    /// the island starts opening (it grows out already clear, no black
    /// hold), off one frame before it starts closing.
    @Published private(set) var bodyGlass = false
    /// The tab bar's glass. The bar doesn't move while the island opens, so
    /// it's glass from the moment it appears (a stand-in swapped for glass
    /// on settle read as opaque, then popped); off one frame before closing.
    @Published private(set) var tabGlass = false
    private var glassTask: Task<Void, Never>?
    /// A close waiting one frame for the glass to step aside.
    private var pendingClose: Task<Void, Never>?

    /// States whose body turns to glass once settled: open, peeking, and
    /// the drop panel.
    static func glassy(_ s: IslandState) -> Bool { s == .expanded || s == .peek || s == .drop }

    private func holdGlassUntilSettled(delay: Double = Motion.glassSettle) {
        glassTask?.cancel()
        glassReady = false
        guard Self.glassy(state) else { surfaceGlass = false; bodyGlass = false; tabGlass = false; return }
        glassTask = after(delay) { [weak self] in
            guard let self, Self.glassy(self.state) else { return }
            self.glassReady = true
            self.surfaceGlass = true
        }
    }

    /// Width of the expanded island for the current tab.
    var expandedWidth: CGFloat { metrics(for: .expanded).width }
    var expandedHeight: CGFloat { metrics(for: .expanded).height }

    @Published private(set) var primary: Activity?
    /// Ongoing activities in rank order; the first one not already in the
    /// island shows as the side tile.
    @Published private(set) var sideQueue: [Activity] = []

    /// The side tile's activity: the next ongoing one that isn't on show,
    /// whether the island is compact, peeking or showing an alert.
    var secondary: Activity? {
        let shown = state == .peek ? (peekActivity ?? primary?.id) : primary?.id
        return sideQueue.first { $0.id != shown }
    }
    /// Which activity the current peek is about.
    @Published private(set) var peekActivity: ActivityID? {
        didSet { if let q = askingPeek, peekActivity != q { askingPeek = nil } }
    }
    /// The hover switcher is open (compact, slightly enlarged, scrollable).
    @Published private(set) var switcherOpen = false
    /// Swipe-up dismissal in flight: content fades and the island shrinks
    /// back into the notch before the next activity (if any) grows out.
    @Published private(set) var dismissing = false
    /// Takeover "squish" (x, y scale), springs back to 1.
    @Published private(set) var squish = CGSize(width: 1, height: 1)
    /// Sideways stretch (points, + right) while two fingers pull the open
    /// island between tabs; springs back on release or when a tab switches.
    @Published private(set) var tabPull: CGFloat = 0
    /// Which way the last tab switch went (+1: towards the Shelf), so the
    /// content can be pulled in from that side.
    @Published private(set) var tabDirection: CGFloat = 0
    private var tabPullWatchdog: Task<Void, Never>?

    private(set) var layout: IslandLayout
    private let prefs = Preferences.shared
    private var activities: [ActivityID: Activity] = [:]
    private var expiryTasks: [ActivityID: Task<Void, Never>] = [:]
    private var pointerInside = false
    private var morphTasks: [Task<Void, Never>] = []
    private var hoverTask: Task<Void, Never>?
    private var collapseTask: Task<Void, Never>?
    private var peekTask: Task<Void, Never>?
    private var squishTask: Task<Void, Never>?
    /// Activity the user picked in the switcher; wins over priority until it
    /// ends or a transient alert takes over.
    private var pinnedID: ActivityID?
    /// Ongoing activities swiped up out of the wings (music, say). They keep
    /// running but stay tucked into the notch until a swipe down on it.
    private var minimized: Set<ActivityID> = [] {
        didSet {
            let ids = minimized.sorted { $0.rawValue < $1.rawValue }
            if ids != tuckedIDs { withAnimation(Motion.small) { tuckedIDs = ids } }
        }
    }
    var hasMinimized: Bool { !minimized.isEmpty }
    /// Out of sight while their own app is in front (Claude Code while the
    /// Claude app is): no wings, no peeks, back as soon as you switch away.
    /// Separate from `minimized`, so it never touches what you tucked.
    private var appHidden: Set<ActivityID> = []
    private func isHidden(_ id: ActivityID) -> Bool { minimized.contains(id) || appHidden.contains(id) }

    func setHiddenByApp(_ id: ActivityID, _ on: Bool) {
        guard on != appHidden.contains(id) else { return }
        islandLog.info("app \(on ? "hides" : "shows", privacy: .public) \(id.rawValue, privacy: .public)")
        if on { appHidden.insert(id) } else { appHidden.remove(id) }
        if on, state == .peek, peekActivity == id { endPeek() }
        reevaluate()
    }
    /// Tucked activities, for the little trace beside the notch.
    @Published private(set) var tuckedIDs: [ActivityID] = []
    /// Hidden for a set time ("Hide for 1 Hour"): news doesn't bring these
    /// back; they come back quietly when the time is up.
    private var snoozed: [ActivityID: Task<Void, Never>] = [:]
    /// Hovering the trace: a tucked activity shown in its peek, still tucked.
    private(set) var previewing: ActivityID?
    /// 0…1 while two fingers drag the island up into the notch: the content
    /// fades with it.
    @Published private(set) var tuckProgress: CGFloat = 0
    private var tuckDrag: TuckDrag?
    private var tuckDragWatchdog: Task<Void, Never>?
    private var tuckResetTask: Task<Void, Never>?
    private var switcherOpenTask: Task<Void, Never>?
    private var switcherCloseTask: Task<Void, Never>?
    /// What "swipe up to dismiss" does per activity (e.g. Calendar clears
    /// its heads-up). Transient alerts without one are simply removed.
    private var dismissActions: [ActivityID: () -> Void] = [:]
    /// After a dismissal the hover peek stays shut until the pointer leaves,
    /// so the next activity doesn't pop straight out under it.
    private var peekBlockedUntilLeave = false
    private var dismissTask: Task<Void, Never>?
    /// Hovering a compact alert opens its peek only after a short hold, so
    /// a quick hover-and-swipe-up can dismiss it from the wings.
    private var hoverPeekTask: Task<Void, Never>?
    /// Hovering the empty notch expands it only after resting a second.
    private var idleExpandTask: Task<Void, Never>?
    /// The peek shown by a swipe down lasts only while the pointer is on it.
    private var peekFollowsPointer = false
    private var holds: Set<HoldReason> = []

    init(geometry: NotchGeometry) {
        self.geometry = geometry
        layout = IslandLayout(baseNotch: geometry.notchSize, extraHeight: Self.extraHeight,
                              mirrorScale: Self.mirrorScale)
        shape = layout.idle
    }

    private static var extraHeight: CGFloat { quantizeHeight(CGFloat(Preferences.shared.islandHeight)) }

    /// Island Height in half-point steps, inside its range.
    static func quantizeHeight(_ h: CGFloat) -> CGFloat {
        let r = IslandLayout.extraHeights
        return min(r.upperBound, max(r.lowerBound, (h * 2).rounded() / 2))
    }

    /// "Notch", "+1.5 pt", "−2 pt".
    static func heightLabel(_ h: CGFloat) -> String {
        guard h != 0 else { return "Notch" }
        let n = abs(h) == abs(h).rounded() ? String(Int(abs(h))) : String(format: "%.1f", abs(h))
        return "\(h > 0 ? "+" : "−")\(n) pt"
    }

    // MARK: Fitting (Island Height, Mirror Size)

    /// What the adjuster on the notch is fitting.
    enum TuneKind { case islandHeight, mirrorSize }

    /// The island is being fitted on screen: it holds the shape being
    /// fitted and its edge follows the pointer; nothing else opens it.
    @Published private(set) var tuneKind: TuneKind?
    var tuning: Bool { tuneKind != nil }
    /// The value shown while fitting, in its own steps.
    @Published private(set) var tuneValue: CGFloat = 0
    @Published private(set) var tuneDragging = false
    private var tuneStart: CGFloat = 0
    private var tuneScrollCarry: CGFloat = 0

    private struct TuneSpec {
        let range: ClosedRange<CGFloat>
        let step: CGFloat
        /// Points the bottom edge moves per unit of value.
        let pointsPerUnit: CGFloat
        let home: CGFloat
        /// A tick is felt each time the value crosses one of these.
        let tick: CGFloat
        /// Scroll travel per step.
        let scrollPoints: CGFloat
    }

    private func spec(_ kind: TuneKind) -> TuneSpec {
        switch kind {
        case .islandHeight:
            return TuneSpec(range: IslandLayout.extraHeights, step: 0.5, pointsPerUnit: 1,
                            home: 0, tick: 1, scrollPoints: 8)
        case .mirrorSize:
            let r = IslandLayout.mirrorScales
            var lo = layout, hi = layout
            lo.mirrorScale = r.lowerBound; hi.mirrorScale = r.upperBound
            let k = (hi.expandedMirror.height - lo.expandedMirror.height) / (r.upperBound - r.lowerBound)
            return TuneSpec(range: r, step: 0.01, pointsPerUnit: max(k, 1),
                            home: 1, tick: 0.05, scrollPoints: 4)
        }
    }

    private func quantize(_ v: CGFloat, _ sp: TuneSpec) -> CGFloat {
        min(sp.range.upperBound, max(sp.range.lowerBound, (v / sp.step).rounded() * sp.step))
    }

    private func tunedValue(_ kind: TuneKind) -> CGFloat {
        kind == .islandHeight ? layout.extraHeight : layout.mirrorScale
    }

    /// The label for the value: "Notch" / "+1.5 pt", "Standard" / "85%".
    func tuneLabel(_ v: CGFloat) -> String {
        switch tuneKind ?? .islandHeight {
        case .islandHeight: return Self.heightLabel(v)
        case .mirrorSize: return Self.mirrorLabel(v)
        }
    }

    static func mirrorLabel(_ s: CGFloat) -> String {
        let pct = Int((s * 100).rounded())
        return pct == 100 ? "Standard" : "\(pct)%"
    }

    var tuneTitle: String { tuneKind == .mirrorSize ? "Mirror Size" : "Island Height" }
    var tuneHint: String { tuneKind == .mirrorSize ? "Drag to resize the mirror" : "Drag to line it up with the notch" }
    var tuneAtHome: Bool { tuneKind.map { tuneValue == spec($0).home } ?? true }

    func beginTuning(_ kind: TuneKind) {
        guard tuneKind != kind else { return }
        if tuning { endTuning(collapsing: false) }
        tuneKind = kind
        tuneValue = quantize(tunedValue(kind), spec(kind))
        switch kind {
        case .islandHeight:
            collapse()
            cancelMorph()
            withAnimation(Motion.expand) { shape = targetMetrics }
        case .mirrorSize:
            // Open on the mirror itself, so its size is judged live; a
            // pending hover-out must not close it underneath the adjuster.
            collapseTask?.cancel()
            hoverTask?.cancel()
            peekTask?.cancel()
            if state != .expanded { expand() }
            if selectedTab != .mirror { selectedTab = .mirror }
            cancelMorph()
            withAnimation(Motion.expand) { shape = targetMetrics }
        }
        Haptics.tap()
    }

    func endTuning() { endTuning(collapsing: true) }

    private func endTuning(collapsing: Bool) {
        guard let kind = tuneKind else { return }
        tuneDragging = false
        commitTune()
        tuneKind = nil
        let prefs = Preferences.shared
        if kind == .islandHeight, prefs.tuningIslandHeight { prefs.tuningIslandHeight = false }
        if kind == .mirrorSize, prefs.tuningMirrorSize { prefs.tuningMirrorSize = false }
        if kind == .mirrorSize, collapsing, !pointerInside, state >= .peek {
            collapse()
        } else {
            cancelMorph()
            withAnimation(Motion.expand) { shape = targetMetrics }
        }
    }

    /// Back to the standard value.
    func resetTune() {
        guard let kind = tuneKind else { return }
        setTuneLive(spec(kind).home)
        commitTune()
    }

    /// The edge follows the pointer 1:1, resists past either end and
    /// clicks into place at the standard value.
    func tuneDragChanged(_ dy: CGFloat) {
        guard let kind = tuneKind else { return }
        let sp = spec(kind)
        if !tuneDragging { tuneDragging = true; tuneStart = tunedValue(kind) }
        var v = tuneStart + dy / sp.pointsPerUnit
        let r = sp.range, k = sp.pointsPerUnit
        if v > r.upperBound { v = r.upperBound + Self.rubberBand((v - r.upperBound) * k) / k }
        else if v < r.lowerBound { v = r.lowerBound - Self.rubberBand((r.lowerBound - v) * k) / k }
        if abs(v - sp.home) * k < 1 { v = sp.home }  // detent at standard
        setTuneLive(v, animated: false)
    }

    func tuneDragEnded() {
        guard tuning, tuneDragging else { return }
        tuneDragging = false
        commitTune()
    }

    /// Two fingers on the trackpad: one step per bit of travel, for the
    /// last bit of precision. Fingers moving down make it bigger.
    func tuneScroll(fingersDown dy: CGFloat) {
        guard let kind = tuneKind, !tuneDragging else { return }
        let sp = spec(kind)
        tuneScrollCarry += dy
        guard abs(tuneScrollCarry) >= sp.scrollPoints else { return }
        let steps = (tuneScrollCarry / sp.scrollPoints).rounded(.towardZero)
        tuneScrollCarry -= steps * sp.scrollPoints
        setTuneLive(quantize(tunedValue(kind) + steps * sp.step, sp))
        commitTune()
    }

    private static func rubberBand(_ over: CGFloat, dimension: CGFloat = 10, c: CGFloat = 0.55) -> CGFloat {
        over * dimension * c / (dimension + c * abs(over))
    }

    private func setTuneLive(_ v: CGFloat, animated: Bool = true) {
        guard let kind = tuneKind else { return }
        let sp = spec(kind)
        let q = quantize(v, sp)
        if q != tuneValue {
            // A tick on each crossing of a whole step (and at standard).
            let crossed = (tuneValue / sp.tick).rounded(.down) != (q / sp.tick).rounded(.down)
                || (q - tuneValue) * (tuneValue - sp.home) < 0 || q == sp.home
            if crossed { Haptics.tap() }
            tuneValue = q
        }
        objectWillChange.send()
        if kind == .islandHeight { layout.extraHeight = v } else { layout.mirrorScale = v }
        cancelMorph()
        if animated {
            withAnimation(Motion.collapse) { shape = targetMetrics }
        } else {
            withAnimation(.interactiveSpring(response: 0.12, dampingFraction: 1)) { shape = targetMetrics }
        }
    }

    /// Settles on the nearest step and saves it.
    private func commitTune() {
        guard let kind = tuneKind else { return }
        let q = quantize(tunedValue(kind), spec(kind))
        tuneValue = q
        if tunedValue(kind) != q {
            objectWillChange.send()
            if kind == .islandHeight { layout.extraHeight = q } else { layout.mirrorScale = q }
            withAnimation(Motion.collapse) { shape = targetMetrics }
        }
        let prefs = Preferences.shared
        switch kind {
        case .islandHeight: if prefs.islandHeight != Double(q) { prefs.islandHeight = Double(q) }
        case .mirrorSize: if abs(prefs.mirrorSize - Double(q)) > 0.0001 { prefs.mirrorSize = Double(q) }
        }
    }

    /// Island Height changed in Settings: every state grows with it.
    /// Returns true when the layout (and so the window) changed size.
    @discardableResult
    func applyIslandHeight() -> Bool {
        let h = Self.extraHeight
        guard h != layout.extraHeight else { return false }
        layout.extraHeight = h
        cancelMorph()
        withAnimation(Motion.expand) { shape = targetMetrics }
        return true
    }

    private static var mirrorScale: CGFloat {
        let s = CGFloat(Preferences.shared.mirrorSize)
        return min(IslandLayout.mirrorScales.upperBound, max(IslandLayout.mirrorScales.lowerBound, s))
    }

    /// Accessories connected or gone: the Devices tab comes and goes with
    /// them, and fits their rows.
    func setDeviceRows(_ n: Int) {
        guard n != layout.deviceRows else { return }
        withAnimation(Motion.wings) {
            objectWillChange.send()
            layout.deviceRows = n
            if state == .expanded, selectedTab == .device {
                if n == 0, !isActive(.device) {
                    selectedTab = .nowPlaying
                }
                cancelMorph()
                shape = targetMetrics
            }
        }
    }

    /// The Teleprompter tab was turned on or off in Settings.
    func setPrompterTab(_ on: Bool) {
        guard on != layout.showPrompter else { return }
        objectWillChange.send()
        layout.showPrompter = on
        if !on, selectedTab == .prompter { withAnimation(Motion.small) { selectedTab = .nowPlaying } }
    }

    /// The teleprompter started or finished presenting: while it is, the
    /// island stays open when the pointer leaves or a click lands elsewhere.
    func setPresenting(_ on: Bool) { setHold(.prompter, on) }

    /// The teleprompter's script was added, cleared or opened for editing:
    /// the island takes the height that needs.
    func setPrompterRoom(_ room: PrompterRoom) {
        guard room != layout.prompterRoom else { return }
        objectWillChange.send()
        layout.prompterRoom = room
        guard state == .expanded, selectedTab == .prompter else { return }
        cancelMorph()
        withAnimation(Motion.wings) { shape = targetMetrics }
    }

    /// The drop target grows a little to fit its Convert tile.
    func setDropConverts(_ on: Bool) {
        guard on != layout.dropConverts else { return }
        objectWillChange.send()
        layout.dropConverts = on
        guard state == .drop else { return }
        cancelMorph()
        withAnimation(Motion.wings) { shape = targetMetrics }
    }

    /// A drive was attached or the last one removed: the Drives tab
    /// comes and goes with it.
    func setDrivesTab(_ on: Bool) {
        guard on != layout.showDrives else { return }
        objectWillChange.send()
        layout.showDrives = on
        if !on, selectedTab == .drives { withAnimation(Motion.small) { selectedTab = .nowPlaying } }
    }

    /// Several calendar events at once: its side pill widens for the count.
    func setCalendarStacked(_ on: Bool) {
        guard on != layout.calendarStacked else { return }
        withAnimation(Motion.wings) {
            objectWillChange.send()
            layout.calendarStacked = on
        }
    }

    /// The agent's step count changed: a peeking agent springs to fit.
    /// The Drives tab measured its cards: fit the island to them.
    func setDrivesContent(_ h: CGFloat) {
        let h = h.rounded()
        guard abs(h - layout.drivesContent) >= 1 else { return }
        objectWillChange.send()
        layout.drivesContent = h
        guard state == .expanded, selectedTab == .drives else { return }
        cancelMorph()
        withAnimation(Motion.wings) { shape = targetMetrics }
    }

    /// The Claude Code tab measured its sessions: fit the island to them.
    func setAgentContent(_ h: CGFloat) {
        let h = h.rounded()
        guard abs(h - layout.agentContent) >= 1 else { return }
        objectWillChange.send()
        layout.agentContent = h
        guard state == .expanded, selectedTab == .agents else { return }
        cancelMorph()
        withAnimation(Motion.wings) { shape = targetMetrics }
    }

    func setAgentUsage(_ on: Bool) {
        guard on != layout.agentUsage else { return }
        objectWillChange.send()
        layout.agentUsage = on
        guard state == .expanded, selectedTab == .agents else { return }
        cancelMorph()
        withAnimation(Motion.wings) { shape = targetMetrics }
    }

    func setAgentRows(_ n: Int, others: Int = 0, active: Bool = true, recent: Int = 0) {
        let n = min(max(n, 0), 4), o = min(max(others, 0), 4), r = min(max(recent, 0), 3)
        guard n != layout.agentRows || o != layout.agentOthers || active != layout.agentActive
                || r != layout.agentRecent else { return }
        objectWillChange.send()
        layout.agentRecent = r
        layout.agentRows = n
        layout.agentOthers = o
        layout.agentActive = active
        guard state == .peek && peekActivity == .agent || state == .expanded && selectedTab == .agents
        else { return }
        cancelMorph()
        withAnimation(Motion.wings) { shape = targetMetrics }
    }

    /// Mirror Size changed in Settings: an open mirror springs to it.
    func applyMirrorSize() {
        let s = Self.mirrorScale
        guard s != layout.mirrorScale else { return }
        layout.mirrorScale = s
        guard state == .expanded, selectedTab == .mirror else { return }
        cancelMorph()
        withAnimation(Motion.expand) { shape = targetMetrics }
    }

    /// Where the island is heading (used for hit testing, so the click area
    /// leads the animation instead of lagging behind it).
    var targetMetrics: IslandMetrics { metrics(for: state) }

    /// Like `layout.metrics(for:)`, but compact widens for activities that
    /// need room (the HUD's level bar).
    private func metrics(for state: IslandState) -> IslandMetrics {
        if tuneKind == .islandHeight { return layout.compact }
        if tuneKind == .mirrorSize { return layout.expandedMirror }
        let base: IslandMetrics
        if state == .compact, primary?.id == .hud { base = layout.compactHUD }
        // Wide wings make room for a label on the right; trimmed beside
        // the bubble that side is hidden, so the left keeps the usual width.
        else if state == .compact, primary?.wideWings == true, !trimsWing(in: state) { base = layout.compactWide }
        else if state == .peek, peekActivity == .device || peekActivity == .drive || peekActivity == .shelf { base = layout.peekDevice }
        else if state == .peek, peekActivity == .agent { base = layout.peekAgent }
        else if state == .expanded, showsLockPanel { base = layout.expandedLocked }
        else if state == .expanded, selectedTab == .device { base = layout.expandedDevices }
        else if state == .expanded, [.battery, .download].contains(selectedTab) { base = layout.expandedActivity }
        else if state == .expanded, selectedTab == .mirror { base = layout.expandedMirror }
        else if state == .expanded, selectedTab == .nowPlaying { base = layout.expandedMusic }
        else if state == .expanded, selectedTab == .calendar { base = layout.expandedCalendar }
        else if state == .expanded, selectedTab == .prompter { base = layout.expandedPrompter }
        else if state == .expanded, selectedTab == .agents { base = layout.expandedAgent }
        else if state == .expanded, selectedTab == .drives { base = layout.expandedDrives }
        else { base = layout.metrics(for: state) }
        if state == .compact, dismissing { return layout.idle }
        // A hovered peek with page dots: a strip at the bottom for them.
        if state == .peek, peekShowsDots {
            var m = base
            m.height += Self.peekDotsStrip
            return m
        }
        // Hovering the empty notch: it grows a little (blank), a hint that
        // it'll open, or that a tucked-away activity can be swiped back down.
        if state == .idle, isHovering, !Motion.reduceMotion { return layout.switcher(from: base) }
        return state == .compact && switcherOpen ? layout.switcher(from: base) : base
    }

    /// The hover peek works for anything worth showing, alone or not;
    /// volume / brightness HUDs and ambient info excepted.
    private func canPeek(_ a: Activity?) -> Bool {
        guard let a else { return false }
        return a.priority > .ambient && a.id != .hud && a.id != .unlock
    }

    /// Clicking an activity's peek does this instead of opening the island
    /// (return false to open as usual).
    private var peekTapActions: [ActivityID: () -> Bool] = [:]

    func setPeekTapAction(_ id: ActivityID, _ action: @escaping () -> Bool) {
        peekTapActions[id] = action
    }

    func setDismissAction(_ id: ActivityID, _ action: @escaping () -> Void) {
        dismissActions[id] = action
    }

    /// Ongoing (non-transient, non-ambient) activities the switcher pages
    /// through, highest priority first.
    var ongoing: [Activity] {
        activities.values
            .filter { !$0.isTransient && $0.priority > .ambient && !isHidden($0.id) }
            .sorted { $0.priority != $1.priority ? $0.priority > $1.priority : $0.since > $1.since }
    }

    /// While the hover switcher is open the wings' content grows with the
    /// island, so art and text keep their place relative to its edges.
    var switcherContentScale: CGFloat {
        guard switcherOpen, state == .compact else { return 1 }
        let base: IslandMetrics = primary?.id == .hud ? layout.compactHUD
            : primary?.wideWings == true ? layout.compactWide : layout.compact
        return layout.switcher(from: base).width / base.width
    }

    /// The state the island returns to when not expanded or peeking.
    var restingState: IslandState { primary == nil ? .idle : .compact }

    /// Gentle 1.0 → 1.04 "breathe" while the pointer rests on a closed island.
    var breatheScale: CGFloat { isHovering && state < .peek && !switcherOpen && !Motion.reduceMotion ? 1.04 : 1 }

    /// On screens without a notch the idle island would be a black blob in the
    /// menu bar, so it stays invisible until hovered or active.
    var islandOpacity: Double { geometry.hasNotch || state != .idle || isHovering || tuning ? 1 : 0 }

    func isActive(_ id: ActivityID) -> Bool { activities[id] != nil }

    // MARK: Geometry

    func updateGeometry(_ g: NotchGeometry) {
        guard g != geometry else { return }
        geometry = g
        // A new screen changes the notch, not what the tabs measured of
        // themselves: carry that over, or the island falls back to its
        // estimates (and cuts off the Claude Code tab) until it changes.
        var fresh = IslandLayout(baseNotch: g.notchSize, extraHeight: Self.extraHeight,
                                 mirrorScale: Self.mirrorScale)
        fresh.showDrives = layout.showDrives
        fresh.showPrompter = layout.showPrompter
        fresh.prompterRoom = layout.prompterRoom
        fresh.dropConverts = layout.dropConverts
        fresh.drivesContent = layout.drivesContent
        fresh.agentContent = layout.agentContent
        fresh.agentUsage = layout.agentUsage
        fresh.agentRecent = layout.agentRecent
        fresh.agentRows = layout.agentRows
        fresh.agentOthers = layout.agentOthers
        fresh.agentActive = layout.agentActive
        fresh.liveTabs = layout.liveTabs
        fresh.calendarStacked = layout.calendarStacked
        fresh.deviceRows = layout.deviceRows
        layout = fresh
        cancelMorph()
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { shape = metrics(for: state) }
    }

    // MARK: Activities

    /// Adds or updates an activity. Re-registering a transient activity
    /// restarts its lifetime (e.g. pressing a volume key again).
    func register(_ activity: Activity) {
        var a = activity
        if let existing = activities[a.id] { a.since = existing.since }
        activities[a.id] = a

        expiryTasks[a.id]?.cancel()
        if let lifetime = a.lifetime { scheduleExpiry(a.id, in: lifetime) }
        reevaluate()
    }

    /// The pointer rests on the tab bar while it's the level slider: the
    /// HUD stays until the pointer moves away.
    var levelHovered = false

    /// The pointer is near a peek's own buttons (Join, the close cross):
    /// it's aiming for one, so the island doesn't open under it.
    private(set) var peekActionsHovered = false

    func peekActionsHover(_ inside: Bool) {
        guard inside != peekActionsHovered else { return }
        peekActionsHovered = inside
        // The same in the wings (the calendar's clear button): resting there
        // doesn't open the island; moving back onto the rest of it does,
        // after the usual rest.
        if state == .compact {
            if inside {
                switcherOpenTask?.cancel(); switcherOpenTask = nil
                hoverPeekTask?.cancel(); hoverPeekTask = nil
            } else if pointerInside, switcherOpen {
                armSwitcherExpand()
            }
            return
        }
        guard state == .peek else { return }
        if inside {
            peekExpandTask?.cancel(); peekExpandTask = nil
            peekTask?.cancel(); peekTask = nil
        } else if pointerInside {
            // Moved off the buttons but still on the peek: open after the
            // usual rest rather than at once.
            armPeekExpand()
        }
    }

    /// Ends a transient activity, unless the pointer is resting on it
    /// (in the wings or its peek): then it waits until the pointer lets go.
    private func scheduleExpiry(_ id: ActivityID, in seconds: TimeInterval) {
        expiryTasks[id] = after(seconds) { [weak self] in
            guard let self else { return }
            let peeking = self.state == .peek && self.peekActivity == id
            let showing = self.state == .compact && self.primary?.id == id && !self.dismissing
            let heldLevel = id == .hud && self.levelHovered && self.state == .expanded
            if (peeking && (self.pointerInside || self.peekTask == nil)) || (showing && self.pointerInside) || heldLevel {
                self.scheduleExpiry(id, in: 0.5)
            } else {
                self.remove(id)
            }
        }
    }

    /// Charging and device alerts: hovering opens their own peek rather
    /// than the switcher or the expanded (music) island.
    private func hoverPeekID(_ a: Activity?) -> ActivityID? {
        guard let id = a?.id, id == .battery || id == .device else { return nil }
        return id
    }

    func remove(_ id: ActivityID) {
        expiryTasks[id]?.cancel()
        expiryTasks[id] = nil
        minimized.remove(id)
        snoozed.removeValue(forKey: id)?.cancel()
        if previewing == id { previewing = nil }
        guard activities.removeValue(forKey: id) != nil else { return }
        if peekActivity == id { endPeek() }
        reevaluate()
    }

    private func reevaluate() {
        let ranked = activities.values.filter { !isHidden($0.id) }.sorted {
            $0.priority != $1.priority ? $0.priority > $1.priority : $0.since > $1.since
        }
        if let p = pinnedID, activities[p] == nil || activities[p]?.isTransient == true || minimized.contains(p) {
            pinnedID = nil
        }
        var newPrimary = ranked.first
        // The user's pick in the switcher wins, unless a transient alert
        // (HUD, charging) is taking over for a moment.
        if let p = pinnedID, !appHidden.contains(p), let pinned = activities[p], newPrimary?.isTransient != true {
            newPrimary = pinned
        }
        // The split bubble is for two ongoing things (music + calendar). A
        // transient takeover (HUD, alert) hides the rest until it ends, and
        // ambient info never gets a bubble.
        // The next ongoing activity waits as a small tile beside the wings
        // (music beside a meeting, Claude Code beside music, ...).
        let newSide = ongoing
        let old = primary
        let oldTarget = targetMetrics

        // A takeover closes the switcher; so does running out of things to show.
        if switcherOpen, !canPeek(newPrimary) || (newPrimary?.isTransient == true && newPrimary?.id != old?.id) {
            switcherOpen = false
        }

        // A higher-priority activity interrupting a visible one: squish.
        if let old, let newPrimary, old.id != newPrimary.id, old.id != pinnedID,
           newPrimary.priority > old.priority, state == .compact, newPrimary.id != .hud {
            playSquish()
        }

        withAnimation(Motion.wings) {
            primary = newPrimary
            sideQueue = newSide
        }

        // An urgent transient activity (HUD, charging) cuts a peek short.
        // (The HUD itself takes the peek over instead; see `HUDService`.)
        if state == .peek, let p = newPrimary, p.isTransient, p.priority >= .hud,
           p.id != peekActivity, p.id != .hud {
            peekTask?.cancel()
            peekTask = nil
            go(to: .compact)
            return
        }

        if state < .peek, !dismissing {
            if restingState == state {
                // Same state, maybe different wing width: retarget the shape.
                let t = targetMetrics
                if t != oldTarget {
                    cancelMorph()
                    withAnimation(Motion.wings) { shape = t }
                }
            } else {
                go(to: restingState)
            }
        }
        armSwitcher()
    }

    // MARK: Peek

    /// Briefly grows the island to show more about an activity (e.g. a new
    /// track), then settles back to compact. Ignored while expanded.
    func peek(_ id: ActivityID, duration: TimeInterval = 2.8) {
        guard state < .drop, let a = activities[id], !appHidden.contains(id),
              !minimized.contains(id) || previewing == id else { return }
        // A track change doesn't talk over a question; an alert does.
        if let q = askingPeek, q != id, state == .peek, a.priority <= .nowPlaying { return }
        if askingPeek != id { askingPeek = nil }
        // Don't let a track change peek over a HUD or an alert.
        if let p = primary, p.id != id, p.isTransient, p.priority > a.priority { return }
        let wasPeek = state == .peek && peekActivity != id
        peekFollowsPointer = false
        peekFromBubble = false
        sidePeekOrigin = nil
        peekActivity = id
        go(to: .peek)
        // Already peeking something else: resize to this peek's width.
        if wasPeek {
            let target = metrics(for: .peek)
            withAnimation(Motion.expand) { shape = target }
        }
        peekTask?.cancel()
        peekTask = after(duration) { [weak self] in
            guard let self else { return }
            // Keep the peek while the pointer rests on it (or on the side
            // tile it was opened from).
            if self.pointerInside || self.bubbleHovered {
                self.peekTask = nil
                return
            }
            self.endPeek()
        }
    }

    /// The peek that's asking something (the Shelf's "Remove from Shelf?").
    /// Hovering holds it open for its buttons instead of opening the island.
    private(set) var askingPeek: ActivityID? {
        didSet { if oldValue != nil, askingPeek == nil { onAskEnded?() } }
    }
    var onAskEnded: (() -> Void)?

    /// Whether the island is free to ask something now.
    func canAsk(_ id: ActivityID) -> Bool {
        state < .drop && activities[id] != nil && !screenLocked && !dismissing && !tuning && holds.isEmpty
    }

    /// Peeks at an activity to ask about it, even while it's tucked away.
    /// False if something more important has the island.
    func ask(_ id: ActivityID, duration: TimeInterval = 8) -> Bool {
        guard canAsk(id) else { return false }
        let tucked = minimized.contains(id)
        let before = previewing
        if tucked { previewing = id }
        peek(id, duration: duration)
        guard state == .peek, peekActivity == id else {
            if tucked { previewing = before }
            return false
        }
        askingPeek = id
        return true
    }

    func endAsk() {
        guard askingPeek != nil else { return }
        endPeek()
    }

    /// A hovered peek with other activities running shows page dots, so a
    /// swipe can step between them; alone, hovering just opens the island.
    var peekShowsDots: Bool { state == .peek && isHovering && pointerInside && ongoing.count > 1 }
    static let peekDotsStrip: CGFloat = 18
    /// Where the page dots sit: just under the peek's own content.
    var peekDotsTop: CGFloat { metrics(for: .peek).height - Self.peekDotsStrip + 2 }

    /// The dots strip comes and goes with the hover: resize the peek to fit.
    private func retargetPeekForDots() {
        guard state == .peek, !dismissing else { return }
        let t = targetMetrics
        guard t != shape else { return }
        cancelMorph()
        withAnimation(Motion.expand) { shape = t }
    }

    private func endPeek() {
        peekFollowsPointer = false
        peekFromBubble = false
        previewing = nil
        peekTask?.cancel()
        peekTask = nil
        if state == .peek { go(to: restingState) }
    }

    // MARK: Intents

    /// Lock screen up: the island shows the padlock and nothing opens by
    /// itself. Hovering opens it onto a locked panel only, so no music,
    /// calendar or Shelf content shows to whoever is there.
    @Published private(set) var screenLocked = false
    /// Just unlocked: the open island shows the padlock sprung open rather
    /// than a tab, until it closes.
    @Published private(set) var unlockedPanel = false
    /// The locked or unlocked padlock panel stands in for the tabs.
    var showsLockPanel: Bool { screenLocked || unlockedPanel }

    func setScreenLocked(_ on: Bool) {
        screenLocked = on
        guard on else {
            // Unlocked while open: the padlock springs open in place.
            if state == .expanded {
                withAnimation(Motion.bouncy) { unlockedPanel = true }
            }
            return
        }
        pointerMoved(inside: false)
        withAnimation(Motion.small) { isHovering = false }
        collapse()
    }

    func expand() {
        guard state != .expanded, !screenLocked || pointerInside else { return }
        peekTask?.cancel()
        // Opened from a tucked activity's preview: it's back.
        if let id = previewing {
            previewing = nil
            minimized.remove(id)
            snoozed.removeValue(forKey: id)?.cancel()
            reevaluate()
        }
        // The camera never turns on by itself: opening the island again
        // goes back to Now Playing rather than straight into the mirror.
        if selectedTab == .mirror { selectedTab = .nowPlaying }
        // Opening from a peek lands on that peek's tab (hovering the Claude
        // Code peek opens the Claude Code tab), else on the main activity's.
        var peekTab = openingTab
        openingTab = nil
        if peekTab == nil, state == .peek {
            switch peekActivity {
            case .agent: peekTab = .agents
            case .drive: peekTab = .drives
            case .calendar: peekTab = .calendar
            default: break
            }
        }
        let source: ActivityID? = state == .drop ? nil : state == .peek ? peekActivity : primary?.id
        // Opening from any peek (music peeked from its side tile) lands on
        // that activity, never snapping back to the main one's tab.
        let peekedTab: IslandTab? = state == .peek ? peekActivity.flatMap { activities[$0] }.flatMap(Self.tab(for:)) : nil
        // Live tabs: whatever's running now, and the one it opened from.
        var live: Set<IslandTab> = []
        if isActive(.battery) { live.insert(.battery) }
        if isActive(.device) { live.insert(.device) }
        if isActive(.download) { live.insert(.download) }
        if let source, let t = Self.liveTab(for: source) { live.insert(t) }
        if live != layout.liveTabs { objectWillChange.send(); layout.liveTabs = live }
        if Self.liveTab(for: selectedTab) && !live.contains(selectedTab),
           !(selectedTab == .device && layout.showDevices) { selectedTab = .nowPlaying }
        if peekTab == nil, let source { peekTab = Self.liveTab(for: source) }
        if state == .drop {
            selectedTab = .shelf
        } else if let tab = peekTab ?? peekedTab ?? primary.flatMap(Self.tab(for:)) {
            selectedTab = tab
        }
        // Opened during the unlock flourish: the unlocked padlock panel.
        unlockedPanel = !screenLocked && isActive(.unlock)
        if !showsLockPanel { expandObservers.forEach { $0(source) } }
        go(to: .expanded)
        Haptics.heavy()
    }

    func collapse() {
        collapseTask?.cancel()
        clickHoldMetrics = nil
        guard state >= .peek else { return }
        holds.removeAll()
        go(to: restingState)
    }

    /// Opens straight onto the Shelf tab (⌃⌘V, menu).
    func showShelf() {
        withAnimation(Motion.small) { selectedTab = .shelf }
        if state != .expanded { expand() }
    }

    // MARK: Drop target

    /// A drag is approaching: become the drop target.
    func enterDrop() {
        guard state != .drop else { return }
        collapseTask?.cancel()
        peekTask?.cancel()
        hoverTask?.cancel()
        go(to: .drop)
        Haptics.heavy()
    }

    /// The island "swallows" a drop.
    func gulp() { playSquish() }

    func setHold(_ reason: HoldReason, _ on: Bool) {
        if on {
            holds.insert(reason)
            collapseTask?.cancel()
        } else if holds.remove(reason) != nil, holds.isEmpty, !pointerInside, state >= .drop {
            collapseTask?.cancel()
            collapseTask = after(prefs.collapseDelay) { [weak self] in self?.collapse() }
        }
    }

    func isHeld(_ reason: HoldReason) -> Bool { holds.contains(reason) }


    var isPointerInside: Bool { pointerInside }

    func toggleExpanded() { state == .expanded ? collapse() : expand() }

    func handleTap() {
        guard !tuning else { return }
        // Something swiped away (an event, music) waits in the notch: a
        // click on the notch brings it back out instead of opening.
        if state < .peek, hasMinimized, !dismissing {
            restoreMinimized()
            return
        }
        // Clicking a tucked activity's preview brings it back for good.
        if state == .peek, let id = previewing {
            restore(id)
            return
        }
        // A peek with its own click (a drive: open it in Finder).
        if state == .peek, let id = peekActivity, peekTapActions[id]?() == true {
            peekTask?.cancel()
            peekTask = nil
            collapse()
            return
        }
        if state != .expanded { expand() }
    }

    /// Press and hold on a closed event heads-up: peek at the event (name,
    /// time, place) without opening the island.
    func holdPeek() {
        guard state == .compact, !screenLocked, primary?.id == .calendar else { return }
        hoverPeekTask?.cancel()
        peek(.calendar, duration: 4)
        Haptics.tap()
    }

    /// Told which activity the island was opened from (nil: none), so a
    /// tab can open on that activity's own detail.
    var expandObservers: [(ActivityID?) -> Void] = []

    /// The open island is showing one activity in full (the event view)
    /// on this tab. A two-finger swipe up tucks that activity into the notch.
    var expandedFocus: (tab: IslandTab, id: ActivityID)?

    /// Swipe up on the open island while it shows one activity: the island
    /// closes and the activity is tucked away (still live) until a swipe
    /// down on the notch brings it back through its peek.
    func dismissExpanded() {
        guard state == .expanded, !dismissing, let f = expandedFocus, selectedTab == f.tab,
              activities[f.id] != nil else { return }
        islandLog.info("tuck \(f.id.rawValue, privacy: .public) from expanded")
        Haptics.tap()
        hoverPeekTask?.cancel(); hoverPeekTask = nil
        idleExpandTask?.cancel(); idleExpandTask = nil
        peekBlockedUntilLeave = true
        minimized.insert(f.id)
        reevaluate()
        collapse()
    }

    /// A clicked tab can shrink the island out from under the pointer.
    /// Until the pointer is on the new shape, the area the island covered
    /// before the click still counts as the island, so the shrink alone
    /// never closes it; moving away does. Swipes don't set this.
    private(set) var clickHoldMetrics: IslandMetrics?

    func releaseClickHold() { clickHoldMetrics = nil }

    func selectTab(_ tab: IslandTab, byClick: Bool = false) {
        guard tab != selectedTab else { return }
        if byClick, let i = layout.tabs.firstIndex(of: selectedTab),
           let j = layout.tabs.firstIndex(of: tab) {
            pulseTabPull(j > i ? 1 : -1)
        }
        if byClick {
            var m = clickHoldMetrics ?? targetMetrics
            m.width = max(m.width, targetMetrics.width)
            m.height = max(m.height, targetMetrics.height)
            clickHoldMetrics = m
        } else {
            clickHoldMetrics = nil
        }
        let dir: CGFloat = {
            guard let i = layout.tabs.firstIndex(of: selectedTab),
                  let j = layout.tabs.firstIndex(of: tab) else { return 0 }
            return j > i ? 1 : -1
        }()
        // The outgoing tab keeps the transition it last rendered with, so a
        // new direction has to land a frame before the switch itself.
        if dir != tabDirection {
            tabDirection = dir
            DispatchQueue.main.async { [weak self] in
                withAnimation(Motion.small) { self?.selectedTab = tab }
            }
        } else {
            withAnimation(Motion.small) { selectedTab = tab }
        }
    }

    /// Two-finger swipe: the next/previous tab, stopping at the ends.
    func stepTab(by delta: Int) {
        let all = layout.tabs
        guard state == .expanded, let i = all.firstIndex(of: selectedTab) else { return }
        let j = i + delta
        guard all.indices.contains(j) else { return }
        selectTab(all[j])
        Haptics.tap()
        // The stretch lets go as the tab gives way: a short elastic snap
        // back, before the next stretch of the same swipe takes hold.
        releaseTabPull()
    }

    /// Two fingers moving sideways on the open island: it stretches after
    /// them, rubber-banded, so a swipe short of a switch (or past the last
    /// tab) still answers. `dx` is finger travel, positive to the right.
    func trackTabPull(_ dx: CGFloat) {
        guard state == .expanded, !Motion.reduceMotion else { return }
        let d: CGFloat = 14, c: CGFloat = 0.55
        let s = dx * d * c / (d + c * abs(dx))
        withAnimation(.interactiveSpring(response: 0.16, dampingFraction: 0.9)) { tabPull = s }
        tabPullWatchdog?.cancel()
        tabPullWatchdog = after(0.35) { [weak self] in self?.releaseTabPull() }
    }

    func releaseTabPull() {
        tabPullWatchdog?.cancel(); tabPullWatchdog = nil
        guard tabPull != 0 else { return }
        withAnimation(Motion.bouncy) { tabPull = 0 }
    }

    /// A clicked tab tugs the island briefly towards it.
    private func pulseTabPull(_ dir: CGFloat) {
        guard state == .expanded, !Motion.reduceMotion else { return }
        withAnimation(.easeOut(duration: 0.09)) { tabPull = dir * 6 }
        tabPullWatchdog?.cancel()
        tabPullWatchdog = after(0.09) { [weak self] in self?.releaseTabPull() }
    }

    /// Two-finger swipe in the hover switcher: the next/previous ongoing
    /// activity, wrapping around.
    func stepActivity(by delta: Int) {
        // Swiping on a peek: the next activity's peek takes its place, and
        // the island stays open in peek until the pointer leaves.
        if state == .peek, pointerInside, ongoing.count > 1, !dismissing {
            let list = ongoing
            let i = list.firstIndex { $0.id == peekActivity } ?? list.firstIndex { $0.id == primary?.id } ?? 0
            let next = list[(i + delta + list.count) % list.count].id
            pinnedID = next
            reevaluate()
            peek(next, duration: 4)
            if state == .peek, peekActivity == next { armPeekExpand() }
            Haptics.tap()
            return
        }
        // Swiping on wings that open on hover instead of offering the
        // switcher (Claude Code, alerts that peek): the switcher opens here.
        if state == .compact, !switcherOpen, pointerInside, ongoing.count > 1 {
            hoverPeekTask?.cancel(); hoverPeekTask = nil
            setSwitcher(true)
        }
        guard state == .compact, switcherOpen else { return }
        let list = ongoing
        guard list.count > 1 else { return }
        let i = list.firstIndex { $0.id == primary?.id } ?? 0
        let j = (i + delta + list.count) % list.count
        pinnedID = list[j].id
        reevaluate()
        armSwitcherExpand()
        Haptics.tap()
    }

    /// Swipe up while hovering: the activity shrinks back into the notch
    /// and is dismissed, leaving whatever else is running in the wings.
    /// Works on an alert in the wings, its open peek, and the switcher.
    /// Ones that can't be dismissed (music, a running timer) just close
    /// the peek or switcher.
    func dismissPeeked() {
        guard !dismissing else { return }
        hoverPeekTask?.cancel(); hoverPeekTask = nil
        if state == .peek, let id = peekActivity, let a = activities[id] {
            peekBlockedUntilLeave = true
            Haptics.tap()
            if let action = dismissActions[id] { action(); tuckIfStillLive(id) }
            else if a.isTransient { remove(id) } else { minimize(id) }
            if state == .peek { endPeek() }
            return
        }
        guard state == .compact, let p = primary else { return }
        // Alerts are removed; ongoing things (music) are tucked away.
        let action: () -> Void = dismissActions[p.id].map { act in { [weak self] in act(); self?.tuckIfStillLive(p.id) } }
            ?? (p.isTransient ? { [weak self] in self?.remove(p.id) } : { [weak self] in self?.minimize(p.id) })
        peekBlockedUntilLeave = true
        islandLog.info("dismiss \(p.id.rawValue, privacy: .public)")
        switcherOpenTask?.cancel(); switcherOpenTask = nil
        switcherCloseTask?.cancel()
        cancelMorph()
        Haptics.tap()
        // Content out first, then height and width tuck into the notch:
        // the same order as any collapse, so it reads as going back in.
        withAnimation(Motion.contentOut) {
            dismissing = true
            switcherOpen = false
        }
        let idle = layout.idle
        morphTasks.append(after(Motion.collapseLead) { [weak self] in
            withAnimation(Motion.collapse) {
                self?.shape.height = idle.height
                self?.shape.bottomRadius = idle.bottomRadius
            }
        })
        morphTasks.append(after(Motion.collapseLead + Motion.morphStagger) { [weak self] in
            withAnimation(Motion.collapse) {
                self?.shape.width = idle.width
                self?.shape.topRadius = idle.topRadius
            }
        })
        dismissTask?.cancel()
        dismissTask = after(0.45) { [weak self] in
            guard let self else { return }
            action()
            withAnimation(Motion.small) { self.dismissing = false }
            // Whatever is left grows back out of the notch.
            if self.state == .compact, self.primary != nil { self.regrow() } else if self.restingState != self.state {
                self.go(to: self.restingState)
            }
        }
    }

    private func minimize(_ id: ActivityID) {
        islandLog.info("minimize \(id.rawValue, privacy: .public)")
        minimized.insert(id)
        reevaluate()
    }

    /// A dismiss action ran (an agent's finished turn went quiet) but the
    /// activity is still going: tuck it rather than leave it in the wings.
    private func tuckIfStillLive(_ id: ActivityID) {
        guard let a = activities[id], !a.isTransient else { return }
        minimize(id)
    }

    /// Something worth seeing happened to a tucked activity (a new track,
    /// the meeting starting, the agent needing you): it comes back out.
    /// The caller peeks it as usual. Snoozed ones stay put.
    func surface(_ id: ActivityID) {
        guard minimized.contains(id), snoozed[id] == nil else { return }
        islandLog.info("surface \(id.rawValue, privacy: .public)")
        minimized.remove(id)
        reevaluate()
    }

    /// The activity the island's right-click menu acts on.
    var contextActivity: ActivityID? {
        let id: ActivityID?
        switch state {
        case .expanded:
            if let f = expandedFocus, selectedTab == f.tab { id = f.id } else {
                id = activities.values.first { Self.tab(for: $0) == selectedTab }?.id
            }
        case .peek: id = peekActivity
        case .compact: id = primary?.id
        default: id = nil
        }
        guard let id, let a = activities[id], !a.isTransient, canPeek(a), !isHidden(id) else { return nil }
        return id
    }

    /// Right-click "Hide…": tucks an activity, for good until it has news
    /// (`duration` nil) or for a set time, after which it comes back quietly.
    func tuck(_ id: ActivityID, for duration: TimeInterval? = nil) {
        guard activities[id] != nil else { return }
        islandLog.info("tuck \(id.rawValue, privacy: .public) for \(duration ?? -1)")
        snoozed.removeValue(forKey: id)?.cancel()
        if let duration {
            snoozed[id] = after(duration) { [weak self] in
                guard let self else { return }
                self.snoozed[id] = nil
                guard self.minimized.contains(id) else { return }
                self.minimized.remove(id)
                self.reevaluate()
            }
        }
        peekBlockedUntilLeave = true
        minimized.insert(id)
        if state == .expanded { collapse(); reevaluate(); return }
        if state == .peek, peekActivity == id { endPeek() }
        reevaluate()
    }

    /// One tucked activity back out (clicked in the trace).
    func restore(_ id: ActivityID) {
        guard minimized.contains(id) else { return }
        snoozed.removeValue(forKey: id)?.cancel()
        minimized.remove(id)
        previewing = nil
        Haptics.tap()
        reevaluate()
        if state < .drop {
            peek(id, duration: 2.5)
            if state == .peek { peekFollowsPointer = true }
        }
    }

    /// Where the tucked trace sits: a small pill just right of the island,
    /// centred on the menu bar. Canvas coordinates (top-left origin).
    @Published private(set) var bubbleHovered = false

    /// The side tile is sliding into (or back out of) the island, so the
    /// tiles move along the menu bar rather than popping.
    @Published private(set) var bubbleSliding = false
    private var bubblePeekTask: Task<Void, Never>?
    /// The peek was opened from a side tile: hovering only ever holds it;
    /// a click is what opens the island.
    private var peekFromBubble = false
    private var bubbleSlideReset: Task<Void, Never>?

    /// Resting on a side tile makes it the main activity: it slides into
    /// the island and the old main activity takes its place beside it.
    /// The pointer is then over the swapped tile, so it has to leave and
    /// come back before the tiles swap again.
    /// Where the pointer was when a side tile's hover peeked it: moving on
    /// from there opens the island on it.
    private var sidePeekOrigin: CGPoint?

    /// Every pointer move: after a side tile's peek, moving the pointer
    /// (on the peek or the tile) opens the island on that activity.
    func pointerTravelled(to p: CGPoint) {
        guard let o = sidePeekOrigin else { return }
        guard state == .peek, peekFromBubble, !dismissing else { sidePeekOrigin = nil; return }
        guard pointerInside, !peekActionsHovered, !fingersDown,
              hypot(p.x - o.x, p.y - o.y) > 10 else { return }
        sidePeekOrigin = nil
        if let id = peekActivity, let a = activities[id] { openingTab = Self.tab(for: a) }
        expand()
    }

    func setBubbleHovered(_ on: Bool) {
        guard !tuning || !on else { return }
        bubbleHovered = on
        bubblePeekTask?.cancel(); bubblePeekTask = nil
        if on {
            guard state == .compact, !dismissing, !screenLocked, let s = secondary else { return }
            bubbleSlideReset?.cancel()
            bubbleSliding = true
            // A short rest first, so skimming past the tile does nothing;
            // the flag lands a frame ahead so the slide transition is used.
            bubblePeekTask = after(0.15) { [weak self] in
                guard let self else { return }
                self.bubblePeekTask = nil
                guard self.bubbleHovered, self.state == .compact, !self.dismissing,
                      self.secondary?.id == s.id else { return }
                self.pinnedID = s.id
                self.reevaluate()
                Haptics.tap()
                self.settleBubbleSlide()
                // And peeks it; moving on from there opens it.
                guard self.canPeek(self.activities[s.id]) else { return }
                self.peek(s.id, duration: 2.8)
                guard self.state == .peek else { return }
                self.peekFollowsPointer = true
                self.peekFromBubble = true
                self.sidePeekOrigin = NSEvent.mouseLocation
            }
        } else {
            settleBubbleSlide()
            closeSwitcherSoon()
        }
    }

    /// Back to the plain droplet once the tiles have slid home.
    private func settleBubbleSlide() {
        bubbleSlideReset?.cancel()
        bubbleSlideReset = after(1.2) { [weak self] in
            guard let self else { return }
            self.bubbleSlideReset = nil
            if self.state != .peek, !self.bubbleHovered { self.bubbleSliding = false }
            else { self.settleBubbleSlide() }
        }
    }

    /// Set just before `expand()` to open on a particular tab.
    private var openingTab: IslandTab?

    /// The split bubble beside the wings (music next to Claude Code).
    var bubbleVisible: Bool { (state == .compact || state == .peek) && secondary != nil && !dismissing && !screenLocked }

    /// With the split bubble beside it, the compact island drops its right
    /// wing: the left edge stays put and the right edge stops at the notch's,
    /// so the bubble sits right beside the notch. Hovering the island brings
    /// the right wing back for a moment, pushing the bubble along.
    var trimsWing: Bool { trimsWing(in: state) }

    /// Whether the island would be trimmed in `s` (asked while sizing a
    /// state it is still heading for, e.g. back from a peek).
    private func trimsWing(in s: IslandState) -> Bool {
        s == .compact && !switcherOpen && !dismissing && !screenLocked
            && sideQueue.contains { $0.id != primary?.id }
    }

    func islandTrim(metrics: IslandMetrics? = nil) -> CGFloat {
        guard trimsWing else { return 0 }
        let m = metrics ?? targetMetrics
        return max(0, ((m.width - layout.notch.width) / 2).rounded())
    }

    /// How far the trimmed island's centre sits left of the notch's.
    func islandShift() -> CGFloat { -islandTrim() / 2 }

    /// The island's outline with the trim taken off (still centred; offset
    /// it by `islandShift()`).
    func trimmed(_ m: IslandMetrics) -> IslandMetrics {
        var t = m
        t.width -= islandTrim()
        return t
    }

    func bubbleRect(canvasWidth: CGFloat, metrics: IslandMetrics? = nil) -> CGRect {
        let m = metrics ?? targetMetrics
        let h = layout.sideHeight
        return CGRect(x: canvasWidth / 2 + m.outerWidth / 2 - islandTrim(metrics: m) + 6, y: layout.sideTop(h),
                      width: layout.bubbleWidth(secondary?.id), height: h)
    }

    /// Clicking the bubble opens the island on its activity's tab.
    func openSecondary() {
        guard let s = secondary else { return }
        openingTab = Self.tab(for: s)
        Haptics.tap()
        expand()
    }

    /// Tucking away the only thing running leaves just the bare notch: the
    /// trace shows once there's something else going on, or several tucked.
    var traceVisible: Bool {
        !tuckedIDs.isEmpty && (tuckedIDs.count > 1 || !ongoing.isEmpty)
            && state < .peek && !dismissing && !screenLocked
    }

    func traceRect(canvasWidth: CGFloat, metrics: IslandMetrics? = nil) -> CGRect {
        let m = metrics ?? targetMetrics
        let size = Self.traceSize(count: tuckedIDs.count, height: layout.sideHeight)
        // After the music bubble when it's showing.
        let afterBubble = bubbleVisible ? layout.bubbleWidth(secondary?.id) + 6 : 0
        return CGRect(x: canvasWidth / 2 + m.outerWidth / 2 - islandTrim(metrics: m) + 6 + afterBubble,
                      y: layout.sideTop(size.height),
                      width: size.width, height: size.height)
    }

    static func traceSize(count: Int, height: CGFloat) -> CGSize {
        let n = CGFloat(max(count, 1))
        return CGSize(width: max((height * 1.9).rounded(), height + n * 12 + (n - 1) * 4), height: height)
    }

    /// The newest tucked activity (what a trace hover previews).
    var topTucked: ActivityID? {
        minimized.compactMap { activities[$0] }
            .max { $0.priority != $1.priority ? $0.priority < $1.priority : $0.since < $1.since }?.id
    }

    private var tracePreviewTask: Task<Void, Never>?
    private var traceHovered = false

    /// Pointer on the tucked trace: preview the newest tucked activity in its
    /// peek without un-tucking it. Leaving the peek ends the preview.
    func setTracePreview(_ on: Bool) {
        tracePreviewTask?.cancel(); tracePreviewTask = nil
        traceHovered = on
        guard on else { closeSwitcherSoon(); return }
        // A short rest first, so passing over the trace doesn't pop it open.
        tracePreviewTask = after(0.2) { [weak self] in
            guard let self else { return }
            self.tracePreviewTask = nil
            guard self.state < .peek, !self.dismissing, !self.screenLocked, self.previewing == nil,
                  let top = self.topTucked else { return }
            self.previewing = top
            self.peek(top, duration: 2)
            if self.state == .peek { self.peekFollowsPointer = true } else { self.previewing = nil }
        }
    }

    /// Swipe down on the notch: tucked-away activities come back out.
    /// Comes back through its peek (the full player for music), then
    /// settles into the wings once the pointer leaves.
    func restoreMinimized() {
        guard !minimized.isEmpty, state < .peek, !dismissing else { return }
        idleExpandTask?.cancel(); idleExpandTask = nil
        let top = minimized.compactMap { activities[$0] }
            .max { $0.priority != $1.priority ? $0.priority < $1.priority : $0.since < $1.since }
        minimized.removeAll()
        snoozed.values.forEach { $0.cancel() }
        snoozed.removeAll()
        peekBlockedUntilLeave = true
        Haptics.tap()
        reevaluate()
        if let top {
            peek(top.id, duration: 2.5)
            if state == .peek { peekFollowsPointer = true }
        }
    }

    // MARK: Finger-tracked tuck

    enum TuckDrag { case tuck, restore, stretch }

    /// Two fingers moving on the island: `up` is how far they've travelled
    /// upwards (negative: down). Up shrinks the island towards the notch,
    /// down stretches it, rubber-banded, until `endTuckDrag(velocity:)`.
    /// Returns false when a vertical drag means nothing here.
    @discardableResult
    func trackTuckDrag(_ up: CGFloat) -> Bool {
        guard !dismissing, !screenLocked else { return false }
        let canTuck = state == .compact && primary != nil
            || state == .peek && peekActivity != nil
            || state == .expanded && expandedFocus.map { $0.tab == selectedTab && activities[$0.id] != nil } == true
        let canRestore = state < .peek && hasMinimized
        let kind: TuckDrag
        if up > 0, canTuck { kind = .tuck }
        else if up < 0, canRestore { kind = .restore }
        else if up < 0, state == .compact || state == .peek { kind = .stretch }
        else if tuckDrag != nil { kind = tuckDrag! }
        else { return false }
        if tuckDrag == nil {
            tuckResetTask?.cancel(); tuckResetTask = nil
            tracePreviewTask?.cancel(); tracePreviewTask = nil
            cancelMorph()
            hoverPeekTask?.cancel(); hoverPeekTask = nil
            idleExpandTask?.cancel(); idleExpandTask = nil
            switcherOpenTask?.cancel(); switcherOpenTask = nil
        }
        tuckDrag = kind
        let base = targetMetrics
        var m = base
        var progress: CGFloat = 0
        if kind == .tuck, up > 0 {
            // Eases towards (never past) the notch: the further, the stiffer.
            progress = 1 - 1 / (1 + up / 110)
            let idle = layout.idle
            m.height = base.height + (idle.height - base.height) * progress * 0.7
            m.width = base.width + (idle.width - base.width) * progress * 0.35
            m.bottomRadius = base.bottomRadius + (idle.bottomRadius - base.bottomRadius) * progress * 0.7
        } else if up < 0 {
            let reach: CGFloat = kind == .restore ? 16 : 6
            let pull = -up
            let s = pull * reach / (reach + pull * 0.55)
            m.height = base.height + s
            m.width = base.width + s * 1.4
            m.bottomRadius = base.bottomRadius + s * 0.3
        }
        withAnimation(.interactiveSpring(response: 0.16, dampingFraction: 0.9)) {
            shape = m
            tuckProgress = progress
        }
        // Fingers can leave the panel mid-swipe and their end never reaches
        // us: settle on our own if the drag goes quiet.
        tuckDragWatchdog?.cancel()
        tuckDragWatchdog = after(0.35) { [weak self] in self?.endTuckDrag(up: up, velocity: 0) }
        return true
    }

    /// Fingers lifted: commit (tuck away / bring back) if dragged far or
    /// flicked fast enough, else spring back from where the island is.
    /// `velocity` is points per second, positive upwards.
    func endTuckDrag(up: CGFloat, velocity: CGFloat) {
        guard let kind = tuckDrag else { return }
        tuckDragWatchdog?.cancel(); tuckDragWatchdog = nil
        tuckDrag = nil
        // Where the fingers were heading, not just where they stopped.
        let projected = up + velocity * 0.12
        let before = state
        if kind == .tuck, projected > 60, up > 8 {
            if state == .expanded { dismissExpanded() } else { dismissPeeked() }
        } else if kind == .restore, projected < -24, up < -4 {
            restoreMinimized()
        } else if kind == .stretch, projected < -40, up < -8 {
            expand()
        }
        if dismissing || state != before {
            // Committed: the content is on its way out (or a peek in);
            // drop the drag fade once that's done.
            tuckResetTask?.cancel()
            tuckResetTask = after(0.4) { [weak self] in self?.tuckProgress = 0 }
        } else {
            cancelMorph()
            withAnimation(Motion.wings) {
                shape = targetMetrics
                tuckProgress = 0
            }
        }
    }

    var isTuckDragging: Bool { tuckDrag != nil }

    /// Notch → compact wings, sides leading, as `go(to:)` grows.
    private func regrow() {
        cancelMorph()
        let target = targetMetrics
        withAnimation(Motion.wings) {
            shape.width = target.width
            shape.topRadius = target.topRadius
        }
        morphTasks.append(after(Motion.morphStagger) { [weak self] in
            withAnimation(Motion.wings) {
                self?.shape.height = target.height
                self?.shape.bottomRadius = target.bottomRadius
            }
        })
    }

    /// Hovering the closed island with several activities running opens
    /// the switcher straight away; resting there 1 s more expands fully
    /// (when Expand on Hover is on). Swiping to another activity restarts
    /// that second.
    /// `autoExpand` is false when the island has just collapsed under a
    /// resting pointer, so it doesn't bounce straight back open.
    private func armSwitcher(autoExpand: Bool = true) {
        guard pointerInside, isHovering, state == .compact, !switcherOpen, !dismissing,
              !peekBlockedUntilLeave, canPeek(primary) else { return }
        // Claude Code alone: resting on it opens the island on its tab (after
        // the same short hold, so a hover-and-swipe-up can still dismiss it).
        // With others running it shows in full, then peeks, like the rest.
        if primary?.id == .agent, ongoing.count <= 1 {
            hoverPeekTask?.cancel()
            hoverPeekTask = after(prefs.peekDelay) { [weak self] in
                guard let self else { return }
                self.hoverPeekTask = nil
                guard self.pointerInside, self.state == .compact, !self.dismissing,
                      self.primary?.id == .agent else { return }
                self.selectedTab = .agents
                self.expand()
            }
            return
        }
        if !bubbleVisible, let id = hoverPeekID(primary) {
            hoverPeekTask?.cancel()
            hoverPeekTask = after(prefs.peekDelay) { [weak self] in
                guard let self else { return }
                self.hoverPeekTask = nil
                guard self.pointerInside, self.state == .compact, !self.dismissing,
                      self.primary?.id == id else { return }
                self.peek(id, duration: 2)
                Haptics.tap()
            }
            return
        }
        setSwitcher(true)
        if switcherOpen, autoExpand { armSwitcherExpand() }
    }

    /// Fingers resting on the trackpad over the island: a swipe is likely,
    /// so nothing opens until they lift.
    private var fingersDown = false
    private var peekExpandTask: Task<Void, Never>?

    /// Two fingers touched the trackpad (or began a swipe) over the island.
    func fingersTouched() {
        guard pointerInside, state < .expanded, !fingersDown else { return }
        fingersDown = true
        hoverPeekTask?.cancel(); hoverPeekTask = nil
        switcherOpenTask?.cancel(); switcherOpenTask = nil
        peekExpandTask?.cancel(); peekExpandTask = nil
    }

    /// Fingers lifted: the rest before opening starts again.
    func fingersLifted() {
        guard fingersDown else { return }
        fingersDown = false
        guard pointerInside, !dismissing else { return }
        if switcherOpen { armSwitcherExpand() }
        else if state == .peek, ongoing.count > 1 { armPeekExpand() }
        else if state == .compact { armSwitcher() }
    }

    /// Resting on a peek while other activities run opens the island after
    /// the open delay, unless fingers are down for a swipe.
    private func armPeekExpand() {
        peekTask?.cancel()
        peekTask = nil
        peekExpandTask?.cancel()
        if peekFromBubble || askingPeek != nil { peekExpandTask = nil; return }
        guard prefs.expandOnHover, !fingersDown else { peekExpandTask = nil; return }
        peekExpandTask = after(prefs.openDelay) { [weak self] in
            guard let self else { return }
            self.peekExpandTask = nil
            guard self.pointerInside, self.state == .peek, !self.fingersDown,
                  !self.peekActionsHovered, !self.dismissing else { return }
            self.expand()
        }
    }

    private func armSwitcherExpand() {
        switcherOpenTask?.cancel()
        if bubbleVisible { armFullViewPeek(); return }
        guard prefs.expandOnHover, !fingersDown, !peekActionsHovered else { switcherOpenTask = nil; return }
        switcherOpenTask = after(prefs.openDelay) { [weak self] in
            guard let self else { return }
            self.switcherOpenTask = nil
            guard self.pointerInside, self.switcherOpen, self.state == .compact,
                  !self.peekActionsHovered else { return }
            if self.primary?.id == .agent { self.selectedTab = .agents }
            self.expand()
        }
    }

    /// With others running, hovering first shows the main activity in full
    /// (its right wing back, the side tiles pushed along); resting there for
    /// the Full View Duration then peeks at it.
    private func armFullViewPeek() {
        switcherOpenTask?.cancel()
        guard !fingersDown, !peekActionsHovered else { switcherOpenTask = nil; return }
        switcherOpenTask = after(prefs.fullViewDuration) { [weak self] in
            guard let self else { return }
            self.switcherOpenTask = nil
            guard self.pointerInside, self.switcherOpen, self.state == .compact, !self.dismissing,
                  !self.peekActionsHovered, let p = self.primary, self.canPeek(p) else { return }
            // The others finished meanwhile: carry on as if it were alone.
            guard self.bubbleVisible else { self.armSwitcherExpand(); return }
            self.peek(p.id, duration: 2)
            guard self.state == .peek else { return }
            Haptics.tap()
            if self.hoverPeekID(p) == nil, p.id != .drive {
                self.armPeekExpand()
            } else {
                // Charging and device peeks are held, never opened, by hovering.
                self.peekTask?.cancel()
                self.peekTask = nil
            }
        }
    }

    /// Closes the switcher once the pointer has left the island. The short
    /// grace absorbs a pointer skimming the edge, and it stays open while the
    /// pointer is on a side tile: closing would pull the tile from under it.
    private func closeSwitcherSoon() {
        guard switcherOpen, !pointerInside else { return }
        switcherCloseTask?.cancel()
        switcherCloseTask = after(0.15) { [weak self] in
            guard let self, !self.pointerInside, !self.bubbleHovered, !self.traceHovered else { return }
            self.setSwitcher(false)
        }
    }

    private func setSwitcher(_ open: Bool) {
        switcherOpenTask?.cancel()
        switcherOpenTask = nil
        switcherCloseTask?.cancel()
        guard open != switcherOpen else { return }
        if open, state != .compact || dismissing || !canPeek(primary) {
            islandLog.info("switcher skipped state=\(String(describing: self.state), privacy: .public) primary=\(String(describing: self.primary?.id), privacy: .public) ongoing=\(self.ongoing.map(\.id.rawValue).joined(separator: ","), privacy: .public)")
            return
        }
        islandLog.info("switcher \(open ? "open" : "close", privacy: .public) ongoing=\(self.ongoing.map(\.id.rawValue).joined(separator: ","), privacy: .public)")
        cancelMorph()
        withAnimation(Motion.wings) {
            switcherOpen = open
            shape = targetMetrics
        }
        if open { Haptics.tap() }
    }

    private static func tab(for activity: Activity) -> IslandTab? {
        switch activity.id {
        case .nowPlaying: .nowPlaying
        case .calendar: .calendar
        case .shelf: .shelf
        case .agent: .agents
        case .drive: .drives
        case .battery, .batteryWing, .device, .download: liveTab(for: activity.id)
        case .demoAlert, .hud, .unlock, .privacy: nil
        }
    }

    private static func liveTab(for id: ActivityID) -> IslandTab? {
        switch id {
        case .battery, .batteryWing: .battery
        case .device: .device
        case .download: .download
        default: nil
        }
    }

    private static func liveTab(for tab: IslandTab) -> Bool {
        tab == .battery || tab == .device || tab == .download
    }

    /// Called by the window manager on every relevant pointer move.
    func pointerMoved(inside: Bool) {
        guard !tuning else { return }
        guard inside != pointerInside else { return }
        pointerInside = inside

        if inside {
            collapseTask?.cancel()
            hoverTask?.cancel()
            hoverTask = after(prefs.hoverDelay) { [weak self] in
                guard let self else { return }
                withAnimation(Motion.small) { self.isHovering = true }
                self.retargetPeekForDots()
                if !self.screenLocked, self.state != .expanded { Haptics.tap() }
                if self.state == .idle {
                    self.cancelMorph()
                    withAnimation(Motion.wings) { self.shape = self.targetMetrics }
                }
                // The switcher first; then, after a rest, the peek (several
                // activities) or the open island (armSwitcher).
                if self.state == .compact, self.canPeek(self.primary) {
                    self.armSwitcher()
                } else if self.state == .peek,
                          [.battery, .device, .hud, .drive].contains(self.peekActivity) {
                    // Hovering a charging / device / volume / drive peek
                    // holds it (the volume one turns into a slider; a click
                    // on the drive one opens the Drives tab) instead of expanding.
                    self.peekTask?.cancel()
                    self.peekTask = nil
                } else if self.state == .peek, self.peekFromBubble || self.askingPeek != nil {
                    // Asking something, or peeked from a side tile: hold it; only a click opens.
                    self.peekTask?.cancel()
                    self.peekTask = nil
                } else if self.state == .peek, self.peekActionsHovered {
                    // Heading for the close cross or Join: hold the peek.
                    self.peekTask?.cancel()
                    self.peekTask = nil
                } else if self.state == .peek, self.ongoing.count > 1 {
                    // Others are running: a swipe may be coming to step
                    // to one of them, so hold the peek and only open after
                    // the same rest as the switcher.
                    self.armPeekExpand()
                } else if self.prefs.expandOnHover, self.state == .idle {
                    // Nothing going on: rest a second before opening.
                    self.idleExpandTask?.cancel()
                    self.idleExpandTask = self.after(self.prefs.openDelay) { [weak self] in
                        guard let self else { return }
                        self.idleExpandTask = nil
                        guard self.pointerInside, self.state == .idle, !self.dismissing else { return }
                        self.expand()
                    }
                } else if self.prefs.expandOnHover, self.state != .drop {
                    self.expand()
                }
            }
            switcherCloseTask?.cancel()
            if switcherOpen { armSwitcherExpand() }
        } else {
            peekBlockedUntilLeave = false
            hoverTask?.cancel()
            hoverPeekTask?.cancel()
            hoverPeekTask = nil
            idleExpandTask?.cancel()
            idleExpandTask = nil
            peekExpandTask?.cancel()
            peekExpandTask = nil
            switcherOpenTask?.cancel()
            switcherOpenTask = nil
            closeSwitcherSoon()
            if isHovering {
                withAnimation(Motion.expand) { isHovering = false }
                retargetPeekForDots()
                if state == .idle {
                    cancelMorph()
                    withAnimation(Motion.wings) { shape = targetMetrics }
                }
            }
            if !holds.isEmpty { return }
            if state == .expanded {
                // Leaving the open island closes it at once.
                collapseTask?.cancel()
                collapse()
            } else if state == .drop {
                collapseTask?.cancel()
                collapseTask = after(prefs.collapseDelay) { [weak self] in self?.collapse() }
            } else if state == .peek && (peekTask == nil || peekFollowsPointer) {
                // The peek was held by the pointer (or brought back by a
                // swipe down); let it go now.
                peekTask?.cancel()
                peekTask = nil
                collapseTask?.cancel()
                collapseTask = after(peekFollowsPointer ? 0.25 : askingPeek != nil ? 2 : 0.6) { [weak self] in self?.endPeek() }
            }
        }
    }

    func clickedOutside() {
        // Reading from the teleprompter: clicks in other apps (the call,
        // the slides) leave it open. Pause it to let the island close.
        if holds.contains(.prompter) { return }
        if state >= .drop { collapse() }
    }

    // MARK: Morph choreography

    private func playSquish() {
        guard !Motion.reduceMotion else { return }
        squishTask?.cancel()
        withAnimation(.spring(response: 0.16, dampingFraction: 0.7)) {
            squish = CGSize(width: 1.05, height: 0.95)
        }
        squishTask = after(0.11) { [weak self] in
            withAnimation(Motion.bouncy) { self?.squish = CGSize(width: 1, height: 1) }
        }
    }

    /// Growing: width first, then height once the sideways stretch is well
    /// under way (spreads out of the notch, then drops).
    /// Shrinking: content blurs out first, then height, then width.
    /// Every step is a spring retarget, so interrupting mid-way reverses
    /// smoothly from the current position and velocity.
    private func go(to target: IslandState) {
        // Wings with nothing in them are a fat blank notch. A close decided
        // a frame earlier (see the glass hand-off below) can land after its
        // activity ended, so settle on what's left now.
        let new: IslandState = target == .compact && primary == nil ? .idle : target
        // The mirror stays open for as long as it is being resized.
        if tuneKind == .mirrorSize, new != .expanded { return }
        guard new != state else {
            // Re-opened during the one-frame glass hand-off below.
            if pendingClose != nil {
                pendingClose?.cancel()
                pendingClose = nil
                holdGlassUntilSettled(delay: 0)
            }
            return
        }
        cancelMorph()
        pendingClose?.cancel()
        pendingClose = nil
        if new != .expanded { unlockedPanel = false }
        // Leaving the expanded island: the outgoing content is frozen as it
        // was and blurred, and live glass (or the camera) inside that blur
        // renders as a flat grey slab. Swap the glass for its stand-ins
        // first, and start the close on the next frame.
        if Self.glassy(state), glassReady || surfaceGlass || bodyGlass || tabGlass {
            if surfaceGlass { willDropSurfaceGlass?() }
            glassTask?.cancel()
            glassReady = false
            surfaceGlass = false
            bodyGlass = false
            tabGlass = false
            pendingClose = after(1.0 / 60) { [weak self] in
                guard let self else { return }
                self.pendingClose = nil
                // Whatever is showing by then: the activity may have ended.
                self.go(to: new < .peek ? self.restingState : new)
            }
            return
        }
        // The body glass is frame-sized, so it shrinks with the island
        // while the black eases back in over it (no hard cut to black).
        if Self.glassy(state) {
            glassTask?.cancel()
            glassReady = false
            surfaceGlass = false
            tabGlass = false
            withAnimation(Motion.glassOut) { bodyGlass = false }
        }
        let old = state
        if new != .peek { askingPeek = nil }
        if new != .compact {
            switcherOpenTask?.cancel()
            switcherOpenTask = nil
            switcherCloseTask?.cancel()
            switcherOpen = false
        }
        islandLog.info("state \(String(describing: old), privacy: .public) → \(String(describing: new), privacy: .public) primary=\(String(describing: self.primary?.id), privacy: .public) secondary=\(String(describing: self.secondary?.id), privacy: .public)")
        let target = metrics(for: new)
        let spring = max(new, old) >= .peek ? Motion.expand : Motion.wings

        if new > old {
            // The wider spring is quicker, so the sides lead.
            withAnimation(Motion.wings) {
                state = new
                shape.width = target.width
                shape.topRadius = target.topRadius
            }
            let stagger = new >= .peek ? Motion.openStagger : Motion.morphStagger
            morphTasks.append(after(stagger) { [weak self] in
                guard let self else { return }
                // Live, not captured: the tab may have changed meanwhile.
                let t = self.state == new ? self.targetMetrics : target
                withAnimation(spring) {
                    self.shape.height = t.height
                    self.shape.bottomRadius = t.bottomRadius
                }
            })
        } else {
            // Shrinking must not overshoot: an undershoot pulls the island
            // inside the hardware notch and its edge peeks out.
            let spring = Motion.collapse
            withAnimation(Motion.contentOut) { state = new }
            if new != .peek { peekActivity = nil }
            let lead = Motion.collapseLead
            morphTasks.append(after(lead) { [weak self] in
                withAnimation(spring) {
                    self?.shape.height = target.height
                    self?.shape.bottomRadius = target.bottomRadius
                }
            })
            morphTasks.append(after(lead + Motion.morphStagger) { [weak self] in
                withAnimation(spring) {
                    self?.shape.width = target.width
                    self?.shape.topRadius = target.topRadius
                }
            })
        }
        holdGlassUntilSettled(delay: Motion.openStagger + Motion.glassSettle)
        // Opening and peeking both grow out already glass (the panes are
        // frame-sized, so they ride the spring): a short peek like the
        // volume HUD was over before settled glass would have arrived.
        if Self.glassy(new) {
            withAnimation(.easeOut(duration: 0.25)) { bodyGlass = true }
        }
        if new == .expanded { tabGlass = true }
        if new == .compact { armSwitcher(autoExpand: false) }
    }

    private func cancelMorph() {
        morphTasks.forEach { $0.cancel() }
        morphTasks.removeAll()
    }

    @discardableResult
    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task { @MainActor in
            if seconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            work()
        }
    }
}
