import AppKit
import Combine

/// One tool call an agent made during the current turn.
struct AgentStep: Identifiable, Equatable {
    let id: String
    let tool: String
    let detail: String
    var done = false
}

struct AgentSession: Identifiable, Equatable {
    enum Phase: Equatable {
        /// Session open, nothing running.
        case idle
        case working
        /// Asking for permission or input.
        case waiting(String)
        /// Turn finished; shows its card briefly, then goes idle.
        case done
    }

    let id: String
    var project: String
    var phase: Phase = .idle
    var prompt: String?
    var steps: [AgentStep] = []
    var turnStart = Date()
    var turnEnd: Date?
    var updated = Date()
    /// Claude Code's transcript for this session (where an interrupt shows).
    var transcript: String?
    /// Bundle ID of the app the session runs in (Terminal, the Claude app…).
    var host: String?
    /// Claude's closing message for the turn: why it stopped.
    var summary: String?

    /// Waiting on you: a permission or a question.
    var needsYou: Bool {
        if case .waiting = phase { return true }
        return false
    }

    var isLive: Bool {
        switch phase {
        case .working, .waiting: true
        case .idle, .done: false
        }
    }

    var current: AgentStep? { steps.last }
}

/// A finished turn, kept for the "Recent" list once nothing is running.
struct AgentRun: Codable, Identifiable, Equatable {
    var id: String { sessionID }
    let sessionID: String
    let project: String
    let prompt: String?
    let start: Date
    let end: Date
    let steps: Int
    let host: String?
    let interrupted: Bool
}

/// Live status of coding agents (Claude Code), from its hooks.
///
/// Connecting adds one small hook script to Claude Code's settings. Each
/// hook event's JSON lands as a file in a spool folder; this service
/// watches the folder (a directory event source, so idle cost is zero),
/// reads and deletes each event, and keeps a session list. While the app
/// is off the script finds no folder and exits at once, so Claude Code is
/// never slowed down.
@MainActor
final class AgentService: ObservableObject {
    @Published private(set) var sessions: [AgentSession] = []
    /// Hooks present in Claude Code's settings.
    @Published private(set) var connected = false
    @Published private(set) var connectError: String?
    /// Latest finished turn per session, newest first.
    @Published private(set) var recent: [AgentRun] = []
    private static let recentKey = "agentRecentRuns"

    /// The 5-hour and weekly plan limits, from Claude Code's status line.
    let usage: ClaudeUsageService

    private let controller: IslandController
    private var source: DispatchSourceFileSystemObject?
    private var store: [String: AgentSession] = [:]
    private var doneTasks: [String: DispatchWorkItem] = [:]
    private var staleTimer: Timer?
    private var started = false
    /// Transcripts of live sessions, watched for an interrupt.
    private var transcriptWatch: [String: (path: String, source: DispatchSourceFileSystemObject)] = [:]
    private var interruptChecks: [String: DispatchWorkItem] = [:]

    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Lagoon", isDirectory: true)
    static let spool = support.appendingPathComponent("agents", isDirectory: true)
    static let hookScript = support.appendingPathComponent("bin/agent-hook")
    /// Our hook's path, now and from when Lagoon was called Dynamic Lake.
    static let hookPaths = ["Lagoon/bin/agent-hook", "DynamicLake/bin/agent-hook"]
    static let claudeSettings = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/settings.json")
    static let events = ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse",
                         "Notification", "Stop", "SessionEnd"]
    /// A working session silent this long was interrupted (Esc fires no Stop).
    static let staleAfter: TimeInterval = 600

    init(controller: IslandController) {
        self.controller = controller
        usage = ClaudeUsageService(controller: controller)
        connected = Self.hooksInstalled()
        // Hooks installed under the old name point at a folder that has
        // moved: swap them for the new path, keeping everything else.
        if connected, (try? String(contentsOf: Self.claudeSettings, encoding: .utf8))?
            .contains(Self.hookPaths[1]) == true {
            connect()
        }
        if let data = UserDefaults.standard.data(forKey: Self.recentKey),
           let runs = try? JSONDecoder().decode([AgentRun].self, from: data) { recent = runs }
        controller.setDismissAction(.agent) { [weak self] in self?.dismissDone() }
        watchClaudeApp()
        // Clicking the agent peek goes to the session it shows.
        controller.setPeekTapAction(.agent) { [weak self] in
            guard let self, let s = self.focus, s.host != nil else { return false }
            return self.reveal(host: s.host)
        }
    }

    // MARK: The Claude app

    static let claudeAppID = "com.anthropic.claudefordesktop"
    private var appObserver: NSObjectProtocol?
    private var prefCancellable: AnyCancellable?

    /// While the Claude app is in front you can already see what it's
    /// doing, so the island steps aside; switching away brings it back.
    private func watchClaudeApp() {
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier
            MainActor.assumeIsolated { self?.updateClaudeFront(id) }
        }
        prefCancellable = Preferences.shared.$agentsHideInClaude.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.updateClaudeFront(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
                }
            }
        }
        updateClaudeFront(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private func updateClaudeFront(_ bundleID: String?) {
        let hide = Preferences.shared.agentsHideInClaude && bundleID == Self.claudeAppID
        controller.setHiddenByApp(.agent, hide)
    }

    // MARK: Going to a session

    /// Brings the app a session runs in to the front.
    @discardableResult
    func reveal(host: String?) -> Bool {
        guard let host else { return false }
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: host).first {
            app.unhide()
            app.activate()
            islandLog.info("agent reveal \(host, privacy: .public)")
            return true
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: host) else { return false }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
        return true
    }

    /// From the hook script's header: the app's bundle ID, else a guess
    /// from the terminal's name.
    private static func host(bundle: String, term: String) -> String? {
        if !bundle.isEmpty { return bundle }
        return switch term {
        case "Apple_Terminal": "com.apple.Terminal"
        case "iTerm.app": "com.googlecode.iterm2"
        case "ghostty": "com.mitchellh.ghostty"
        case "WarpTerminal": "dev.warp.Warp-Stable"
        case "vscode": "com.microsoft.VSCode"
        case "WezTerm": "com.github.wez.wezterm"
        default: nil
        }
    }

    private func record(_ s: AgentSession, interrupted: Bool) {
        guard s.prompt != nil || !s.steps.isEmpty else { return }
        let run = AgentRun(sessionID: s.id, project: s.project, prompt: s.prompt, start: s.turnStart,
                           end: s.turnEnd ?? Date(), steps: s.steps.count, host: s.host,
                           interrupted: interrupted)
        recent = Array(([run] + recent.filter { $0.sessionID != s.id }).prefix(8))
        if let data = try? JSONEncoder().encode(recent) {
            UserDefaults.standard.set(data, forKey: Self.recentKey)
        }
    }

    /// The session the island shows: waiting first, then working, then done.
    var focus: AgentSession? {
        func rank(_ s: AgentSession) -> Int {
            switch s.phase {
            case .waiting: 3
            case .working: 2
            case .done: 1
            case .idle: 0
            }
        }
        return sessions.filter { $0.phase != .idle }
            .max { rank($0) != rank($1) ? rank($0) < rank($1) : $0.updated < $1.updated }
    }

    var liveCount: Int { sessions.filter(\.isLive).count }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.spool, withIntermediateDirectories: true)
        // Events from while the app was off are history, not live status.
        for url in eventFiles() { try? fm.removeItem(at: url) }
        let fd = open(Self.spool.path, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
            src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.drain() } }
            src.setCancelHandler { close(fd) }
            src.resume()
            source = src
        }
        connected = Self.hooksInstalled()
        if connected { try? Self.writeScript() }
        usage.start()
    }

    func stop() {
        source?.cancel()
        source = nil
        // No folder: the hook script turns into a no-op.
        try? FileManager.default.removeItem(at: Self.spool)
        staleTimer?.invalidate()
        staleTimer = nil
        for id in Array(transcriptWatch.keys) { unwatchTranscript(id) }
        doneTasks.values.forEach { $0.cancel() }
        doneTasks.removeAll()
        store.removeAll()
        sessions = []
        started = false
        usage.stop()
        controller.remove(.agent)
    }

    // MARK: Events

    private func eventFiles() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: Self.spool, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles])) ?? []
        return urls.filter { $0.pathExtension == "json" }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a != b ? a < b : $0.lastPathComponent < $1.lastPathComponent
        }
    }

    private func drain() {
        for url in eventFiles() {
            defer { try? FileManager.default.removeItem(at: url) }
            guard var data = try? Data(contentsOf: url) else { continue }
            // "#<bundle id>\t<TERM_PROGRAM>" ahead of the JSON: where it runs.
            var host: String?
            if data.first == UInt8(ascii: "#"), let nl = data.firstIndex(of: 10) {
                let head = String(decoding: data[data.index(after: data.startIndex)..<nl], as: UTF8.self)
                let parts = head.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                host = Self.host(bundle: parts.first ?? "", term: parts.count > 1 ? parts[1] : "")
                data = data[data.index(after: nl)...]
            }
            guard var json = try? JSONSerialization.jsonObject(with: Data(data)) as? [String: Any] else { continue }
            if let host { json["_host"] = host }
            let written = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            handle(json, at: written ?? Date())
        }
        publish()
    }

    func handle(_ e: [String: Any], at now: Date = Date()) {
        guard let event = e["hook_event_name"] as? String,
              let id = e["session_id"] as? String else { return }
        let cwd = e["cwd"] as? String ?? ""
        let project = cwd.isEmpty ? "Claude Code" : URL(fileURLWithPath: cwd).lastPathComponent
        var s = store[id] ?? AgentSession(id: id, project: project)
        if !cwd.isEmpty { s.project = project }
        if let path = e["transcript_path"] as? String, !path.isEmpty { s.transcript = path }
        if let host = e["_host"] as? String { s.host = host }
        s.updated = Date()
        let wasLive = s.isLive

        switch event {
        case "SessionStart":
            break
        case "SessionEnd":
            store[id] = nil
            doneTasks[id]?.cancel()
            return
        case "UserPromptSubmit":
            s.phase = .working
            s.steps = []
            s.turnStart = now
            s.turnEnd = nil
            s.prompt = (e["prompt"] as? String).map(Self.oneLine)
            s.summary = nil
            doneTasks[id]?.cancel()
        case "PreToolUse":
            let tool = e["tool_name"] as? String ?? "Tool"
            let input = e["tool_input"] as? [String: Any] ?? [:]
            let stepID = e["tool_use_id"] as? String ?? UUID().uuidString
            if !s.isLive {
                s.turnStart = (e["transcript_path"] as? String).flatMap(Self.lastPromptTime) ?? now
                s.steps = []
            }
            s.phase = .working
            s.steps.append(AgentStep(id: stepID, tool: Self.toolName(tool), detail: Self.detail(tool, input)))
            if s.steps.count > 30 { s.steps.removeFirst(s.steps.count - 30) }
        case "PostToolUse":
            let stepID = e["tool_use_id"] as? String
            if let i = s.steps.lastIndex(where: { stepID == nil ? !$0.done : $0.id == stepID }) {
                s.steps[i].done = true
            }
            if case .waiting = s.phase { s.phase = .working }
        case "Notification":
            let type = e["notification_type"] as? String
            // The "still waiting for you" nudge after a finished turn is not news.
            if type == "idle_prompt" || !s.isLive && type != "permission_prompt" { break }
            let message = (e["message"] as? String).map(Self.oneLine) ?? "Needs your input"
            s.phase = .waiting(message)
            store[id] = s
            publish()
            controller.surface(.agent)
            controller.peek(.agent, duration: 4)
            Haptics.tap()
            return
        case "Stop":
            guard s.phase != .idle else { break }
            s.phase = .done
            s.turnEnd = now
            // Newer Claude Code sends the closing message; otherwise read
            // it from the end of the transcript.
            let reply = (e["last_assistant_message"] as? String)
                ?? s.transcript.flatMap(Self.lastReply)
            s.summary = reply.map(Self.plain).flatMap { $0.isEmpty ? nil : $0 }
            for i in s.steps.indices { s.steps[i].done = true }
            store[id] = s
            record(s, interrupted: false)
            scheduleIdle(id)
            publish()
            controller.surface(.agent)
            // Long enough to read the closing message.
            controller.peek(.agent, duration: s.summary == nil ? 3.5 : 5.5)
            return
        default:
            break
        }
        store[id] = s
        // A turn just started: a short peek with what was asked.
        if !wasLive, s.isLive { pendingPeek = true }
    }

    private var pendingPeek = false

    private func scheduleIdle(_ id: String) {
        doneTasks[id]?.cancel()
        let task = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, var s = self.store[id], s.phase == .done else { return }
                s.phase = .idle
                self.store[id] = s
                self.publish()
            }
        }
        doneTasks[id] = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: task)
    }

    /// Swiping the card away: finished sessions go quiet at once.
    private func dismissDone() {
        for (id, s) in store where s.phase == .done {
            store[id]?.phase = .idle
            doneTasks[id]?.cancel()
        }
        publish()
    }

    private func publish() {
        let list = store.values.sorted { $0.turnStart < $1.turnStart }
        if list != sessions { sessions = list }
        // A finished turn with a closing message shows three lines of it.
        let rows = focus.map { $0.phase == .done && $0.summary != nil ? 3 : $0.steps.count } ?? 0
        controller.setAgentRows(rows,
                                others: sessions.filter { $0.id != focus?.id }.count,
                                active: focus != nil, recent: min(recent.count, 3))
        if let f = focus {
            islandLog.debug("agent \(String(describing: f.phase), privacy: .public) steps=\(f.steps.count) live=\(self.liveCount)")
        }

        if sessions.contains(where: { $0.phase != .idle }) {
            controller.register(Activity(id: .agent, priority: .agent))
            if pendingPeek { controller.peek(.agent, duration: 2.6) }
        } else {
            controller.remove(.agent)
        }
        pendingPeek = false

        syncTranscriptWatch()

        // Only while something runs: catch turns that were interrupted.
        if liveCount > 0, staleTimer == nil {
            let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.expireStale() } }
            }
            t.tolerance = 10
            RunLoop.main.add(t, forMode: .common)
            staleTimer = t
        } else if liveCount == 0 {
            staleTimer?.invalidate()
            staleTimer = nil
        }
    }

    // MARK: Interrupts

    /// Stopping a turn (Esc, or the stop button) fires no Stop hook; Claude
    /// Code only writes "[Request interrupted by user]" to the transcript.
    /// Watch the transcripts of live sessions (file events, nothing while
    /// idle) and end the turn when that line is the newest message.
    private func syncTranscriptWatch() {
        let live = Dictionary(uniqueKeysWithValues: store.values.compactMap { s in
            s.isLive ? s.transcript.map { (s.id, $0) } : nil
        })
        for (id, w) in transcriptWatch where live[id] != w.path { unwatchTranscript(id) }
        for (id, path) in live where transcriptWatch[id] == nil {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend],
                                                                queue: .main)
            src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scheduleInterruptCheck(id) } }
            src.setCancelHandler { close(fd) }
            src.resume()
            transcriptWatch[id] = (path, src)
        }
    }

    private func unwatchTranscript(_ id: String) {
        transcriptWatch[id]?.source.cancel()
        transcriptWatch[id] = nil
        interruptChecks[id]?.cancel()
        interruptChecks[id] = nil
    }

    /// Transcripts are written in bursts while a turn streams: check once
    /// the burst settles.
    private func scheduleInterruptCheck(_ id: String) {
        interruptChecks[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.checkInterrupted(id) }
        }
        interruptChecks[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func checkInterrupted(_ id: String) {
        interruptChecks[id] = nil
        guard var s = store[id], s.isLive, let path = s.transcript,
              Self.lastMessageIsInterrupt(path) else { return }
        islandLog.info("agent turn interrupted")
        s.phase = .idle
        s.turnEnd = Date()
        for i in s.steps.indices { s.steps[i].done = true }
        store[id] = s
        record(s, interrupted: true)
        doneTasks[id]?.cancel()
        publish()
    }

    /// True when the newest user/assistant entry is Claude Code's interrupt
    /// note. Reads the last 64 KB only.
    static func lastMessageIsInterrupt(_ path: String) -> Bool {
        guard let h = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > 65_536 ? end - 65_536 : 0)
        guard let data = try? h.readToEnd(), let text = String(data: data, encoding: .utf8) else { return false }
        for line in text.split(separator: "\n").reversed() {
            let user = line.contains("\"type\":\"user\"")
            guard user || line.contains("\"type\":\"assistant\""),
                  let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let type = j["type"] as? String, type == "user" || type == "assistant" else { continue }
            guard type == "user", let msg = j["message"] as? [String: Any] else { return false }
            let texts: [String] = switch msg["content"] {
            case let t as String: [t]
            case let parts as [[String: Any]]: parts.compactMap { $0["text"] as? String }
            default: []
            }
            return texts.contains { $0.hasPrefix("[Request interrupted by user") }
        }
        return false
    }

    private func expireStale() {
        let now = Date()
        for (id, s) in store where s.isLive && now.timeIntervalSince(s.updated) > Self.staleAfter {
            store[id]?.phase = .idle
        }
        publish()
    }

    // MARK: Formatting

    /// A reply as one plain line for the island: no Markdown marks, no
    /// code fences, no line breaks.
    static func plain(_ s: String) -> String {
        var lines: [String] = []
        var fenced = false
        for raw in s.split(whereSeparator: \.isNewline) {
            var l = raw.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("```") { fenced.toggle(); continue }
            if fenced || l.isEmpty || l.hasPrefix("|") { continue }
            while l.hasPrefix("#") || l.hasPrefix(">") { l = String(l.dropFirst()).trimmingCharacters(in: .whitespaces) }
            if l.hasPrefix("- ") || l.hasPrefix("* ") { l = String(l.dropFirst(2)) }
            lines.append(l)
        }
        var flat = lines.joined(separator: " ")
        for mark in ["**", "__", "`"] { flat = flat.replacingOccurrences(of: mark, with: "") }
        // [text](link) → text
        flat = flat.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        return flat.count > 400 ? String(flat.prefix(400)) + "…" : flat
    }

    /// The text of Claude's last reply in a transcript. Reads the tail only.
    static func lastReply(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > 1_000_000 ? end - 1_000_000 : 0)
        guard let data = try? h.readToEnd(), let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n").reversed() where line.contains("\"type\":\"assistant\"") {
            guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let msg = j["message"] as? [String: Any],
                  let parts = msg["content"] as? [[String: Any]] else { continue }
            let words = parts.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
            if !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return words }
        }
        return nil
    }

    private static func oneLine(_ s: String) -> String {
        let flat = s.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return flat.count > 140 ? String(flat.prefix(140)) + "…" : flat
    }

    private static func toolName(_ tool: String) -> String {
        if tool.hasPrefix("mcp__") {
            return tool.split(separator: "_", omittingEmptySubsequences: true).last.map(String.init) ?? tool
        }
        return tool
    }

    /// The most telling part of a tool call: the command, file or pattern.
    private static func detail(_ tool: String, _ input: [String: Any]) -> String {
        for key in ["description", "command", "file_path", "notebook_path", "pattern", "url", "query", "prompt", "skill"] {
            guard let v = input[key] as? String, !v.isEmpty else { continue }
            if key.hasSuffix("_path") { return URL(fileURLWithPath: v).lastPathComponent }
            return oneLine(v)
        }
        if tool == "TodoWrite", let todos = input["todos"] as? [[String: Any]] {
            let active = todos.first { $0["status"] as? String == "in_progress" }
            return (active?["activeForm"] ?? active?["content"]) as? String ?? "Updating the plan"
        }
        return ""
    }

    // MARK: Connect

    private static var hookCommand: String { "'\(hookScript.path)' claude" }

    /// The script Claude Code runs for each hook: copies the event JSON into
    /// the spool folder (atomically, via a hidden temp file) and exits 0.
    /// When the turn in progress began, so the stopwatch matches Claude's
    /// own: the newest typed prompt in the transcript (tool results are
    /// "user" entries too, so only plain-text ones count). Reads the tail only.
    static func lastPromptTime(_ path: String) -> Date? {
        guard let h = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > 2_000_000 ? end - 2_000_000 : 0)
        guard let data = try? h.readToEnd(), let text = String(data: data, encoding: .utf8) else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        for line in text.split(separator: "\n").reversed() where line.contains("\"type\":\"user\"") {
            guard let j = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  j["type"] as? String == "user", j["isMeta"] as? Bool != true,
                  let msg = j["message"] as? [String: Any], let stamp = j["timestamp"] as? String else { continue }
            let typed: Bool = switch msg["content"] {
            case is String: true
            case let parts as [[String: Any]]: !parts.contains { $0["type"] as? String == "tool_result" }
            default: false
            }
            if typed { return iso.date(from: stamp) }
        }
        return nil
    }

    private static func writeScript() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: hookScript.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        # Lagoon: forwards Claude Code hook events to the notch island.
        # Does nothing while Lagoon is not running.
        D="$HOME/Library/Application Support/Lagoon/agents"
        [ -d "$D" ] || { cat >/dev/null; exit 0; }
        T="$D/.$$.tmp"
        { printf '#%s\\t%s\\n' "${__CFBundleIdentifier:-}" "${TERM_PROGRAM:-}"; cat; } > "$T" 2>/dev/null && mv -f "$T" "$D/$(date +%s)-$$.json" 2>/dev/null
        rm -f "$T" 2>/dev/null
        exit 0

        """
        try script.write(to: hookScript, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hookScript.path)
    }

    static func readSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: claudeSettings.path) else { return [:] }
        let data = try Data(contentsOf: claudeSettings)
        if data.isEmpty { return [:] }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return obj
    }

    static func writeSettings(_ obj: [String: Any]) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: claudeSettings.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: claudeSettings.path) {
            let backup = claudeSettings.appendingPathExtension("lagoon-backup")
            try? fm.removeItem(at: backup)
            try? fm.copyItem(at: claudeSettings, to: backup)
        }
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .withoutEscapingSlashes])
        try data.write(to: claudeSettings, options: .atomic)
    }

    private static func isOurs(_ group: Any) -> Bool {
        guard let hooks = (group as? [String: Any])?["hooks"] as? [[String: Any]] else { return false }
        return hooks.contains { cmd in Self.hookPaths.contains { (cmd["command"] as? String)?.contains($0) == true } }
    }

    static func hooksInstalled() -> Bool {
        guard let hooks = (try? readSettings())?["hooks"] as? [String: Any] else { return false }
        return events.allSatisfy { ((hooks[$0] as? [Any]) ?? []).contains(where: isOurs) }
    }

    /// Adds our hook to each event, next to whatever is already there.
    func connect() {
        do {
            try Self.writeScript()
            var settings = try Self.readSettings()
            var hooks = settings["hooks"] as? [String: Any] ?? [:]
            for event in Self.events {
                var groups = (hooks[event] as? [Any] ?? []).filter { !Self.isOurs($0) }
                var group: [String: Any] = ["hooks": [["type": "command", "command": Self.hookCommand, "timeout": 5]]]
                if event == "PreToolUse" || event == "PostToolUse" { group["matcher"] = "*" }
                groups.append(group)
                hooks[event] = groups
            }
            settings["hooks"] = hooks
            try Self.writeSettings(settings)
            connectError = nil
            if started { try? FileManager.default.createDirectory(at: Self.spool, withIntermediateDirectories: true) }
        } catch {
            connectError = "Couldn't update Claude Code's settings: \(error.localizedDescription)"
        }
        connected = Self.hooksInstalled()
    }

    /// Removes only our hooks, leaving everything else as it was.
    func disconnect() {
        do {
            var settings = try Self.readSettings()
            if var hooks = settings["hooks"] as? [String: Any] {
                for (event, value) in hooks {
                    guard let groups = value as? [Any] else { continue }
                    let kept = groups.filter { !Self.isOurs($0) }
                    hooks[event] = kept.isEmpty ? nil : kept
                }
                settings["hooks"] = hooks.isEmpty ? nil : hooks
                try Self.writeSettings(settings)
            }
            try? FileManager.default.removeItem(at: Self.hookScript)
            connectError = nil
        } catch {
            connectError = "Couldn't update Claude Code's settings: \(error.localizedDescription)"
        }
        connected = Self.hooksInstalled()
        store.removeAll()
        publish()
    }

    // MARK: Debug

    func simulate() {
        let id = "demo-\(UUID().uuidString.prefix(6))"
        let base: [String: Any] = ["session_id": id, "cwd": "/Users/demo/lagoon"]
        func send(_ after: Double, _ extra: [String: Any]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
                MainActor.assumeIsolated {
                    self?.handle(base.merging(extra) { $1 })
                    self?.publish()
                }
            }
        }
        send(0, ["hook_event_name": "UserPromptSubmit", "prompt": "Add a fade to the brightness HUD"])
        send(1.5, ["hook_event_name": "PreToolUse", "tool_name": "Read", "tool_use_id": "1",
                   "tool_input": ["file_path": "/x/HUDService.swift"]])
        send(2.5, ["hook_event_name": "PostToolUse", "tool_use_id": "1"])
        send(3, ["hook_event_name": "PreToolUse", "tool_name": "Edit", "tool_use_id": "2",
                 "tool_input": ["file_path": "/x/HUDService.swift"]])
        send(4.5, ["hook_event_name": "PostToolUse", "tool_use_id": "2"])
        send(5, ["hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_use_id": "3",
                 "tool_input": ["command": "swift build", "description": "Build the app"]])
        send(7, ["hook_event_name": "Notification", "notification_type": "permission_prompt",
                 "message": "Claude needs your permission to use Bash"])
        send(10, ["hook_event_name": "PostToolUse", "tool_use_id": "3"])
        send(12, ["hook_event_name": "Stop"])
    }
}
