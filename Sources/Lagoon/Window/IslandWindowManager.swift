import Carbon.HIToolbox
import AppKit
import SwiftUI

/// Owns the island panel: picks the screen, positions the panel on the notch,
/// keeps it there across display changes / sleep / Spaces, and routes the
/// pointer (hover, click-through, click-outside) to the controller.
@MainActor
final class IslandWindowManager {
    let controller: IslandController
    let modules: ModuleHub
    private let prefs = Preferences.shared
    private var panel: IslandPanel?
    private var eventMonitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var refreshTask: Task<Void, Never>?
    private var hotKey: HotKey?
    private var hotKeySink: Any?
    private var stateSink: Any?
    private var heightSink: Any?
    private var tuneSink: Any?
    private var mirrorTuneSink: Any?
    /// Lifts the island over the lock screen while the Mac is locked.
    private lazy var lockSpace = LockScreenSpace()
    /// Right-click on the island shows this (the menu bar icon's menu), so
    /// Settings stays reachable with the icon hidden.
    var contextMenu: (() -> NSMenu)?

    // Global drag detection.
    private let dragPasteboard = NSPasteboard(name: .drag)
    private var dragCountAtMouseDown = 0
    private var dragQualified = false
    private var releaseTimer: Timer?

    // Two-finger tab swipe: one switch per stretch of travel, so a long
    // swipe steps through several tabs; reversing switches back.
    private var swipeDX: CGFloat = 0
    private var swipeDY: CGFloat = 0
    private var swipeDone = false
    private var swipeLastStep = 0
    /// Locked once the fingers have moved a little: 1 vertical, 2 sideways.
    private var swipeAxis = 0
    /// Fingers' travel upwards this gesture (negative: down), and speed.
    private var swipeUp: CGFloat = 0
    private var swipeVelocity: CGFloat = 0
    private var swipeTime: TimeInterval = 0
    private var onTrace = false
    private var swipeScroller: NSScrollView?
    /// Where the island's sideways pull is measured from. After a tab
    /// switch it re-anchors, and pulling resumes only once the fingers have
    /// clearly moved on (not from leftover drift with the fingers at rest).
    private var pullAnchor: CGFloat = 0
    private var pullArmed = true
    private var pullStepTime: TimeInterval = 0
    private var swipeScrollerOrigin: CGPoint = .zero

    init() {
        let screen = Self.resolveScreen(preferred: Preferences.shared.displayID)
        let geometry = screen.map(NotchGeometry.detect(for:))
            ?? NotchGeometry(screenFrame: .zero, notchSize: NotchGeometry.fallbackNotchSize,
                             notchCenterX: 0, hasNotch: false, backingScale: 2, displayID: 0)
        controller = IslandController(geometry: geometry)
        modules = ModuleHub(controller: controller)
    }

    func start() {
        buildPanel()
        reposition()
        installEventMonitors()
        installObservers()
        modules.start()
        modules.drop.hostView = panel?.contentView
        modules.unlock.onLockChange = { [weak self] locked in
            guard let self, let panel = self.panel else { return }
            if locked {
                self.reposition()
                self.lockSpace?.hold(panel)
                self.startLockPointerPoll()
            } else {
                self.lockSpace?.release(panel)
                // The pointer may already rest on the notch: pick it up.
                self.pointerMoved()
            }
        }
        modules.shelfUI.wantsKeyboard = { [weak self] in self?.focusSearch() }
        modules.calendar.takeKeyboard = { [weak self] in self?.takeKeyboard() }
        modules.calendar.releaseKeyboard = { [weak self] in self?.relinquishKey() }
        modules.teleprompter.takeKeyboard = { [weak self] in self?.takeKeyboard() }
        modules.teleprompter.releaseKeyboard = { [weak self] in self?.relinquishKey() }
        // Clipboard history shortcut (⌃⌘V unless changed in Settings).
        hotKeySink = prefs.$clipboardHotKey.removeDuplicates().sink { [weak self] stored in
            MainActor.assumeIsolated { self?.registerHotKey(stored) }
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: Shortcut.recordingNotification, object: nil, queue: .main) { [weak self] note in
            let recording = note.object as? Bool ?? false
            MainActor.assumeIsolated {
                guard let self else { return }
                if recording { self.hotKey = nil } else { self.registerHotKey(self.prefs.clipboardHotKey) }
            }
        })
        heightSink = prefs.$islandHeight.dropFirst().removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.controller.applyIslandHeight() else { return }
                    self.reposition()
                }
            }
        }
        mirrorTuneSink = prefs.$tuningMirrorSize.removeDuplicates().sink { [weak self] on in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if on { self.controller.beginTuning(.mirrorSize) }
                    else if self.controller.tuneKind == .mirrorSize { self.controller.endTuning() }
                    self.pointerMoved()
                }
            }
        }
        tuneSink = prefs.$tuningIslandHeight.removeDuplicates().sink { [weak self] on in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if on { self.controller.beginTuning(.islandHeight) }
                    else if self.controller.tuneKind == .islandHeight { self.controller.endTuning() }
                    self.pointerMoved()
                }
            }
        }
        stateSink = controller.$state.removeDuplicates().sink { [weak self] state in
            MainActor.assumeIsolated {
                if state != .expanded { self?.relinquishKey() }
            }
        }
    }

    // MARK: Screen choice

    static func resolveScreen(preferred id: UInt32) -> NSScreen? {
        let screens = NSScreen.screens
        if id != 0, let match = screens.first(where: { $0.displayID == id }) { return match }
        return screens.first(where: \.hasNotch) ?? screens.first
    }

    func selectDisplay(_ id: UInt32) {
        prefs.displayID = id
        reposition()
    }

    // MARK: Panel

    private func buildPanel() {
        let size = controller.layout.canvasSize
        let panel = IslandPanel(contentRect: NSRect(origin: .zero, size: size))
        let root = IslandRootView(controller: controller, modules: modules)
        let host = IslandHostingView(rootView: root)
        host.dropHandler = modules.drop
        host.onDragMoved = { [weak self] in self?.pointerMoved() }
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        self.panel = panel
    }

    /// Re-detects the notch and pins the panel's top edge to the screen's top
    /// edge, centred on the notch. Safe to call any number of times.
    func reposition() {
        guard let panel else { return }
        guard let screen = Self.resolveScreen(preferred: prefs.displayID) else {
            panel.orderOut(nil)
            return
        }
        let geometry = NotchGeometry.detect(for: screen)
        controller.updateGeometry(geometry)

        let size = controller.layout.canvasSize
        // Align to the backing pixel grid so the shape edges stay crisp.
        let scale = geometry.backingScale
        let x = ((geometry.notchCenterX - size.width / 2) * scale).rounded() / scale
        let frame = NSRect(x: x, y: geometry.screenFrame.maxY - size.height,
                           width: size.width, height: size.height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        panel.orderFrontRegardless()
    }

    /// Display changes arrive in bursts; coalesce them.
    private func scheduleRefresh(after delay: Double = 0.25) {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.reposition()
        }
    }

    // MARK: Pointer

    private func installEventMonitors() {
        // Mouse-moved/-down monitors need no special permission (only key
        // events require Accessibility). The handler is cheap: one path test.
        let moveMask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: moveMask, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }) { eventMonitors.append(m) }

        if let m = NSEvent.addLocalMonitorForEvents(matching: moveMask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.pointerMoved() }
            return event
        }) { eventMonitors.append(m) }

        // Clicks in other apps: collapse an expanded island.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .leftMouseDown { self.noteMouseDown() }
                if !self.isPointerOnIsland() { self.controller.clickedOutside() }
            }
        }) { eventMonitors.append(m) }

        if let m = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.noteMouseDown() }
            return event
        }) { eventMonitors.append(m) }

        if let m = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown, handler: { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let panel = self.panel, event.window === panel, self.isPointerOnIsland(),
                      let view = panel.contentView else { return false }
                // Views with their own menu (Shelf cards) get the click instead.
                var hit = view.superview?.hitTest(event.locationInWindow)
                while let h = hit {
                    if h is OwnsContextMenu { return false }
                    hit = h.superview
                }
                guard let menu = self.contextMenu?() else { return false }
                NSMenu.popUpContextMenu(menu, with: event, for: view)
                return true
            }
            return handled ? nil : event
        }) { eventMonitors.append(m) }

        // Two-finger horizontal swipe on the expanded island switches tabs.
        if let m = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handleScroll(event) }
            return event
        }) { eventMonitors.append(m) }

        // Drags from other apps.
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.dragMoved() }
        }) { eventMonitors.append(m) }
    }

    // MARK: Tab swipe

    private func handleScroll(_ event: NSEvent) {
        if controller.tuning {
            guard event.momentumPhase.isEmpty, isPointerOnTuner() else { return }
            // Fingers moving down make the island deeper, either scroll direction.
            let down = event.isDirectionInvertedFromDevice ? event.scrollingDeltaY : -event.scrollingDeltaY
            controller.tuneScroll(fingersDown: event.hasPreciseScrollingDeltas ? down : down * 8)
            return
        }
        // Trackpad gestures only (not mouse wheels), ignoring momentum.
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return }
        // Fingers lifted: the island commits or springs back.
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            controller.fingersLifted()
            if controller.isTuckDragging { controller.endTuckDrag(up: swipeUp, velocity: swipeVelocity) }
            controller.releaseTabPull()
            return
        }
        guard let panel, event.window === panel,
              controller.state == .expanded || controller.switcherOpen
                || (controller.isPointerInside && (controller.state == .compact || controller.state == .peek))
                || (controller.isPointerInside && controller.state == .idle && controller.hasMinimized)
                || onTrace
        else { return }
        // Fingers down over the island: hold off opening it, a swipe is
        // likely (macOS sends mayBegin as soon as two fingers rest).
        if event.phase.contains(.mayBegin) || event.phase.contains(.began) { controller.fingersTouched() }
        let canStepTabs = controller.state == .expanded || controller.switcherOpen
            || (controller.state == .peek && controller.ongoing.count > 1)
            || (controller.state == .compact && controller.isPointerInside
                && controller.ongoing.count > 1 && controller.primary?.id != .nowPlaying)

        if event.phase.contains(.began) {
            swipeDX = 0; swipeDY = 0; swipeDone = false; swipeLastStep = 0
            swipeAxis = 0; swipeUp = 0; swipeVelocity = 0; swipeTime = event.timestamp
            pullAnchor = 0; pullArmed = true
            // A horizontally scrolling area under the fingers (the Shelf row)
            // gets the swipe first; tabs switch only if it didn't move.
            swipeScroller = horizontalScroller(at: event.locationInWindow, in: panel)
            swipeScrollerOrigin = swipeScroller?.contentView.bounds.origin ?? .zero
        }
        guard !swipeDone, event.phase.contains(.changed) || event.phase.contains(.began) else { return }

        swipeDX += event.scrollingDeltaX
        swipeDY += event.scrollingDeltaY
        // Deltas follow the natural-scrolling setting; flip them back to
        // finger direction (positive: fingers moving up).
        let up = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
        swipeUp += up
        let dt = max(event.timestamp - swipeTime, 1.0 / 240)
        swipeTime = event.timestamp
        swipeVelocity = swipeVelocity * 0.6 + (up / CGFloat(dt)) * 0.4

        if swipeAxis == 0, hypot(swipeDX, swipeDY) > 8 {
            swipeAxis = abs(swipeDY) > abs(swipeDX) * 1.2 ? 1 : 2
        }
        // Vertical: the island follows the fingers, up into the notch to
        // tuck the activity away, or down out of it to bring one back.
        // Open on one activity in full (the event view) it tucks too; other
        // tabs keep vertical swipes for scrolling.
        if swipeAxis == 1 {
            if controller.state == .expanded,
               !(controller.expandedFocus.map { $0.tab == controller.selectedTab } ?? false) { return }
            controller.trackTuckDrag(swipeUp)
            return
        }
        guard swipeAxis == 2 else { return }
        // Sideways across the music wings: skip tracks, one per swipe.
        if !canStepTabs, controller.state == .compact, controller.primary?.id == .nowPlaying {
            guard abs(swipeDX) > 60, abs(swipeDX) > abs(swipeDY) * 1.5 else { return }
            swipeDone = true
            Haptics.tap()
            if swipeDX < 0 { modules.nowPlaying.previous() } else { modules.nowPlaying.next() }
            return
        }
        // The first switch comes quickly; carrying on the same way needs a
        // longer stretch per extra tab, so a long swipe jumps several but a
        // normal one never skips by accident. A reversal counts from the turn.
        guard canStepTabs else { return }
        // The open island stretches after the fingers (unless the Shelf
        // row under them is the one scrolling). Deltas follow natural
        // scrolling; flip them to finger direction.
        let shelfScrolled = swipeScroller.map { $0.contentView.bounds.origin != swipeScrollerOrigin } ?? false
        if controller.state == .expanded {
            if shelfScrolled { controller.releaseTabPull() }
            else {
                var travel = swipeDX - pullAnchor
                if !pullArmed {
                    // The swipe's own slowing-down right after a switch
                    // doesn't count; only fresh movement does.
                    if event.timestamp - pullStepTime < 0.25 { pullAnchor = swipeDX }
                    else if abs(travel) > 10 { pullArmed = true; pullAnchor += travel > 0 ? 10 : -10 }
                    else if abs(event.scrollingDeltaX) < 0.5 { pullAnchor = swipeDX }   // at rest: follow the drift
                    travel = swipeDX - pullAnchor
                }
                if pullArmed { controller.trackTabPull(event.isDirectionInvertedFromDevice ? travel : -travel) }
            }
        }
        // Fingers left go back towards Mirror, right on towards the Shelf.
        let dir = swipeDX < 0 ? -1 : 1
        let threshold: CGFloat = swipeLastStep == dir ? 170 : 75
        guard abs(swipeDX) > threshold, abs(swipeDX) > abs(swipeDY) * 1.5 else { return }
        if let s = swipeScroller, s.contentView.bounds.origin != swipeScrollerOrigin {
            swipeDone = true   // the Shelf row scrolled: this gesture is its
            return
        }
        let step = dir
        swipeLastStep = step
        swipeDX = 0; swipeDY = 0
        pullAnchor = 0; pullArmed = false; pullStepTime = event.timestamp
        if controller.state == .expanded { controller.stepTab(by: step) } else { controller.stepActivity(by: step) }
    }

    private func horizontalScroller(at point: NSPoint, in window: NSWindow) -> NSScrollView? {
        guard let root = window.contentView,
              var view = root.hitTest(root.superview?.convert(point, from: nil) ?? point) else { return nil }
        while true {
            if let sv = view as? NSScrollView, let doc = sv.documentView,
               doc.frame.width > sv.contentView.bounds.width + 1 { return sv }
            guard let parent = view.superview else { return nil }
            view = parent
        }
    }

    // MARK: Drag detection

    /// The drag pasteboard's changeCount only moves when a real drag session
    /// starts (not on window moves or text selection), so a new count since
    /// mouse-down means "something is being dragged".
    private func noteMouseDown() {
        dragCountAtMouseDown = dragPasteboard.changeCount
        dragQualified = false
    }

    private func dragMoved() {
        guard prefs.shelfDropEnabled, let panel, panel.isVisible else { return }
        let drop = modules.drop
        guard !drop.internalDrag else { return }
        if !dragQualified {
            guard dragPasteboard.changeCount != dragCountAtMouseDown,
                  ShelfCapture.isAcceptable(dragPasteboard) else { return }
            dragQualified = true
        }
        let p = NSEvent.mouseLocation
        let g = controller.geometry
        let top = g.screenFrame.maxY
        let dx = abs(p.x - g.notchCenterX)
        let half = controller.layout.drop.width / 2
        let near = top - p.y < 110 && dx < half + 60
        let inArea = top - p.y < controller.layout.drop.height + 60 && dx < half + 100

        if near {
            drop.dragApproached(dragPasteboard)
            startReleasePolling()
        } else if drop.dragActive {
            inArea ? drop.dragCameBack() : drop.dragLeftArea()
        }
    }

    /// Mouse-up is delivered to the drag source, not to us; poll the button.
    private func startReleasePolling() {
        guard releaseTimer == nil else { return }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
                self.releaseTimer?.invalidate()
                self.releaseTimer = nil
                self.dragQualified = false
                self.modules.drop.mouseReleased()
                self.pointerMoved()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        releaseTimer = t
    }

    // MARK: Keyboard (Shelf search)

    func openClipboardHistory() {
        modules.shelfUI.filter = .clipboard
        modules.shelfUI.query = ""
        controller.showShelf()
        focusSearch()
    }

    /// Lets the panel take key status so the search field can be typed in.
    func focusSearch() {
        takeKeyboard()
        modules.shelfUI.requestFocus()
    }

    /// Lets the island accept typing (search, new event) and holds it open.
    func takeKeyboard() {
        guard let panel else { return }
        panel.allowsKey = true
        panel.ignoresMouseEvents = false
        panel.makeKeyAndOrderFront(nil)
        controller.setHold(.search, true)
    }

    func relinquishKey() {
        guard let panel, panel.allowsKey else { return }
        controller.setHold(.search, false)
        panel.allowsKey = false
        if panel.hasKeyboard {
            // Hand keyboard focus back to the app underneath.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    /// While tuning: the island, plus the adjuster card below it.
    private func isPointerOnTuner() -> Bool {
        guard let panel else { return false }
        let p = NSEvent.mouseLocation
        let local = CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
        let w = max(controller.shape.outerWidth, HeightTunerCard.width) + 40
        let h = controller.shape.height + HeightTunerCard.gap + HeightTunerCard.height + 20
        return CGRect(x: (panel.frame.width - w) / 2, y: -1, width: w, height: h).contains(local)
    }

    private func isPointerOnIsland() -> Bool {
        guard let panel else { return false }
        let expanded = controller.state >= .drop
        if controller.state == .expanded {
            // The glass tab pill under the island.
            let p = NSEvent.mouseLocation
            let local = CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
            var pill = controller.layout.tabBarRect(canvasWidth: panel.frame.width,
                                                    islandHeight: controller.expandedHeight)
            // As the level slider it grows a row for the device name.
            if controller.isActive(.hud) { pill.size.height += IslandTabBar.captionRow }
            if pill.insetBy(dx: -6, dy: -8).contains(local) { controller.releaseClickHold(); return true }
            // Between the island and the narrower pill: an invisible funnel,
            // so heading down from a corner of the island to a tab doesn't
            // count as leaving.
            let island = controller.trimmed(controller.targetMetrics)
            let top = island.height - 6, bottom = pill.maxY + 8
            if local.y >= top, local.y <= bottom {
                let t = (local.y - top) / max(1, bottom - top)
                let wide = island.width / 2 + 10, narrow = pill.width / 2 + 28
                let half = wide + (narrow - wide) * t
                if abs(local.x - panel.frame.width / 2) <= max(half, narrow) { return true }
            }
            // Clicked a tab and the island shrank: the old pill spot counts too.
            if let held = controller.clickHoldMetrics {
                let old = controller.layout.tabBarRect(canvasWidth: panel.frame.width, islandHeight: held.height)
                if old.union(pill).insetBy(dx: -6, dy: -8).contains(local) { return true }
            }
        }
        let onShape = HitTestMask.contains(
            NSEvent.mouseLocation,
            panelFrame: panel.frame,
            metrics: controller.trimmed(controller.targetMetrics),
            padding: expanded ? 4 : 10,
            bottomPadding: expanded ? 6 : 8,
            shift: controller.islandShift()
        )
        // A clicked tab shrank the island: the old area still counts until
        // the pointer is back on the island itself.
        guard let held = controller.clickHoldMetrics else { return onShape }
        if onShape || controller.state != .expanded {
            controller.releaseClickHold()
            return onShape
        }
        return HitTestMask.contains(NSEvent.mouseLocation, panelFrame: panel.frame,
                                    metrics: held, padding: 4, bottomPadding: 6)
    }

    private func isPointerOnBubble() -> Bool {
        guard let panel, controller.bubbleVisible else { return false }
        let p = NSEvent.mouseLocation
        let local = CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
        return controller.bubbleRect(canvasWidth: panel.frame.width).insetBy(dx: -4, dy: -4).contains(local)
    }

    private func isPointerOnTrace() -> Bool {
        guard let panel, controller.traceVisible else { return false }
        let p = NSEvent.mouseLocation
        let local = CGPoint(x: p.x - panel.frame.minX, y: panel.frame.maxY - p.y)
        return controller.traceRect(canvasWidth: panel.frame.width).insetBy(dx: -6, dy: -4).contains(local)
    }

    private func registerHotKey(_ stored: String) {
        hotKey = nil
        guard let shortcut = Shortcut(stored: stored) else {
            islandLog.info("hotkey none")
            return
        }
        hotKey = HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak self] in
            MainActor.assumeIsolated { self?.openClipboardHistory() }
        }
        islandLog.info("hotkey \(shortcut.label, privacy: .public) \(self.hotKey == nil ? "FAILED" : "registered", privacy: .public)")
    }

    /// Mouse monitors aren't fed while the lock screen owns the pointer, so
    /// poll the location (10 Hz, only while locked) to keep hover working.
    private var lockPoll: Timer?

    private func startLockPointerPoll() {
        lockPoll?.invalidate()
        lockPoll = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard self.modules.unlock.locked else {
                    self.lockPoll?.invalidate()
                    self.lockPoll = nil
                    self.pointerMoved()
                    return
                }
                self.pointerMoved()
            }
        }
    }

    private func pointerMoved() {
        guard let panel, panel.isVisible else { return }
        // Fast reject: only the top strip of the chosen screen matters.
        let p = NSEvent.mouseLocation
        let near = panel.frame.insetBy(dx: -2, dy: -2).contains(p)
        if controller.tuning {
            // Mid-drag the pointer may wander: keep taking events.
            let take = controller.tuneDragging || (near && isPointerOnTuner())
            if panel.ignoresMouseEvents == take { panel.ignoresMouseEvents = !take }
            return
        }
        let inside = near && isPointerOnIsland()
        // The music bubble beside Claude Code's wings: click opens it.
        let bubble = near && !inside && isPointerOnBubble()
        if bubble != controller.bubbleHovered { controller.setBubbleHovered(bubble) }
        // The tucked trace beside the notch: hover previews, click restores.
        let trace = near && !inside && !bubble && isPointerOnTrace()
        if trace != onTrace {
            onTrace = trace
            controller.setTracePreview(trace)
        }
        // While typing in the search field the panel keeps taking clicks.
        let takeEvents = inside || trace || bubble || panel.allowsKey
        if panel.ignoresMouseEvents == takeEvents { panel.ignoresMouseEvents = !takeEvents }
        controller.pointerMoved(inside: inside)
        controller.pointerTravelled(to: p)
    }

    // MARK: System notifications

    private func installObservers() {
        let nc = NotificationCenter.default
        let wnc = NSWorkspace.shared.notificationCenter

        observers.append(nc.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                        object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        })
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            observers.append(wnc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh(after: 0.4) }
            })
        }
        observers.append(wnc.addObserver(forName: NSWorkspace.willSleepNotification,
                                         object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.controller.collapse() }
        })
    }

    func stop() {
        releaseTimer?.invalidate()
        hotKey = nil
        modules.stop()
        eventMonitors.forEach(NSEvent.removeMonitor)
        eventMonitors.removeAll()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.removeAll()
        panel?.orderOut(nil)
    }
}
