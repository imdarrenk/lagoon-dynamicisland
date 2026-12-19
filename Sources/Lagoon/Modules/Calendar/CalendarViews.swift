import AppKit
import SwiftUI

extension CalendarEvent {
    /// Calendar colour for icons. Everything sits on black, so a very
    /// dark calendar colour (black, navy, deep brown) is lifted towards
    /// white until it reads, keeping a hint of its hue.
    var tint: Color { Color(nsColor: legible) }
    /// Lighter version for text on the dark tinted pill, so it stays legible.
    var textTint: Color {
        Color(nsColor: legible.blended(withFraction: 0.3, of: .white) ?? legible)
    }

    private var legible: NSColor {
        let c = color.usingColorSpace(.sRGB) ?? color
        let luma = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
        let floor = 0.45
        guard luma < floor else { return c }
        return c.blended(withFraction: (floor - luma) / (1 - luma), of: .white) ?? c
    }

    var timeText: String {
        isAllDay ? "All day" : start.formatted(date: .omitted, time: .shortened)
    }
}

private let calendarRed = Color(red: 1, green: 0.27, blue: 0.23)

/// The Calendar tab: the selected day and its events on the left, the month
/// grid on the right.
struct CalendarTabView: View {
    @ObservedObject var service: CalendarService

    var body: some View {
        ZStack(alignment: .topLeading) {
            if service.eventFocus, let e = service.upcoming {
                ZStack(alignment: .topLeading) {
                    // Several at once: all of them, stacked.
                    if service.concurrent.count > 1 {
                        ConcurrentEventStack(service: service)
                            .transition(.opacity)
                    } else {
                        EventDetailView(event: e, service: service)
                            .id(e.id)
                            .transition(.opacity)
                    }
                }
                .animation(Motion.small, value: e.id)
                .animation(Motion.small, value: service.concurrent.count > 1)
                .transition(.opacity.combined(with: .offset(y: 6)))
            } else {
                overview
                    .transition(.opacity.combined(with: .offset(y: -6)))
            }
        }
        .animation(Motion.small, value: service.eventFocus && service.upcoming != nil)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { service.requestAccessIfNeeded() }
        .onDisappear { service.endComposing() }
    }

    private var overview: some View {
        HStack(alignment: .top, spacing: 18) {
            ZStack(alignment: .topLeading) {
                if service.composing {
                    NewEventForm(service: service)
                        .transition(.opacity.combined(with: .offset(y: 6)))
                } else {
                    DayColumn(service: service)
                        .transition(.opacity.combined(with: .offset(y: -6)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            MonthGrid(service: service)
        }
        .animation(Motion.small, value: service.composing)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// Events happening at the same time, stacked one above the other under a
/// count, each with its time and how far along it is.
private struct ConcurrentEventStack: View {
    @ObservedObject var service: CalendarService

    var body: some View {
        let all = service.concurrent
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "square.stack")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("\(all.count) events running concurrently")
                    .font(.system(size: 11, weight: .semibold))
                    .contentTransition(.numericText())
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button { service.eventFocus = false } label: {
                    Label("All Events", systemImage: "calendar")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background { GlassCapsule(tint: .white.opacity(0.1), rim: 0.3) }
                        .contentShape(Capsule())
                }
                .buttonStyle(IslandButtonStyle())
                .help("Show the day and month")
            }
            .foregroundStyle(.white.opacity(0.55))
            ScrollView(.vertical) {
                VStack(spacing: 6) {
                    ForEach(all, id: \.id) { e in
                        ConcurrentEventCard(event: e, service: service)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                    }
                }
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
        }
        .animation(Motion.small, value: all.map(\.id))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One of several events at once: name and status, then time and progress.
/// A click opens it in Calendar.
private struct ConcurrentEventCard: View {
    let event: CalendarEvent
    @ObservedObject var service: CalendarService

    var body: some View {
        let e = event
        HStack(spacing: 10) {
            Capsule().fill(e.tint).frame(width: 3)
                .padding(.vertical, 2)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(e.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    EventStatus(event: e, style: .phase, size: 10.5)
                        .foregroundStyle(e.textTint)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(Capsule().fill(e.tint.opacity(0.22)))
                        .fixedSize()
                }
                HStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                    Text("\(e.start.formatted(date: .omitted, time: .shortened)) – \(e.end.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.8))
                        .fixedSize()
                    EventProgress(event: e)
                }
            }
            if let url = e.meetingURL {
                Button {
                    Haptics.tap()
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "video.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.green.opacity(0.85)))
                        .contentShape(Circle())
                }
                .buttonStyle(IslandButtonStyle())
                .help("Join on \(url.host ?? "the web")")
                .accessibilityLabel("Join \(e.title)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(.white.opacity(0.07)))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { service.open(e) }
        .help("Open in Calendar")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// How far through an event we are, and how long is left. Ticks once a
/// minute; before it starts, just its length.
private struct EventProgress: View {
    let event: CalendarEvent

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let now = ctx.date
            let total = max(event.end.timeIntervalSince(event.start), 1)
            let done = min(max(now.timeIntervalSince(event.start) / total, 0), 1)
            HStack(spacing: 8) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.14))
                        Capsule().fill(event.tint).frame(width: max(4, geo.size.width * done))
                    }
                }
                .frame(height: 4)
                Text(now < event.start ? Self.span(total) : "\(Self.span(event.end.timeIntervalSince(now))) left")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize()
            }
        }
    }

    static func span(_ t: TimeInterval) -> String {
        let m = max(Int((t / 60).rounded(.up)), 0)
        return m < 60 ? "\(m) min" : m % 60 == 0 ? "\(m / 60) hr" : "\(m / 60) hr \(m % 60) min"
    }
}

/// One event in full, shown when the island is opened from its heads-up:
/// name, time with how far along it is, place, notes, and Join.
private struct EventDetailView: View {
    let event: CalendarEvent
    @ObservedObject var service: CalendarService

    var body: some View {
        let e = event
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle().fill(e.tint).frame(width: 7, height: 7)
                Text(e.calendarTitle.isEmpty ? "Event" : e.calendarTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                Spacer(minLength: 8)
                status
            }
            Text(e.title)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.top, 5)
            HStack(spacing: 10) {
                row("clock", "\(e.start.formatted(date: .omitted, time: .shortened)) – \(e.end.formatted(date: .omitted, time: .shortened))")
                    .fixedSize()
                EventProgress(event: e)
            }
            .padding(.top, 5)
            if let place {
                Button { openInMaps(place) } label: { row("mappin.and.ellipse", place) }
                    .buttonStyle(IslandButtonStyle())
                    .help("Show in Maps")
                    .padding(.top, 3)
            }
            if let notes = e.notes, !notes.isEmpty {
                row("text.alignleft", notes.replacingOccurrences(of: "\n", with: " "))
                    .padding(.top, 3)
            }
            Spacer(minLength: 6)
            HStack(spacing: 8) {
                Button { service.eventFocus = false } label: {
                    Label("All Events", systemImage: "calendar")
                        .modifier(PillLabel())
                }
                .buttonStyle(IslandButtonStyle())
                .help("Show the day and month")
                Button { service.open(e) } label: {
                    Label("Open in Calendar", systemImage: "arrow.up.forward.app")
                        .modifier(PillLabel())
                }
                .buttonStyle(IslandButtonStyle())
                Spacer(minLength: 0)
                if let url = e.meetingURL {
                    Button {
                        Haptics.tap()
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("Join", systemImage: "video.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 26)
                            .background(Capsule().fill(Color.green.opacity(0.85)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(IslandButtonStyle())
                    .help("Join on \(url.host ?? "the web")")
                    .accessibilityLabel("Join meeting")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// A bare meeting link as the location is what Join is for.
    private var place: String? {
        guard let l = event.location?.trimmingCharacters(in: .whitespacesAndNewlines), !l.isEmpty,
              !(event.meetingURL != nil && l.contains("://")) else { return nil }
        return l
    }

    /// "Now" or the countdown, in the event's colour.
    private var status: some View {
        EventStatus(event: event, style: .phase, size: 11)
            .foregroundStyle(event.textTint)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule().fill(event.tint.opacity(0.22)))
            .fixedSize()
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
                .frame(width: 14)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.8))
                .lineLimit(1)
        }
    }

    private func openInMaps(_ place: String) {
        var c = URLComponents(string: "maps://")
        c?.queryItems = [URLQueryItem(name: "q", value: place)]
        if let url = c?.url { NSWorkspace.shared.open(url) }
    }
}

private struct PillLabel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background { GlassCapsule(tint: .white.opacity(0.1), rim: 0.3) }
            .contentShape(Capsule())
    }
}

private struct DayColumn: View {
    @ObservedObject var service: CalendarService

    var body: some View {
        let day = service.selectedDay
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(calendarRed)
                Spacer(minLength: 4)
                if service.access == .granted {
                    Button { service.beginComposing() } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background { GlassCircle() }
                            .contentShape(Circle())
                    }
                    .buttonStyle(IslandButtonStyle())
                    .help("Add an Event on This Day")
                    .accessibilityLabel("New event")
                }
                if service.upcoming != nil {
                    // Clears the heads-up showing in the closed island.
                    Button { service.dismissHeadsUp() } label: {
                        Label("Clear", systemImage: "bell.slash.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 8)
                            .frame(height: 20)
                            .background { GlassCapsule(tint: .white.opacity(0.14), rim: 0.3) }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(IslandButtonStyle())
                    .help("Clear Heads-Up")
                    .accessibilityLabel("Clear event heads-up")
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .animation(Motion.small, value: service.upcoming != nil)
            Text(day.formatted(.dateTime.day()))
                .font(.system(size: 34, weight: .light).monospacedDigit())
                .tracking(-0.8)
                .foregroundStyle(.white)
                .contentTransition(.numericText())
                .padding(.top, -3)
            content
                .padding(.top, 4)
        }
        .animation(Motion.small, value: day)
    }

    @ViewBuilder
    private var content: some View {
        switch service.access {
        case .unknown:
            note("Allow access to see your events", button: "Allow Access") { service.requestAccessIfNeeded() }
        case .denied:
            note("Calendar access is turned off", button: "Open System Settings") { service.openPrivacySettings() }
        case .granted:
            if service.events.isEmpty {
                Text(Calendar.current.isDateInToday(service.selectedDay) ? "Your Day Is Clear" : "No Events")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.4))
                    .padding(.top, 2)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(service.events) { event in
                            EventPill(event: event) { service.open(event) }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }

    private func note(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.45))
            Button(action: action) {
                Text(button)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .frame(height: 20)
                    .background { GlassCapsule(tint: .white.opacity(0.14), rim: 0.3) }
            }
            .buttonStyle(IslandButtonStyle())
        }
        .padding(.top, 2)
    }
}

/// Quick new event on the selected day (pick another day in the grid):
/// title, location, start and end or all day, and which calendar.
/// Return adds, Escape cancels.
private struct NewEventForm: View {
    @ObservedObject var service: CalendarService

    var body: some View {
        let d = service.draft
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("New Event")
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(calendarRed)
                Text(service.selectedDay.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 4)
                if let message = d.error {
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(calendarRed)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            IslandTextField(text: $service.draft.title, placeholder: "Title",
                            focusToken: service.focusToken,
                            onSubmit: add, onCancel: { service.endComposing() },
                            onMouseDown: { service.focusForTyping() })
                .glassField()

            IslandTextField(text: $service.draft.location, placeholder: "Location",
                            focusToken: 0, autofocus: false,
                            onSubmit: add, onCancel: { service.endComposing() },
                            onMouseDown: { service.focusForTyping() })
                .glassField()

            HStack(spacing: 5) {
                if d.allDay {
                    Text("All day")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .transition(.opacity)
                } else {
                    TimeField(minute: d.start, label: "Start") { service.setDraftStart($0) }
                    Text("–").font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
                    TimeField(minute: d.end, label: "End") { service.setDraftEnd($0) }
                    if d.overnight {
                        Text("+1")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.5))
                            .help("Ends the next day")
                    }
                }
                Spacer(minLength: 4)
                chip("All day", symbol: d.allDay ? "checkmark" : nil, on: d.allDay) {
                    service.draft.allDay.toggle()
                }
            }
            .frame(height: 22)

            HStack(spacing: 6) {
                CalendarMenu(service: service)
                Spacer(minLength: 4)
                Button { service.endComposing() } label: {
                    Text("Cancel")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background { GlassCapsule(tint: .white.opacity(0.1), rim: 0.3) }
                        .contentShape(Capsule())
                }
                .buttonStyle(IslandButtonStyle())
                Button(action: add) {
                    Text("Add")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 24)
                        .background { GlassCapsule(tint: calendarRed, rim: 0.3) }
                        .contentShape(Capsule())
                }
                .buttonStyle(IslandButtonStyle())
            }
        }
        .animation(Motion.small, value: d.allDay)
        .animation(Motion.small, value: d.error)
    }

    private func add() {
        service.saveDraft()
        if !service.composing { Haptics.tap() }
    }

    private func chip(_ label: String, symbol: String? = nil, on: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let symbol { Image(systemName: symbol).font(.system(size: 8.5, weight: .bold)) }
                Text(label).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.white.opacity(on ? 1 : 0.6))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background { GlassCapsule(tint: .white.opacity(on ? 0.2 : 0.08), rim: 0.3) }
            .contentShape(Capsule())
        }
        .buttonStyle(IslandButtonStyle())
    }
}

/// A time of day: − / + nudge by 15 minutes, a click on the time lists
/// every half hour.
private struct TimeField: View {
    let minute: Int
    let label: String
    let set: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            nudge(up: false)
            Menu {
                ForEach(0..<48, id: \.self) { i in
                    Button(Self.format(i * 30)) { set(i * 30) }
                }
            } label: {
                Text(Self.format(minute))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .padding(.horizontal, 2)
                    .frame(height: 22)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("\(label) time")
            nudge(up: true)
        }
        .background { GlassCapsule(tint: .white.opacity(0.1), rim: 0.3) }
        .animation(Motion.small, value: minute)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label) \(Self.format(minute))")
    }

    private func nudge(up: Bool) -> some View {
        Button {
            // Lands on the quarter-hour grid, so 15:07 goes to 15:15 or 15:00.
            let q = 15
            set(up ? (minute / q + 1) * q : (minute % q == 0 ? minute - q : minute / q * q))
        } label: {
            Image(systemName: up ? "plus" : "minus")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 18, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(IslandButtonStyle())
    }

    static func format(_ minute: Int) -> String {
        let cal = Calendar.current
        let date = cal.date(byAdding: .minute, value: NewEventDraft.wrap(minute), to: cal.startOfDay(for: .now)) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }
}

/// Which calendar the event goes in, with its colour.
private struct CalendarMenu: View {
    @ObservedObject var service: CalendarService

    var body: some View {
        let choices = service.writableCalendars
        let current = choices.first { $0.id == service.draft.calendarID } ?? choices.first
        Menu {
            ForEach(choices) { c in
                Button { service.draft.calendarID = c.id } label: {
                    if c.id == current?.id { Label(c.title, systemImage: "checkmark") } else { Text(c.title) }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(current?.color ?? .gray).frame(width: 7, height: 7)
                Text(current?.title ?? "No calendar")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background { GlassCapsule(tint: .white.opacity(0.08), rim: 0.3) }
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Calendar")
        .accessibilityLabel("Calendar: \(current?.title ?? "none")")
    }
}

/// Single-line AppKit text field for the island (it is a panel that only
/// takes the keyboard on demand). Return submits, Escape cancels.
struct IslandTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusToken: Int
    var autofocus = true
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onMouseDown: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> SearchTextField {
        let f = SearchTextField(placeholder: placeholder)
        f.delegate = context.coordinator
        f.onMouseDown = onMouseDown
        context.coordinator.lastToken = focusToken
        if autofocus { f.focusWhenPossible() }
        return f
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SearchTextField, context: Context) -> CGSize? {
        SearchTextField.size(for: proposal)
    }

    func updateNSView(_ f: SearchTextField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
        if autofocus, context.coordinator.lastToken != focusToken {
            context.coordinator.lastToken = focusToken
            f.focusWhenPossible()
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: IslandTextField
        var lastToken = 0

        init(_ parent: IslandTextField) { self.parent = parent }

        func controlTextDidChange(_ note: Notification) {
            guard let f = note.object as? NSTextField else { return }
            let value = f.stringValue
            MainActor.assumeIsolated { parent.text = value }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            MainActor.assumeIsolated {
                switch sel {
                case #selector(NSResponder.insertNewline(_:)): parent.onSubmit(); return true
                case #selector(NSResponder.cancelOperation(_:)): parent.onCancel(); return true
                default: return false
                }
            }
        }
    }
}

/// Rounded capsule tinted with the calendar's colour.
private struct EventPill: View {
    let event: CalendarEvent
    let action: () -> Void

    var body: some View {
        let past = !event.isAllDay && event.end < .now
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: event.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(event.tint)
                    .frame(width: 12)
                Text(event.title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(event.textTint)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if !event.isAllDay {
                    Text(event.timeText)
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(event.textTint.opacity(0.6))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background { GlassCapsule(tint: event.tint.opacity(0.35), rim: 0.3) }
            .contentShape(Capsule())
            .opacity(past ? 0.5 : 1)
        }
        .buttonStyle(IslandButtonStyle())
        .help([event.title, event.timeText, event.location].compactMap { $0 }.joined(separator: " · "))
        .accessibilityLabel("\(event.title), \(event.timeText)")
    }
}

/// Month label and a week grid. Today is a white disc, the selected day is
/// red, weekends and the neighbouring months are dimmed.
private struct MonthGrid: View {
    @ObservedObject var service: CalendarService

    private let cellW: CGFloat = 24
    /// Month label plus the gap under it.
    private let labelH: CGFloat = 16

    var body: some View {
        // Rows stretch to fill the island down to its bottom padding.
        GeometryReader { g in
            grid(height: g.size.height)
        }
        .frame(width: cellW * 7)
        .frame(maxHeight: .infinity)
    }

    private func grid(height: CGFloat) -> some View {
        let cal = Calendar.current
        let weeks = Self.weeks(for: service.selectedDay, cal: cal)
        let month = cal.component(.month, from: service.selectedDay)
        let cellH = min(max((height - labelH) / CGFloat(weeks.count + 1), 16), 26)
        return VStack(alignment: .trailing, spacing: 2) {
            Button { service.selectToday() } label: {
                Text(service.selectedDay.formatted(.dateTime.month(.abbreviated)).uppercased()
                     .trimmingCharacters(in: .punctuationCharacters))
                    .font(.system(size: 11, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(calendarRed)
                    .padding(.trailing, 5)
            }
            .buttonStyle(IslandButtonStyle())
            .help("Show Today")

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(Self.weekdaySymbols(cal).enumerated()), id: \.offset) { _, s in
                        Text(s)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.4))
                            .frame(width: cellW, height: cellH)
                    }
                }
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    HStack(spacing: 0) {
                        ForEach(week, id: \.self) { day in
                            cell(day, inMonth: cal.component(.month, from: day) == month, cal: cal, cellH: cellH)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .animation(Motion.small, value: service.selectedDay)
    }

    private func cell(_ day: Date, inMonth: Bool, cal: Calendar, cellH: CGFloat) -> some View {
        let today = cal.isDateInToday(day)
        let selected = cal.isDate(day, inSameDayAs: service.selectedDay)
        let weekend = cal.isDateInWeekend(day)
        let color: Color = today ? .black
            : selected ? calendarRed
            : !inMonth ? .white.opacity(0.22)
            : weekend ? .white.opacity(0.42)
            : .white.opacity(0.9)
        return Button { service.selectedDay = cal.startOfDay(for: day) } label: {
            Text(day.formatted(.dateTime.day()))
                .font(.system(size: 10.5, weight: today || selected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(color)
                .frame(width: cellW, height: cellH)
                .background {
                    if today {
                        let d = min(cellH + 1, cellW - 1)
                        Circle().fill(.white).frame(width: d, height: d)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
    }

    /// M T W T F S S, starting on the locale's first weekday.
    static func weekdaySymbols(_ cal: Calendar) -> [String] {
        let s = cal.veryShortStandaloneWeekdaySymbols
        let first = cal.firstWeekday - 1
        return Array(s[first...] + s[..<first])
    }

    /// Whole weeks covering the month of `day`.
    static func weeks(for day: Date, cal: Calendar) -> [[Date]] {
        guard let month = cal.dateInterval(of: .month, for: day),
              let count = cal.range(of: .day, in: .month, for: day)?.count else { return [] }
        let offset = (cal.component(.weekday, from: month.start) - cal.firstWeekday + 7) % 7
        guard let gridStart = cal.date(byAdding: .day, value: -offset, to: month.start) else { return [] }
        let rows = Int((Double(offset + count) / 7).rounded(.up))
        return (0..<rows).map { r in
            (0..<7).compactMap { c in cal.date(byAdding: .day, value: r * 7 + c, to: gridStart) }
        }
    }
}

// MARK: Heads-up

/// "Starts in 4:59": calendar glyph in the event's colour and a countdown.
struct CalendarCompactView: View {
    @ObservedObject var service: CalendarService
    let controller: IslandController
    let layout: IslandLayout
    @Environment(\.islandHovering) private var hovering

    var body: some View {
        if let e = service.upcoming {
            // Wide wings, each side pinned the same distance in from its
            // outer edge, like Battery: the glyph and the status balance.
            WingsView(layout: layout, wide: true) {
                HStack(spacing: 5) {
                    Image(systemName: "calendar")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(e.tint)
                    // Others at the same time: how many more.
                    if service.concurrent.count > 1 {
                        Text("+\(service.concurrent.count - 1)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 4)
                            .frame(height: 15)
                            .background(Capsule().fill(.white.opacity(0.14)))
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 12)
                .animation(Motion.small, value: service.concurrent.count)
            } trailing: {
                HStack(spacing: 4) {
                    EventStatus(event: e, style: .compact, size: 12)
                        .foregroundStyle(e.textTint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    // Hovering adds a clear button after the countdown.
                    if hovering {
                        Button { service.dismissHeadsUp() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 16, height: 16)
                                .background(Circle().fill(.white.opacity(0.16)))
                                .contentShape(Circle().inset(by: -4))
                        }
                        .buttonStyle(IslandButtonStyle())
                        .help("Clear heads-up")
                        .accessibilityLabel("Clear heads-up")
                        // Aiming for the clear button: the island waits
                        // rather than opening under the pointer.
                        .onHover { controller.peekActionsHover($0) }
                        .onDisappear { controller.peekActionsHover(false) }
                        .transition(.opacity.combined(with: .scale(scale: 0.7)))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, hovering ? 9 : 12)
                .animation(Motion.small, value: hovering)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(e.title) at \(e.timeText)")
        }
    }
}

private struct IslandHoveringKey: EnvironmentKey {
    static let defaultValue = false
}

private struct GlassReadyKey: EnvironmentKey {
    static let defaultValue = true
}

private struct IslandTrimmedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The pointer is resting on the island.
    var islandHovering: Bool {
        get { self[IslandHoveringKey.self] }
        set { self[IslandHoveringKey.self] = newValue }
    }

    /// The compact island has dropped its right wing for the bubble.
    var islandTrimmed: Bool {
        get { self[IslandTrimmedKey.self] }
        set { self[IslandTrimmedKey.self] = newValue }
    }

    /// The island has stopped morphing, so system Liquid Glass may draw.
    var glassReady: Bool {
        get { self[GlassReadyKey.self] }
        set { self[GlassReadyKey.self] = newValue }
    }
}

/// Where an event stands, kept current: "in 5 min" before it, then the
/// seconds in its last minute ("in 42s"); once it starts, what's left
/// ("25 min left", then "42s left"). Ticks once a minute, and every second
/// only in the final minute before the start or the end.
struct EventStatus: View {
    enum Style {
        /// Wings: "in 5m", "42s", "25m left".
        case compact
        /// Peek: "in 5 min", "Now · 25 min left".
        case full
        /// Event view pill, beside its own progress row: "in 5 min", "Now".
        case phase
    }

    let event: CalendarEvent
    var style: Style = .full
    var size: CGFloat

    var body: some View {
        TimelineView(EventTicks(start: event.start, end: event.end)) { ctx in
            let text = Self.text(event, at: ctx.date, style: style)
            Text(text)
                .font(.system(size: size, weight: .semibold).monospacedDigit())
                .multilineTextAlignment(.center)
                .contentTransition(.numericText(countsDown: true))
                .animation(Motion.small, value: text)
        }
    }

    static func text(_ e: CalendarEvent, at now: Date, style: Style) -> String {
        let short = style == .compact
        if now < e.start {
            let left = e.start.timeIntervalSince(now)
            if left <= 60 { return short ? "\(seconds(left))s" : "in \(seconds(left))s" }
            return "in \(span(left, short: short))"
        }
        if now < e.end {
            if style == .phase { return "Now" }
            let left = e.end.timeIntervalSince(now)
            let rest = left <= 60 ? "\(seconds(left))s left" : "\(span(left, short: short)) left"
            // Just begun: say so before counting down what's left.
            if !short, now.timeIntervalSince(e.start) < 60 { return "Now · \(rest)" }
            return short && now.timeIntervalSince(e.start) < 60 ? "Now" : rest
        }
        return "Ended"
    }

    private static func seconds(_ t: TimeInterval) -> Int { max(Int(t.rounded(.up)), 1) }

    /// Whole minutes, rounded up so "1 min" lasts until the seconds take over.
    private static func span(_ t: TimeInterval, short: Bool) -> String {
        let m = max(Int((t / 60).rounded(.up)), 1)
        if m < 60 { return short ? "\(m)m" : "\(m) min" }
        let h = m / 60, r = m % 60
        if short { return r == 0 ? "\(h)h" : "\(h)h \(r)m" }
        return r == 0 ? "\(h) hr" : "\(h) hr \(r) min"
    }
}

/// Redraw moments for `EventStatus`: on each whole minute counted back from
/// the start (and later the end), every second in the last minute before
/// each, and once a minute after the start for the "Now" label to lapse.
struct EventTicks: TimelineSchedule {
    let start: Date
    let end: Date

    func entries(from date: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var t = date
        var first = true
        return AnyIterator {
            if first { first = false; return t }
            guard let next = next(after: t) else { return nil }
            t = next
            return next
        }
    }

    private func next(after t: Date) -> Date? {
        let target = t < start ? start : t < end ? end : nil
        guard let target else { return nil }
        let left = target.timeIntervalSince(t)
        // When the rounded-up count next drops: each second in the last
        // minute, otherwise on the minute counted back from the target.
        let step: TimeInterval = left <= 60 ? 1 : 60
        var candidates = [target.addingTimeInterval(-((left - 0.001) / step).rounded(.down) * step)]
        // The first minute after the start ends the "Now" label.
        let nowEnds = start.addingTimeInterval(60)
        if t >= start, t < nowEnds { candidates.append(nowEnds) }
        return candidates.filter { $0 > t }.min()
    }
}

/// A peek's buttons, with a generous zone around them: while the pointer is
/// in it the island holds the peek instead of opening, so the cross and Join
/// stay easy to hit.
struct PeekActions<Content: View>: View {
    let controller: IslandController
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 12) { content }
            .padding(Self.reach)
            .contentShape(Rectangle())
            .onHover { controller.peekActionsHover($0) }
            .onDisappear { controller.peekActionsHover(false) }
            .padding(-Self.reach)
    }

    private static var reach: CGFloat { 18 }
}

struct CalendarPeekView: View {
    @ObservedObject var service: CalendarService
    let controller: IslandController
    let layout: IslandLayout

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: layout.notch.height)
            if let e = service.upcoming {
                HStack(spacing: 12) {
                    Image(systemName: "calendar")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(e.tint)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(e.tint.opacity(0.2)))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(e.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(detail(e))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    .id(e.id)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .move(edge: .top).combined(with: .opacity)))
                    Spacer(minLength: 8)
                    EventStatus(event: e, style: .full, size: 14)
                        .foregroundStyle(e.textTint)
                        .fixedSize()
                    PeekActions(controller: controller) {
                    // Several at once: step to the next one.
                    if service.concurrent.count > 1 {
                        Button { service.showNextConcurrent() } label: {
                            HStack(spacing: 3) {
                                Text("\(service.concurrentIndex + 1)/\(service.concurrent.count)")
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .contentTransition(.numericText())
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(Capsule().fill(.white.opacity(0.14)))
                        }
                        .buttonStyle(IslandButtonStyle())
                        .help("Next event at this time")
                        .accessibilityLabel("Next event, \(service.concurrentIndex + 1) of \(service.concurrent.count)")
                    }
                    if let url = e.meetingURL {
                        Button {
                            Haptics.tap()
                            NSWorkspace.shared.open(url)
                            service.dismissHeadsUp()
                        } label: {
                            Label("Join", systemImage: "video.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .frame(height: 24)
                                .background(Capsule().fill(Color.green.opacity(0.85)))
                        }
                        .buttonStyle(IslandButtonStyle())
                        .help("Join \(url.host ?? "meeting")")
                        .accessibilityLabel("Join meeting")
                    }
                    Button { service.dismissHeadsUp() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(.white.opacity(0.14)))
                    }
                    .buttonStyle(IslandButtonStyle())
                    .help("Clear heads-up")
                    .accessibilityLabel("Clear heads-up")
                    }
                }
                .padding(.horizontal, layout.peek.bottomRadius * 0.8)
                .frame(height: layout.peekRow - 14)
                .clipped()
                .animation(Motion.small, value: e.id)
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 0)
        }
        .frame(width: layout.peek.width, height: layout.peek.height)
    }

    private func detail(_ e: CalendarEvent) -> String {
        let range = "\(e.start.formatted(date: .omitted, time: .shortened)) – \(e.end.formatted(date: .omitted, time: .shortened))"
        // A bare meeting link as the location is what Join is for.
        let place = e.meetingURL != nil && e.location?.contains("://") == true ? nil : e.location
        return [range, place].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }
}

struct CalendarBubbleView: View {
    @ObservedObject var service: CalendarService
    let size: CGFloat

    var body: some View {
        let count = service.concurrent.count
        HStack(spacing: 6) {
            Image(systemName: "calendar")
                .font(.system(size: count > 1 ? size * 0.36 : size * 0.46, weight: .semibold))
                .foregroundStyle(service.upcoming?.tint ?? .red)
            // Several at once: how many, in a grey circle.
            if count > 1 {
                Text("\(min(count, 9))")
                    .font(.system(size: size * 0.23, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .frame(width: size * 0.36, height: size * 0.36)
                    .background(Circle().fill(.white.opacity(0.2)))
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        }
        .animation(Motion.small, value: count)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count > 1 ? "\(count) events" : "Calendar")
    }
}
