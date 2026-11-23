import AppKit

/// Fallback for when MediaRemote is unavailable: Apple Music and Spotify only.
///
/// Event driven: both apps post a distributed notification on every change,
/// so nothing is polled. AppleScript is used only to fill in what those
/// notifications lack (position, artwork) and to send commands. Needs the
/// Automation permission for each app (macOS asks the first time).
@MainActor
final class AppleScriptBackend: NowPlayingBackend {
    var onUpdate: ((NowPlayingSnapshot?) -> Void)?
    var onFailure: (() -> Void)?
    let name = "AppleScript"

    private enum Player: String, CaseIterable {
        case music = "com.apple.Music"
        case spotify = "com.spotify.client"

        var appName: String { self == .music ? "Music" : "Spotify" }
        var notification: Notification.Name {
            Notification.Name(self == .music ? "com.apple.Music.playerInfo" : "com.spotify.client.PlaybackStateChanged")
        }
        var isRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: rawValue).isEmpty }
    }

    private var observers: [NSObjectProtocol] = []
    private var current: Player?
    private var snapshot: NowPlayingSnapshot?
    private var artworkKey: String?
    private let scriptQueue = DispatchQueue(label: "app.dynamiclake.applescript", qos: .userInitiated)

    func start() {
        let center = DistributedNotificationCenter.default()
        for player in Player.allCases {
            observers.append(center.addObserver(forName: player.notification, object: nil, queue: .main) { [weak self] note in
                let info = note.userInfo ?? [:]
                MainActor.assumeIsolated { self?.received(info, from: player) }
            })
        }
        // Pick up whatever is already playing (never launches a player).
        for player in Player.allCases where player.isRunning {
            refresh(player)
        }
    }

    func stop() {
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers.removeAll()
    }

    func send(_ command: MediaCommand) {
        guard let player = current ?? Player.allCases.first(where: \.isRunning) else { return }
        let app = player.appName
        let body: String
        switch command {
        case .play: body = "play"
        case .pause: body = "pause"
        case .togglePlayPause: body = "playpause"
        case .next: body = "next track"
        case .previous: body = "previous track"
        case .seek(let t): body = "set player position to \(t)"
        case .setShuffle(let m):
            body = player == .music ? "set shuffle enabled to \(m.isOn)" : "set shuffling to \(m.isOn)"
        case .setRepeat(let m):
            if player == .music {
                body = "set song repeat to " + (m == .off ? "off" : m == .one ? "one" : "all")
            } else {
                body = "set repeating to \(m != .off)"
            }
        }
        run("tell application \"\(app)\" to \(body)") { [weak self] _ in self?.refresh(player) }
    }

    // MARK: Updates

    private func received(_ info: [AnyHashable: Any], from player: Player) {
        let state = info["Player State"] as? String ?? ""
        if state == "Stopped" {
            if current == player {
                current = nil
                snapshot = nil
                onUpdate?(nil)
            }
            return
        }
        // Prefer the player that is actually playing.
        if state == "Playing" || current == nil || current == player {
            current = player
            refresh(player)
        }
    }

    /// Reads the full state with one script per update.
    private func refresh(_ player: Player) {
        guard player.isRunning else { return }
        let app = player.appName
        let fields = player == .music
            ? "shuffle enabled, song repeat as text"
            : "shuffling, repeating"
        let script = """
        tell application "\(app)"
            if player state is stopped then return {"stopped"}
            set t to current track
            return {player state as text, name of t, artist of t, album of t, duration of t, player position, \(fields)}
        end tell
        """
        run(script) { [weak self] result in
            guard let self, let result, result.numberOfItems >= 6 else { return }
            func item(_ i: Int) -> NSAppleEventDescriptor? { result.atIndex(i) }
            let state = item(1)?.stringValue ?? ""
            guard state != "stopped" else { return }
            var duration = item(5)?.doubleValue ?? 0
            if player == .spotify { duration /= 1000 }  // Spotify reports milliseconds

            var shuffle: ShuffleMode?
            var repeatMode: RepeatMode?
            if result.numberOfItems >= 8 {
                shuffle = (item(7)?.booleanValue ?? false) ? .songs : .off
                if player == .music {
                    switch item(8)?.stringValue {
                    case "one": repeatMode = .one
                    case "all": repeatMode = .all
                    default: repeatMode = .off
                    }
                } else {
                    repeatMode = (item(8)?.booleanValue ?? false) ? .all : .off
                }
            }

            let title = item(2)?.stringValue ?? ""
            let artist = item(3)?.stringValue ?? ""
            let album = item(4)?.stringValue ?? ""
            let key = "\(player.rawValue)|\(title)|\(artist)|\(album)"
            let playing = state == "playing"

            var snap = NowPlayingSnapshot(
                title: title, artist: artist, album: album, bundleID: player.rawValue,
                duration: duration > 0 ? duration : nil,
                elapsed: item(6)?.doubleValue ?? 0, timestamp: Date(),
                rate: playing ? 1 : 0, isPlaying: playing,
                shuffle: shuffle, repeatMode: repeatMode,
                artworkID: key, artwork: nil)
            if key != self.artworkKey {
                self.artworkKey = key
                self.fetchArtwork(player, key: key)
            }
            snap.artwork = nil
            self.snapshot = snap
            self.onUpdate?(snap)
        }
    }

    private func fetchArtwork(_ player: Player, key: String) {
        switch player {
        case .music:
            run("tell application \"Music\" to get raw data of artwork 1 of current track") { [weak self] d in
                guard let data = d?.data, !data.isEmpty else { return }
                self?.deliverArtwork(data, key: key)
            }
        case .spotify:
            run("tell application \"Spotify\" to artwork url of current track") { [weak self] d in
                guard let s = d?.stringValue, let url = URL(string: s), url.scheme == "https" else { return }
                Task { @MainActor [weak self] in
                    guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
                    self?.deliverArtwork(data, key: key)
                }
            }
        }
    }

    private func deliverArtwork(_ data: Data, key: String) {
        guard var snap = snapshot, artworkKey == key else { return }
        snap.artwork = data
        onUpdate?(snap)
    }

    // MARK: Scripting

    /// NSAppleScript is not thread safe, so every script runs on one serial queue.
    private func run(_ source: String, completion: @escaping @MainActor (NSAppleEventDescriptor?) -> Void) {
        scriptQueue.async {
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            let box = UncheckedBox(result)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(box.value) } }
        }
    }
}

private struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
