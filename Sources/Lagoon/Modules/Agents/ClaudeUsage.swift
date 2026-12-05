import Foundation

/// One plan-limit window: how much is used and when it starts over.
struct UsageWindow: Equatable {
    var percent: Double  // 0–100
    var resetsAt: Date?

    /// Past its reset the window is empty, even if Claude Code hasn't
    /// said so yet.
    func percent(at now: Date) -> Double {
        if let r = resetsAt, r <= now { return 0 }
        return percent
    }
}

/// Claude plan usage (the 5-hour session and the weekly limit), as Claude
/// Code reports it to its status line.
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
        controller.setAgentUsage(linked)
    }

    func stop() {
        source?.cancel()
        source = nil
        controller.setAgentUsage(false)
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
        let s = Self.window(limits["five_hour"]), w = Self.window(limits["seven_day"])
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
        lastStamp = nil
        controller.setAgentUsage(linked)
    }
}
