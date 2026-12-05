import Foundation

/// Claude Code's own record of what each reply cost, read from the session
/// transcripts in ~/.claude/projects. Every Claude Code session writes one,
/// including those in the Claude app, so this sees usage the status line
/// never reports.
///
/// Reads only what's new since the last pass, so after the first read a pass
/// costs little more than listing the folder.
final class TranscriptUsageScanner: @unchecked Sendable {
    struct Entry {
        var date: Date
        /// API-price-weighted size of the reply, in arbitrary units. Plan
        /// limits are roughly cost-based, so this tracks them better than raw
        /// tokens.
        var cost: Double
        var tokens: Int
    }

    /// How far back to keep replies: a week plus a day of slack.
    static let horizon: TimeInterval = 8 * 24 * 3600

    private let queue = DispatchQueue(label: "lagoon.transcript-usage", qos: .utility)
    private let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/projects")
    private var offsets: [String: UInt64] = [:]
    private var entries: [Entry] = []
    /// Message IDs already counted, so resumed or forked sessions that copy
    /// earlier replies into a new file don't count them twice.
    private var seen: [String: Date] = [:]
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    /// Reads anything new, then hands back every reply in the horizon (oldest
    /// first) and when the pass started.
    func scan(_ done: @escaping @Sendable ([Entry], Date) -> Void) {
        queue.async { [self] in
            let started = Date()
            pass(now: started)
            let out = entries
            DispatchQueue.main.async { done(out, started) }
        }
    }

    private func pass(now: Date) {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-Self.horizon)
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                         options: [.skipsHiddenFiles]) else { return }
        var added = false
        var live = Set<String>()
        for case let url as URL in walker where url.pathExtension == "jsonl" {
            guard let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
                  let modified = v.contentModificationDate, modified >= cutoff,
                  let size = v.fileSize.map(UInt64.init) else { continue }
            let path = url.path
            live.insert(path)
            var start = offsets[path] ?? 0
            if size < start { start = 0 }  // rewritten
            guard size > start else { continue }
            if let end = read(url, from: start, cutoff: cutoff, added: &added) { offsets[path] = end }
        }
        offsets = offsets.filter { live.contains($0.key) }
        entries.removeAll { $0.date < cutoff }
        seen = seen.filter { $0.value >= cutoff }
        if added { entries.sort { $0.date < $1.date } }
    }

    /// Reads complete lines from `start` in chunks, and returns where the
    /// last complete line ends.
    private func read(_ url: URL, from start: UInt64, cutoff: Date, added: inout Bool) -> UInt64? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do { try handle.seek(toOffset: start) } catch { return nil }
        var offset = start
        var carry = Data()
        while true {
            // Parsed JSON is autoreleased; drain it per chunk so a first read
            // of a big week doesn't hold it all at once.
            let more: Bool = autoreleasepool {
            guard let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty else { return false }
            carry.append(chunk)
            guard let lastNewline = carry.lastIndex(of: 0x0A) else { return true }
            let complete = carry[carry.startIndex...lastNewline]
            for line in complete.split(separator: 0x0A, omittingEmptySubsequences: true) {
                if let e = entry(Data(line), cutoff: cutoff) { entries.append(e); added = true }
            }
            offset += UInt64(complete.count)
            carry = Data(carry[(lastNewline + 1)...])
            return true
            }
            if !more { break }
        }
        return offset
    }

    private static let usageKey = Data("\"usage\"".utf8)
    private static let assistantKey = Data("\"assistant\"".utf8)

    private func entry(_ line: Data, cutoff: Date) -> Entry? {
        // Most lines are prompts and tool output; skip them unparsed.
        guard line.range(of: Self.usageKey) != nil, line.range(of: Self.assistantKey) != nil,
              let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              json["type"] as? String == "assistant",
              let message = json["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let stamp = json["timestamp"] as? String,
              let date = iso.date(from: stamp), date >= cutoff else { return nil }
        let id = (message["id"] as? String) ?? (json["requestId"] as? String) ?? (json["uuid"] as? String) ?? stamp
        guard seen[id] == nil else { return nil }
        func n(_ any: Any?) -> Double { (any as? NSNumber)?.doubleValue ?? 0 }
        let input = n(usage["input_tokens"]), output = n(usage["output_tokens"])
        let read = n(usage["cache_read_input_tokens"])
        let creation = usage["cache_creation"] as? [String: Any]
        var write5m = n(creation?["ephemeral_5m_input_tokens"]), write1h = n(creation?["ephemeral_1h_input_tokens"])
        if creation == nil { write5m = n(usage["cache_creation_input_tokens"]); write1h = 0 }
        let tokens = input + output + write5m + write1h
        guard tokens + read > 0 else { return nil }
        seen[id] = date
        // Relative API prices: input 1, output 5, cache writes 1.25 / 2,
        // cache reads 0.1, scaled by the model's tier.
        let units = input + 5 * output + 1.25 * write5m + 2 * write1h + 0.1 * read
        let cost = units * Self.tier(message["model"] as? String ?? "") / 1_000_000
        return Entry(date: date, cost: cost, tokens: Int(tokens))
    }

    private static func tier(_ model: String) -> Double {
        let m = model.lowercased()
        if m.contains("haiku") { return 1 }
        if m.contains("sonnet") { return 3 }
        return 5  // Opus, Fable and anything newer
    }
}
