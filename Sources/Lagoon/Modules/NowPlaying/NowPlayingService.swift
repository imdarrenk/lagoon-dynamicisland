import AppKit
import SwiftUI

/// View model for Now Playing. Picks a backend (MediaRemote, else
/// AppleScript), turns its snapshots into published state, processes
/// artwork, and registers / removes the `.nowPlaying` activity, including the
/// "track changed" peek.
@MainActor
final class NowPlayingService: ObservableObject {
    @Published private(set) var snapshot: NowPlayingSnapshot?
    @Published private(set) var artwork: NSImage?
    /// Identifies the artwork currently shown; views key their transitions on it.
    @Published private(set) var artworkID: String?
    /// No artwork: the waveform and controls take the placeholder tile's
    /// greys (lifted a little so they still read on black) instead of a colour
    /// that would belong to no cover.
    static let placeholderAccent = Color(white: 0.62)
    static let placeholderAccent2 = Color(white: 0.4)

    @Published private(set) var accent: Color = NowPlayingService.placeholderAccent
    /// Second album colour, for the visualiser gradient.
    @Published private(set) var accent2: Color = NowPlayingService.placeholderAccent2
    @Published private(set) var backendName = ""

    private weak var controller: IslandController?
    private let prefs = Preferences.shared
    private var backend: NowPlayingBackend?
    private var lingerTask: Task<Void, Never>?
    private var vanishTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var noArtTask: Task<Void, Never>?
    /// Ignores stale updates for a moment after an optimistic local change.
    private var optimisticUntil = Date.distantPast

    var isPlaying: Bool { snapshot?.isPlaying ?? false }
    var hasTrack: Bool { snapshot != nil }

    init(controller: IslandController) {
        self.controller = controller
    }

    func start() {
        guard prefs.nowPlayingEnabled else { return }
        use(MediaRemoteBackend.isAvailable ? MediaRemoteBackend() : AppleScriptBackend())
    }

    func stop() {
        backend?.stop()
        backend = nil
        apply(nil)
    }

    private func use(_ b: NowPlayingBackend) {
        backend?.stop()
        backend = b
        backendName = b.name
        islandLog.info("now playing backend: \(b.name, privacy: .public)")
        b.onUpdate = { [weak self] in self?.apply($0) }
        b.onFailure = { [weak self, weak b] in
            guard let self, b is MediaRemoteBackend else { return }
            self.use(AppleScriptBackend())
        }
        b.start()
    }

    // MARK: Commands

    func togglePlayPause() {
        send(.togglePlayPause)
        // Flip immediately so the symbol morphs on click, not ~100 ms later.
        if var s = snapshot {
            s.elapsed = s.elapsed(at: Date())
            s.timestamp = Date()
            s.isPlaying.toggle()
            optimistic(s)
        }
    }

    func next() { send(.next) }
    func previous() { send(.previous) }

    func seek(to t: TimeInterval) {
        send(.seek(t))
        if var s = snapshot {
            s.elapsed = t
            s.timestamp = Date()
            optimistic(s)
        }
    }

    func toggleShuffle() {
        let on = snapshot?.shuffle?.isOn ?? false
        let mode: ShuffleMode = on ? .off : .songs
        send(.setShuffle(mode))
        if var s = snapshot { s.shuffle = mode; optimistic(s) }
    }

    func cycleRepeat() {
        let mode = (snapshot?.repeatMode ?? .off).next
        send(.setRepeat(mode))
        if var s = snapshot { s.repeatMode = mode; optimistic(s) }
    }

    func openSourceApp() {
        guard let id = snapshot?.bundleID, !id.isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
        controller?.collapse()
    }

    var sourceAppIcon: NSImage? {
        guard let id = snapshot?.bundleID, !id.isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private func send(_ c: MediaCommand) {
        backend?.send(c)
    }

    private func optimistic(_ s: NowPlayingSnapshot) {
        optimisticUntil = Date().addingTimeInterval(0.6)
        withAnimation(Motion.small) { snapshot = s }
        updateActivity(for: s)
    }

    // MARK: Updates

    private func apply(_ new: NowPlayingSnapshot?) {
        guard let new else {
            // Players briefly report "nothing" between tracks; wait a moment.
            vanishTask?.cancel()
            vanishTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, !Task.isCancelled else { return }
                self.snapshot = nil
                self.artwork = nil
                self.artworkID = nil
                // A later track with no art must not inherit this cover's colour.
                self.accent = Self.placeholderAccent
                self.accent2 = Self.placeholderAccent2
                self.controller?.remove(.nowPlaying)
            }
            return
        }
        vanishTask?.cancel()

        // A stale echo right after an optimistic change would flicker the UI.
        if Date() < optimisticUntil, let cur = snapshot, cur.trackKey == new.trackKey,
           cur.isPlaying != new.isPlaying {
            return
        }

        let old = snapshot
        let trackChanged = old != nil && old?.trackKey != new.trackKey
        if old?.trackKey != new.trackKey || old?.isPlaying != new.isPlaying {
            islandLog.info("track playing=\(new.isPlaying, privacy: .public) app=\(new.bundleID, privacy: .public) art=\(new.artwork != nil, privacy: .public)")
        }

        if let data = new.artwork {
            noArtTask?.cancel()
            noArtTask = nil
            processArtwork(data, id: new.artworkID ?? new.trackKey)
        } else if new.artworkID == nil, artworkID != nil, trackChanged {
            // Players usually send the new title first and its cover a moment
            // later. Keep the old cover until then; only a track that really
            // has no art falls back to the placeholder.
            noArtTask?.cancel()
            let key = new.trackKey
            noArtTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled, self.snapshot?.trackKey == key else { return }
                self.artworkTask?.cancel()
                withAnimation(Motion.expand) {
                    self.artwork = nil
                    self.artworkID = nil
                    self.accent = Self.placeholderAccent
                    self.accent2 = Self.placeholderAccent2
                }
            }
        }

        var stored = new
        stored.artwork = nil  // don't keep megabytes of bytes around
        if stored != snapshot { snapshot = stored }
        updateActivity(for: new)
        // Tucked away: a new track, or playing again after a pause, brings
        // the music back out.
        if new.isPlaying, trackChanged || old?.isPlaying == false {
            controller?.surface(.nowPlaying)
        }

    }

    /// The muted players changed: show or hide the current one to match.
    func applyMutedPlayers() {
        if let snapshot { updateActivity(for: snapshot) }
    }

    /// Right-click "Don't Show Music from …".
    func muteCurrentPlayer() {
        guard let id = snapshot?.bundleID, !id.isEmpty, !prefs.mutedPlayers.contains(id) else { return }
        prefs.mutedPlayers.append(id)
        applyMutedPlayers()
    }

    private func processArtwork(_ data: Data, id: String) {
        artworkTask?.cancel()
        artworkTask = Task { @MainActor [weak self] in
            let processed = await Task.detached(priority: .userInitiated) {
                ProcessedArtwork.make(from: data)
            }.value
            guard let self, !Task.isCancelled, let processed else { return }
            withAnimation(Motion.expand) {
                self.artwork = processed.image
                self.artworkID = id
                self.accent = Color(nsColor: processed.accent)
                self.accent2 = Color(nsColor: processed.secondary)
            }
        }
    }

    /// Playing: the island shows it. Paused: it lingers, then leaves.
    private func updateActivity(for s: NowPlayingSnapshot) {
        guard let controller else { return }
        // "Don't Show Music from …": that player never takes the island.
        if prefs.mutedPlayers.contains(s.bundleID) {
            lingerTask?.cancel()
            lingerTask = nil
            controller.remove(.nowPlaying)
            return
        }
        if s.isPlaying {
            lingerTask?.cancel()
            lingerTask = nil
            controller.register(Activity(id: .nowPlaying, priority: .nowPlaying))
        } else if controller.isActive(.nowPlaying), lingerTask == nil {
            let linger = prefs.pausedLinger
            lingerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(linger * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.lingerTask = nil
                if !self.isPlaying { self.controller?.remove(.nowPlaying) }
            }
        }
    }
}
