import Foundation

/// One plan-limit window: how much is used and when it starts over.
struct UsageWindow: Equatable {
    /// 0–100, or nil before Lagoon has a reading to scale its estimate by.
    var percent: Double?
    var resetsAt: Date?
    /// Worked out from the transcripts rather than reported by Claude Code.
    var estimated = false
    /// Tokens Claude Code used in the window, from the transcripts.
    var tokens: Int?

    /// Past its reset the window is empty, even if Claude Code hasn't
    /// said so yet.
    func percent(at now: Date) -> Double? {
        if let r = resetsAt, r <= now { return percent == nil ? nil : 0 }
        return percent
    }
}

/// Claude plan usage (the 5-hour session and the weekly limit).
///
/// Exact figures come from Claude Code's status line, which only runs in a
/// terminal. Between them, and in the Claude app, Lagoon estimates from the
/// transcripts every Claude Code session writes: it adds up what each reply
/// cost, and scales that by how a real reading compared with the same
/// transcripts the last time one came in.
///
/// Turning it on sets a small status-line script in Claude Code's
/// settings. Each time the status line updates, the script saves its input
/// to a file here and then runs the status line you had before (if any),
/// so the terminal looks the same. No sign-in or network access is needed.
@MainActor
final class ClaudeUsageService: ObservableObject {
    @Published private(set) var linked = false
    @Published private(set) var session: UsageWindow?
    @Published private(set) var week: UsageWindow?
    @Published private(set) var linkError: String?

    var hasData: Bool { session != nil || week != nil }

    private let controller: IslandController
    private var source: DispatchSourceFileSystemObject?
    private var lastStamp: Date?
    /// The last reading from the status line, and when it was taken.
    private var exactSession: UsageWindow?
    private var exactWeek: UsageWindow?
    private let scanner = TranscriptUsageScanner()
    private var entries: [TranscriptUsageScanner.Entry] = []
    private var scannedAt: Date?
    private var timer: Timer?
    private var calibratedStamp: Date?

    static let sessionLength: TimeInterval = 5 * 3600
    static let weekLength: TimeInterval = 7 * 24 * 3600
    private static let sessionScaleKey = "claudeUsageScale.session"
    private static let weekScaleKey = "claudeUsageScale.week"
    private static let weekResetKey = "claudeUsageWeekReset"

    static let file = AgentService.support.appendingPathComponent("claude-usage.json")
    static let script = AgentService.support.appendingPathComponent("bin/claude-usage")
    /// The status line you had before, run after ours, and put back on Turn Off.
    static let previousCommand = AgentService.support.appendingPathComponent("statusline-previous")
    static let previousObject = AgentService.support.appendingPathComponent("statusline-previous.json")
    static let marker = "Lagoon/bin/claude-usage"

    init(controller: IslandController) {
        self.controller = controller
        linked = Self.installed()
    }

    func start() {
        linked = Self.installed()
        if linked { try? Self.writeScript() }
        load()
        watch()
        scanning(linked)
        controller.setAgentUsage(linked)
    }

    func stop() {
        source?.cancel()
        source = nil
        scanning(false)
        controller.setAgentUsage(false)
    }

    /// Reads the transcripts every 20 seconds while usage is on.
    private func scanning(_ on: Bool) {
        timer?.invalidate()
        timer = nil
        guard on else { return }
        scan()
        let t = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        t.tolerance = 5
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func scan() {
        scanner.scan { [weak self] entries, at in
            MainActor.assumeIsolated {
                guard let self, self.linked else { return }
                self.entries = entries
                self.scannedAt = at
                self.recompute()
            }
        }
    }

    // MARK: Reading

    /// The support folder changes when the script swaps the file in; idle
    /// cost is zero.
    private func watch() {
        guard source == nil else { return }
        try? FileManager.default.createDirectory(at: AgentService.support, withIntermediateDirectories: true)
        let fd = open(AgentService.support.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
        src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.load() } }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    private func load() {
        let stamp = (try? Self.file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard let stamp, stamp != lastStamp else { return }
        lastStamp = stamp
        guard let data = try? Data(contentsOf: Self.file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let limits = json["rate_limits"] as? [String: Any] else { return }
        exactSession = Self.window(limits["five_hour"])
        exactWeek = Self.window(limits["seven_day"])
        if let r = exactWeek?.resetsAt { UserDefaults.standard.set(r.timeIntervalSince1970, forKey: Self.weekResetKey) }
        recompute()
    }

    // MARK: Estimating

    private func cost(_ from: Date, _ to: Date) -> (cost: Double, tokens: Int) {
        var c = 0.0, t = 0
        for e in entries where e.date >= from && e.date < to { c += e.cost; t += e.tokens }
        return (c, t)
    }

    /// The 5-hour window running now: the reported one if it hasn't ended,
    /// otherwise the one Claude starts with the first reply after the last
    /// ended (on the hour), as long as it's still going.
    private func sessionWindow(_ now: Date) -> (start: Date, end: Date)? {
        if let r = exactSession?.resetsAt, r > now { return (r - Self.sessionLength, r) }
        var start: Date?
        for e in entries where start == nil || e.date >= start! + Self.sessionLength {
            let hour = floor(e.date.timeIntervalSinceReferenceDate / 3600) * 3600
            start = Date(timeIntervalSinceReferenceDate: hour)
        }
        guard let start, start + Self.sessionLength > now else { return nil }
        return (start, start + Self.sessionLength)
    }

    /// The week runs to a fixed reset; once Claude Code has said when, it's
    /// remembered and rolled forward. Until then, the last seven days.
    private func weekWindow(_ now: Date) -> (start: Date, end: Date?) {
        let saved = UserDefaults.standard.double(forKey: Self.weekResetKey)
        guard saved > 0 else { return (now - Self.weekLength, nil) }
        var reset = Date(timeIntervalSince1970: saved)
        while reset <= now { reset += Self.weekLength }
        return (reset - Self.weekLength, reset)
    }

    private func estimate(_ window: (start: Date, end: Date?)?, exact: UsageWindow?, scaleKey: String, now: Date) -> UsageWindow {
        guard let window else { return UsageWindow(percent: 0, estimated: true, tokens: 0) }
        let end = window.end ?? now.addingTimeInterval(1)
        let current = cost(window.start, end)
        let k = scale(scaleKey)
        // Same window as the last reading: start from it and add what's
        // happened since.
        if let exact, let stamp = lastStamp, let r = exact.resetsAt, let e = window.end, abs(r.timeIntervalSince(e)) < 120 {
            let since = current.cost - cost(window.start, stamp).cost
            guard since > 0.0001, let k else {
                var w = exact; w.tokens = current.tokens; return w
            }
            return UsageWindow(percent: min(100, (exact.percent ?? 0) + since * k), resetsAt: e, estimated: true, tokens: current.tokens)
        }
        return UsageWindow(percent: k.map { min(100, current.cost * $0) }, resetsAt: window.end, estimated: true, tokens: current.tokens)
    }

    private func scale(_ key: String) -> Double? {
        let v = UserDefaults.standard.double(forKey: key)
        return v > 0 ? v : nil
    }

    /// Learns how a reading's percentage compares with the transcripts' cost
    /// over the same window, once the transcripts have caught up with it.
    private func calibrate() {
        guard let stamp = lastStamp, stamp != calibratedStamp,
              let scanned = scannedAt, scanned > stamp + 2 else { return }
        calibratedStamp = stamp
        for (exact, length, key) in [(exactSession, Self.sessionLength, Self.sessionScaleKey),
                                     (exactWeek, Self.weekLength, Self.weekScaleKey)] {
            guard let exact, let p = exact.percent, p >= 1, let r = exact.resetsAt, r > stamp else { continue }
            let c = cost(r - length, stamp).cost
            if c > 0.01 { UserDefaults.standard.set(p / c, forKey: key) }
        }
    }

    private func recompute() {
        guard linked else { return }
        let now = Date()
        if scannedAt != nil { calibrate() }
        let s: UsageWindow?, w: UsageWindow?
        if scannedAt == nil {
            s = exactSession; w = exactWeek
        } else {
            s = estimate(sessionWindow(now).map { ($0.start, $0.end) }, exact: exactSession, scaleKey: Self.sessionScaleKey, now: now)
            w = estimate(weekWindow(now), exact: exactWeek, scaleKey: Self.weekScaleKey, now: now)
        }
        if s != session { session = s }
        if w != week { week = w }
    }

    private static func window(_ any: Any?) -> UsageWindow? {
        guard let d = any as? [String: Any],
              let p = (d["used_percentage"] as? NSNumber)?.doubleValue else { return nil }
        var reset: Date?
        if let n = d["resets_at"] as? NSNumber {
            var t = n.doubleValue
            if t > 1e12 { t /= 1000 }  // milliseconds
            reset = Date(timeIntervalSince1970: t)
        } else if let s = d["resets_at"] as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            reset = iso.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        }
        return UsageWindow(percent: min(100, max(0, p)), resetsAt: reset)
    }

    // MARK: Turning it on and off

    private static func writeScript() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = """
        #!/bin/sh
        # Lagoon: saves Claude Code's plan usage for the notch island, then
        # runs the status line you had before (if any).
        D="$HOME/Library/Application Support/Lagoon"
        umask 077
        IN=$(cat)
        if [ -d "$D" ]; then
          T="$D/.claude-usage.$$"
          printf '%s' "$IN" > "$T" 2>/dev/null && mv -f "$T" "$D/claude-usage.json" 2>/dev/null
          rm -f "$T" 2>/dev/null
        fi
        P="$D/statusline-previous"
        if [ -f "$P" ]; then printf '%s' "$IN" | sh -c "$(cat "$P")"; fi
        exit 0

        """
        try text.write(to: script, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    }

    private static func isOurs(_ value: Any?) -> Bool {
        ((value as? [String: Any])?["command"] as? String)?.contains(marker) == true
    }

    static func installed() -> Bool {
        isOurs((try? AgentService.readSettings())?["statusLine"])
    }

    func link() {
        do {
            try Self.writeScript()
            var settings = try AgentService.readSettings()
            var line: [String: Any] = ["type": "command", "command": "'\(Self.script.path)'"]
            if let prev = settings["statusLine"] as? [String: Any], !Self.isOurs(prev) {
                try JSONSerialization.data(withJSONObject: prev).write(to: Self.previousObject, options: .atomic)
                if let cmd = prev["command"] as? String {
                    try cmd.write(to: Self.previousCommand, atomically: true, encoding: .utf8)
                }
                if let padding = prev["padding"] { line["padding"] = padding }
            }
            settings["statusLine"] = line
            try AgentService.writeSettings(settings)
            linkError = nil
        } catch {
            linkError = "Couldn't update Claude Code's settings: \(error.localizedDescription)"
        }
        linked = Self.installed()
        lastStamp = nil
        load()
        scanning(linked)
        controller.setAgentUsage(linked)
    }

    /// Puts back the status line you had before, or none.
    func unlink() {
        let fm = FileManager.default
        do {
            var settings = try AgentService.readSettings()
            if Self.isOurs(settings["statusLine"]) {
                if let data = try? Data(contentsOf: Self.previousObject),
                   let prev = try? JSONSerialization.jsonObject(with: data) {
                    settings["statusLine"] = prev
                } else {
                    settings["statusLine"] = nil
                }
                try AgentService.writeSettings(settings)
            }
            for url in [Self.script, Self.previousCommand, Self.previousObject, Self.file] {
                try? fm.removeItem(at: url)
            }
            linkError = nil
        } catch {
            linkError = "Couldn't update Claude Code's settings: \(error.localizedDescription)"
        }
        linked = Self.installed()
        session = nil
        week = nil
        exactSession = nil
        exactWeek = nil
        lastStamp = nil
        scanning(linked)
        controller.setAgentUsage(linked)
    }
}
