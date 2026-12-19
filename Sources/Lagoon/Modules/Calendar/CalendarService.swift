import SwiftUI
import AppKit
import Combine
import EventKit

/// One event as the island shows it (a snapshot, so views never touch EventKit).
struct CalendarEvent: Identifiable, Equatable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let color: NSColor
    let calendarTitle: String
    let isHoliday: Bool
    let isBirthday: Bool
    let location: String?
    /// Zoom / Meet / Teams / Webex / FaceTime link found in the event.
    var meetingURL: URL? = nil
    var notes: String? = nil

    /// Started and not over yet.
    func isOngoing(at now: Date = .now) -> Bool { !isAllDay && start <= now && now < end }

    /// Where a meeting link lives in an event: its URL, location or notes.
    static func meetingLink(in texts: [String?]) -> URL? {
        let hosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com",
                     "webex.com", "facetime.apple.com", "whereby.com", "around.co", "chime.aws"]
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in texts.compactMap({ $0 }) where !text.isEmpty {
            let range = NSRange(text.startIndex..., in: text)
            for match in detector.matches(in: text, range: range) {
                guard let url = match.url, let host = url.host?.lowercased(),
                      hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { continue }
                return url
            }
        }
        return nil
    }

    var symbol: String {
        if isBirthday { return "gift.fill" }
        if isHoliday { return "star.fill" }
        return "calendar"
    }
}

enum CalendarAccess { case unknown, granted, denied }

/// Today's events, the month grid's selected day, and the "meeting soon"
/// heads-up. Event driven: EventKit's change notification, the system day
/// change, and one timer armed for the next heads-up. Access is only asked
/// for when the Calendar tab is opened, never at launch.
@MainActor
final class CalendarService: ObservableObject {
    @Published private(set) var access: CalendarAccess = .unknown
    /// The day the left column lists (today unless a grid day was tapped).
    @Published var selectedDay = Calendar.current.startOfDay(for: .now) {
        didSet { if selectedDay != oldValue { reloadSelected() } }
    }
    @Published private(set) var events: [CalendarEvent] = []
    /// The event the heads-up activity is about.
    @Published private(set) var upcoming: CalendarEvent?
    /// Every event whose heads-up is showing right now (overlapping
    /// meetings), soonest first. `upcoming` is one of them.
    @Published private(set) var concurrent: [CalendarEvent] = [] {
        didSet { controller.setCalendarStacked(concurrent.count > 1) }
    }
    var concurrentIndex: Int { concurrent.firstIndex { $0.id == upcoming?.id && $0.start == upcoming?.start } ?? 0 }
    /// The event the user stepped to in the peek; held until it ends.
    private var chosenKey: String?
    /// The Calendar tab shows the heads-up event in full (set when the
    /// island is opened from that event) instead of the day and month.
    /// The island is open on the current event rather than the day and month.
    @Published var eventFocus = false {
        didSet { controller.expandedFocus = eventFocus ? (tab: .calendar, id: .calendar) : nil }
    }
    /// The Calendar tab is showing the new-event form.
    @Published private(set) var composing = false
    /// Bumped to focus the new-event title field.
    @Published private(set) var focusToken = 0
    /// Set by the window manager: lets the island take / give back the keyboard.
    var takeKeyboard: (() -> Void)?
    var releaseKeyboard: (() -> Void)?

    private let store = EKEventStore()
    private let controller: IslandController
    private let prefs = Preferences.shared
    private var observers: [NSObjectProtocol] = []
    private var wakeObserver: NSObjectProtocol?
    private var headsUpTimer: Timer?
    private var peeked: Set<String> = []
    /// Heads-ups the user cleared; they stay gone until the event is over.
    private var dismissed: Set<String> = []
    /// Events already brought back out at their start.
    private var startSurfaced: Set<String> = []
    private var started = false

    /// Heads-up shows this long before an event starts (Settings)…
    private var leadTime: TimeInterval { TimeInterval(prefs.meetingLeadMinutes * 60) }
    /// …and stays this long after it began.
    static let trailTime: TimeInterval = 5 * 60

    init(controller: IslandController) {
        self.controller = controller
        // Opened from the event's activity or peek: show that event.
        controller.expandObservers.append { [weak self] source in
            guard let self else { return }
            self.eventFocus = source == .calendar && self.upcoming != nil
        }
    }

    private static var status: EKAuthorizationStatus { EKEventStore.authorizationStatus(for: .event) }

    func start() {
        guard !started else { return }
        started = true
        updateAccess()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        observers.append(nc.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.selectedDay = Calendar.current.startOfDay(for: .now)
                self.peeked.removeAll()
                self.reload()
            }
        })
        // Waking from sleep skips timers that should have fired meanwhile.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        reload()
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        headsUpTimer?.invalidate()
        headsUpTimer = nil
        started = false
        upcoming = nil
        controller.remove(.calendar)
    }

    /// Called when the Calendar tab appears: the moment the user wants it.
    func requestAccessIfNeeded() {
        guard Self.status == .notDetermined else { updateAccess(); return }
        store.requestFullAccessToEvents { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.store.reset()
                    self.updateAccess()
                    self.reload()
                }
            }
        }
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Opens the event (or just the day) in Calendar.
    func open(_ event: CalendarEvent?) {
        if let event, let id = event.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
           let url = URL(string: "ical://ekevent/\(id)?method=show&options=more"),
           NSWorkspace.shared.open(url) {
            return
        }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: app, configuration: .init())
        }
    }

    // MARK: New event

    /// The new-event form's fields. Held here (not in view state) so they
    /// reset reliably each time the form opens.
    @Published var draft = NewEventDraft()

    func beginComposing() {
        guard access == .granted else { return }
        if !composing {
            var d = NewEventDraft()
            d.start = defaultStartMinute()
            d.end = (d.start + 60) % NewEventDraft.day
            d.calendarID = targetCalendar?.calendarIdentifier
            draft = d
            composing = true
        }
        takeKeyboard?()
        focusToken += 1
    }

    /// Hands the panel the keyboard without moving focus (a click on a field).
    func focusForTyping() { takeKeyboard?() }

    func endComposing() {
        guard composing else { return }
        composing = false
        releaseKeyboard?()
    }

    /// Moves the start, keeping the event's length.
    func setDraftStart(_ minute: Int) {
        let length = draft.length
        draft.start = NewEventDraft.wrap(minute)
        draft.end = NewEventDraft.wrap(draft.start + length)
    }

    func setDraftEnd(_ minute: Int) {
        let m = NewEventDraft.wrap(minute)
        guard m != draft.start else { return }
        draft.end = m
    }

    /// Calendars a new event can go in.
    var writableCalendars: [CalendarChoice] {
        store.calendars(for: .event)
            .filter(\.allowsContentModifications)
            .sorted { ($0.source.title, $0.title) < ($1.source.title, $1.title) }
            .map { CalendarChoice(id: $0.calendarIdentifier, title: $0.title, color: Color(nsColor: $0.color)) }
    }

    /// Where a new event lands unless another calendar is picked: the user's
    /// default calendar, else the first writable one.
    private var targetCalendar: EKCalendar? {
        if let c = store.defaultCalendarForNewEvents, c.allowsContentModifications { return c }
        return store.calendars(for: .event).first { $0.allowsContentModifications }
    }

    /// Saves the draft on the selected day; on failure the reason goes in `draft.error`.
    func saveDraft() {
        guard access == .granted else { draft.error = "Calendar access is turned off"; return }
        let picked = draft.calendarID.flatMap { store.calendar(withIdentifier: $0) }
        guard let calendar = (picked?.allowsContentModifications == true ? picked : nil) ?? targetCalendar else {
            draft.error = "No calendar available"; return
        }
        let cal = Calendar.current
        let day = cal.startOfDay(for: selectedDay)
        let e = EKEvent(eventStore: store)
        e.calendar = calendar
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        e.title = title.isEmpty ? "New Event" : title
        let location = draft.location.trimmingCharacters(in: .whitespacesAndNewlines)
        if !location.isEmpty { e.location = location }
        if draft.allDay {
            e.isAllDay = true
            e.startDate = day
            e.endDate = cal.date(byAdding: .day, value: 1, to: day) ?? day
        } else {
            let start = cal.date(byAdding: .minute, value: draft.start, to: day) ?? day
            e.startDate = start
            e.endDate = start.addingTimeInterval(TimeInterval(draft.length * 60))
        }
        do {
            try store.save(e, span: .thisEvent, commit: true)
        } catch {
            draft.error = "Couldn't save: \(error.localizedDescription)"
            return
        }
        reload()
        endComposing()
    }

    /// A sensible start: the next half hour today, 9:00 on other days.
    private func defaultStartMinute() -> Int {
        let cal = Calendar.current
        let now = Date()
        guard cal.isDate(selectedDay, inSameDayAs: now) else { return 9 * 60 }
        let m = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        return NewEventDraft.wrap((m / 30 + 1) * 30)
    }

    /// Re-reads events and re-arms the heads-up (e.g. after a pref change).
    func refresh() { if started { reload() } }

    func selectToday() { selectedDay = Calendar.current.startOfDay(for: .now) }

    private func updateAccess() {
        switch Self.status {
        case .fullAccess, .authorized: access = .granted
        case .notDetermined: access = .unknown
        default: access = .denied
        }
    }

    // MARK: Loading

    private func reload() {
        updateAccess()
        reloadSelected()
        scheduleHeadsUp()
    }

    private func reloadSelected() {
        guard access == .granted else {
            events = []
            return
        }
        let cal = Calendar.current
        let day = cal.startOfDay(for: selectedDay)
        guard let next = cal.date(byAdding: .day, value: 1, to: day) else { return }
        events = fetch(from: day, to: next)
    }

    private func fetch(from: Date, to: Date) -> [CalendarEvent] {
        let pred = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: pred)
            .filter { e in
                // Hide events the user declined.
                !(e.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } ?? false)
            }
            .sorted { a, b in
                if a.isAllDay != b.isAllDay { return a.isAllDay }
                return a.startDate < b.startDate
            }
            .map(Self.snapshot)
    }

    private static func snapshot(_ e: EKEvent) -> CalendarEvent {
        let cal = e.calendar
        let title = cal?.title.lowercased() ?? ""
        return CalendarEvent(
            id: e.calendarItemExternalIdentifier ?? e.eventIdentifier ?? UUID().uuidString,
            title: (e.title?.isEmpty == false ? e.title : nil) ?? "Untitled",
            start: e.startDate, end: e.endDate, isAllDay: e.isAllDay,
            color: cal.map { NSColor(cgColor: $0.cgColor) ?? .systemRed } ?? .systemRed,
            calendarTitle: cal?.title ?? "",
            isHoliday: title.contains("holiday") || title.contains("feiertag"),
            isBirthday: cal?.type == .birthday,
            location: e.location,
            meetingURL: CalendarEvent.meetingLink(in: [e.url?.absoluteString, e.location, e.notes]),
            notes: e.notes?.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Heads-up

    /// Finds today's next timed event and arms one timer for the moment its
    /// heads-up should start or end. No polling.
    private func scheduleHeadsUp() {
        headsUpTimer?.invalidate()
        headsUpTimer = nil
        guard access == .granted, prefs.calendarHeadsUp else {
            setUpcoming(nil)
            return
        }
        let now = Date()
        guard let end = Calendar.current.date(byAdding: .hour, value: 30, to: now) else { return }
        // The heads-up runs from the lead time before an event until it
        // ends (at least the trail time after it starts).
        let hideAt = { (e: CalendarEvent) in max(e.end, e.start.addingTimeInterval(Self.trailTime)) }
        let showAt = { (e: CalendarEvent) in e.start.addingTimeInterval(-self.leadTime) }
        let candidates = fetch(from: now.addingTimeInterval(-Self.trailTime), to: end)
            .filter { !$0.isAllDay && hideAt($0) > now && !dismissed.contains(Self.dismissKey($0)) }
        // Of the events showing now, the one that starts last: a meeting
        // about to begin takes over from a long one already running.
        let open = candidates.filter { showAt($0) <= now }.sorted { $0.start < $1.start }
        concurrent = open
        let chosen = open.first { Self.dismissKey($0) == chosenKey }
        if chosen == nil { chosenKey = nil }
        let showing = chosen ?? open.max { $0.start < $1.start }
        let later = candidates.filter { showAt($0) > now }.map(showAt).min()
        guard showing != nil || later != nil else {
            setUpcoming(nil)
            return
        }
        setUpcoming(showing)
        // Also wake as the shown event begins, so a tucked heads-up can
        // come back out for the start.
        let startsAt = showing.map(\.start).flatMap { $0 > now ? $0 : nil }
        let fireAt = [showing.map(hideAt), later, startsAt].compactMap { $0 }.min() ?? now.addingTimeInterval(60)
        let t = Timer(fire: fireAt.addingTimeInterval(0.5), interval: 0, repeats: false) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.scheduleHeadsUp() } }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        headsUpTimer = t
    }

    /// One occurrence of an event (repeats share an id).
    private static func dismissKey(_ e: CalendarEvent) -> String {
        "\(e.id)@\(e.start.timeIntervalSinceReferenceDate)"
    }

    /// Clears the current heads-up (the event itself is untouched). With
    /// others at the same time, the next one takes its place.
    func dismissHeadsUp() {
        guard let e = upcoming else { return }
        let key = Self.dismissKey(e)
        dismissed.insert(key)
        if chosenKey == key { chosenKey = nil }
        if e.id.hasPrefix("demo-") {
            concurrent.removeAll { Self.dismissKey($0) == key }
            if let next = concurrent.last { peeked.insert(next.id); setUpcoming(next) } else { setUpcoming(nil) }
        } else {
            // The next one is already in view: don't peek it again.
            concurrent.forEach { peeked.insert($0.id) }
            scheduleHeadsUp()
        }
    }

    /// The peek's "1/2" button: shows the next event at the same time.
    func showNextConcurrent() {
        guard concurrent.count > 1 else { return }
        show(concurrent[(concurrentIndex + 1) % concurrent.count])
    }

    /// Picks one of the events happening at the same time to show.
    func show(_ event: CalendarEvent) {
        guard concurrent.contains(event), event != upcoming else { return }
        Haptics.tap()
        chosenKey = Self.dismissKey(event)
        peeked.insert(event.id)
        withAnimation(Motion.small) { upcoming = event }
    }

    private func setUpcoming(_ event: CalendarEvent?) {
        upcoming = event
        guard let event else {
            concurrent = []
            controller.remove(.calendar)
            return
        }
        islandLog.info("calendar heads-up \(event.id.hasPrefix("demo-") ? "demo" : "event", privacy: .public)")
        controller.register(Activity(id: .calendar, priority: .calendar, wideWings: true))
        let key = Self.dismissKey(event)
        if !peeked.contains(event.id) {
            peeked.insert(event.id)
            // A new heads-up comes out even if the last one was tucked away.
            controller.surface(.calendar)
            controller.peek(.calendar, duration: 4)
        } else if event.start <= Date(), event.start > Date().addingTimeInterval(-60),
                  !startSurfaced.contains(key) {
            // Tucked away earlier: it comes back as the event begins.
            startSurfaced.insert(key)
            controller.surface(.calendar)
            controller.peek(.calendar, duration: 4)
        }
    }

    /// Debug menu: fake an event starting in a few minutes.
    func simulateHeadsUp() {
        let start = Date().addingTimeInterval(4 * 60 + 2)
        let fake = CalendarEvent(id: "demo-\(UUID().uuidString)", title: "Design Review", start: start,
                                 end: start.addingTimeInterval(1800), isAllDay: false, color: .systemOrange,
                                 calendarTitle: "Work", isHoliday: false, isBirthday: false, location: "Room 4",
                                 meetingURL: URL(string: "https://meet.google.com/abc-defg-hij"),
                                 notes: "Walk through the new island tab bar and the event view.")
        // A second one simulated while the first is showing: they overlap.
        if let current = upcoming, current.id.hasPrefix("demo-") {
            concurrent = (concurrent.isEmpty ? [current] : concurrent) + [fake]
        } else {
            concurrent = [fake]
        }
        setUpcoming(fake)
        DispatchQueue.main.asyncAfter(deadline: .now() + 180) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.upcoming?.id == fake.id else { return }
                self.scheduleHeadsUp()
            }
        }
    }
}

/// The new-event form. Times are minutes from midnight on the selected day;
/// an end at or before the start runs past midnight.
struct NewEventDraft: Equatable {
    static let day = 24 * 60
    var title = ""
    var location = ""
    var start = 9 * 60
    var end = 10 * 60
    var allDay = false
    var calendarID: String?
    var error: String?

    /// Minutes from start to end (overnight wraps).
    var length: Int {
        let d = NewEventDraft.wrap(end - start)
        return d == 0 ? NewEventDraft.day : d
    }

    var overnight: Bool { end <= start }

    static func wrap(_ m: Int) -> Int { ((m % day) + day) % day }
}

struct CalendarChoice: Identifiable, Hashable {
    let id: String
    let title: String
    let color: Color
}
