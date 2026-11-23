import Foundation

/// Now playing via the private MediaRemote framework, reached through
/// `/usr/bin/perl` loading `MediaRemoteBridge.dylib` (see Bridge/).
///
/// PRIVATE API RISK: MediaRemote is undocumented, and since macOS 15.4 it
/// only answers Apple-entitled processes. Perl qualifies because it is an
/// Apple platform binary. A future macOS can close this; when the bridge
/// fails repeatedly, `onFailure` hands over to the AppleScript backend.
///
/// Cost: one sleeping perl process (~6 MB). It is event driven: it writes a
/// line only when something changes, and exits when the app quits (stdin EOF).
@MainActor
final class MediaRemoteBackend: NowPlayingBackend {
    var onUpdate: ((NowPlayingSnapshot?) -> Void)?
    var onFailure: (() -> Void)?
    let name = "MediaRemote"

    private var process: Process?
    private var input: FileHandle?
    private lazy var parser = BridgeLineParser { [weak self] in self?.handle($0) }
    private var crashes = 0
    private var stopped = false
    private var receivedData = false

    static var isAvailable: Bool { resources != nil }

    private static var resources: (script: URL, dylib: URL)? {
        let bundle = Bundle.main
        guard let script = bundle.url(forResource: "mediaremote", withExtension: "pl"),
              let frameworks = bundle.privateFrameworksURL else { return nil }
        let dylib = frameworks.appendingPathComponent("MediaRemoteBridge.dylib")
        guard FileManager.default.fileExists(atPath: dylib.path),
              FileManager.default.isExecutableFile(atPath: "/usr/bin/perl") else { return nil }
        return (script, dylib)
    }

    func start() {
        stopped = false
        launch()
    }

    func stop() {
        stopped = true
        try? input?.close()
        process?.terminate()
        process = nil
        input = nil
    }

    func send(_ command: MediaCommand) {
        let line: String
        switch command {
        case .play: line = "play"
        case .pause: line = "pause"
        case .togglePlayPause: line = "toggle"
        case .next: line = "next"
        case .previous: line = "prev"
        case .seek(let t): line = "seek \(t)"
        case .setShuffle(let m): line = "shuffle \(m.rawValue)"
        case .setRepeat(let m): line = "repeat \(m.rawValue)"
        }
        input?.write(Data((line + "\n").utf8))
    }

    // MARK: Process

    private func launch() {
        guard let res = Self.resources else {
            onFailure?()
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [res.script.path, res.dylib.path]
        let out = Pipe()
        let inp = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = FileHandle.nullDevice

        let parser = self.parser
        out.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            parser.feed(chunk)
        }
        p.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            Task { @MainActor in self?.processEnded(status: status) }
        }

        do {
            try p.run()
            process = p
            input = inp.fileHandleForWriting
        } catch {
            onFailure?()
        }
    }

    private func handle(_ message: BridgeMessage) {
        receivedData = true
        switch message {
        case .ready: crashes = 0
        case .none: onUpdate?(nil)
        case .nowPlaying(let snapshot): onUpdate?(snapshot)
        }
    }

    private func processEnded(status: Int32) {
        process = nil
        input = nil
        guard !stopped else { return }
        // Exit 2 = MediaRemote refused us. Repeated crashes = give up too.
        crashes += 1
        if status == 2 || crashes > 3 || !receivedData {
            onUpdate?(nil)
            onFailure?()
            return
        }
        let delay = Double(crashes) * 1.5
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !self.stopped else { return }
            self.launch()
        }
    }

}

/// Splits the bridge's stdout into JSON lines and decodes them. Lives on its
/// own serial queue so ~1 MB artwork lines never touch the main thread.
private final class BridgeLineParser: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.dynamiclake.nowplaying.parse", qos: .userInitiated)
    private var buffer = Data()  // touched only on `queue`
    private let deliver: @MainActor (BridgeMessage) -> Void

    init(deliver: @escaping @MainActor (BridgeMessage) -> Void) { self.deliver = deliver }

    func feed(_ chunk: Data) {
        queue.async { [self] in
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                guard let message = BridgeMessage(json: Data(line)) else { continue }
                let deliver = self.deliver
                DispatchQueue.main.async { MainActor.assumeIsolated { deliver(message) } }
            }
        }
    }
}

enum BridgeMessage: @unchecked Sendable {
    case ready
    case none
    case nowPlaying(NowPlayingSnapshot)

    init?(json: Data) {
        guard let o = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let type = o["type"] as? String else { return nil }
        switch type {
        case "ready": self = .ready
        case "none": self = .none
        case "np":
            func num(_ k: String) -> Double? { (o[k] as? NSNumber)?.doubleValue }
            let title = o["title"] as? String ?? ""
            guard !title.isEmpty else { self = .none; return }
            let art = (o["art"] as? String).flatMap { Data(base64Encoded: $0) }
            self = .nowPlaying(NowPlayingSnapshot(
                title: title,
                artist: o["artist"] as? String ?? "",
                album: o["album"] as? String ?? "",
                bundleID: o["bundle"] as? String ?? "",
                duration: num("duration").flatMap { $0 > 0 ? $0 : nil },
                elapsed: num("elapsed") ?? 0,
                timestamp: num("timestamp").map(Date.init(timeIntervalSince1970:)) ?? Date(),
                rate: num("rate") ?? 0,
                isPlaying: (o["playing"] as? NSNumber)?.boolValue ?? false,
                shuffle: num("shuffle").flatMap { ShuffleMode(rawValue: Int($0)) },
                repeatMode: num("repeat").flatMap { RepeatMode(rawValue: Int($0)) },
                artworkID: o["artHash"] as? String,
                artwork: art
            ))
        default: return nil
        }
    }
}
