import AppKit
import Combine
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
    /// The current song is in Liked Songs (Spotify) or a Favourite (Music).
    @Published private(set) var isSaved = false
    /// Without a Spotify account linked, Spotify can't be asked whether a
    /// song is liked, so this remembers the songs liked from the island.
    private var likedInSpotify = Set<String>()
    private let spotify = SpotifyAccount.shared
    private var spotifyLink: AnyCancellable?
    /// Shuffle and repeat as Spotify or Music reported them by script; these
    /// win over whatever MediaRemote says.
    private var scriptedModes: (bundleID: String, modes: PlayerModes.Modes)?
    /// Bumped on every tap of shuffle or repeat. Spotify takes a moment to
    /// apply a change and reads back the old value meanwhile, so a read
    /// that started before the latest tap is dropped.
    private var modesEpoch = 0
    private var modesConfirm: Task<Void, Never>?

    private weak var controller: IslandController?
    private let prefs = Preferences.shared
    private var backend: NowPlayingBackend?
    private var lingerTask: Task<Void, Never>?
    private var vanishTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var noArtTask: Task<Void, Never>?
    /// Ignores stale updates for a moment after an optimistic local change.
    private var optimisticUntil = Date.distantPast

    private var appObserver: NSObjectProtocol?
    private var hideInAppLink: AnyCancellable?
    private var frontApp: String?

    var isPlaying: Bool { snapshot?.isPlaying ?? false }
    var hasTrack: Bool { snapshot != nil }

    init(controller: IslandController) {
        self.controller = controller
        // Connecting or disconnecting Spotify swaps AirPlay and Save.
        spotifyLink = spotify.$isConnected.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.objectWillChange.send()
                self?.refreshSavedState()
            }
        }
        watchFrontApp()
    }

    // MARK: The player's own window

    /// While Spotify, Music or whatever's playing is in front, you can see the
    /// song there, so the island steps aside; switching away brings it back.
    private func watchFrontApp() {
        frontApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier
            MainActor.assumeIsolated {
                self?.frontApp = id
                self?.updateHiddenByPlayer()
            }
        }
        hideInAppLink = prefs.$nowPlayingHideInApp.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.updateHiddenByPlayer() }
            }
        }
    }

    private func updateHiddenByPlayer() {
        let player = snapshot?.bundleID ?? ""
        let hide = prefs.nowPlayingHideInApp && !player.isEmpty && player == frontApp
            && !Self.isBrowser(player)
        controller?.setHiddenByApp(.nowPlaying, hide)
    }

    /// A browser in front says nothing about whether the tab that's playing is
    /// the one you're looking at, so music from one stays in the island.
    private static func isBrowser(_ id: String) -> Bool {
        guard let web = URL(string: "https://example.com") else { return false }
        return NSWorkspace.shared.urlsForApplications(toOpen: web)
            .contains { Bundle(url: $0)?.bundleIdentifier == id }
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
        if let s = snapshot, PlayerModes.handles(s.bundleID) {
            let id = s.bundleID
            changeModes(PlayerModes.Modes(shuffle: mode, repeatMode: s.repeatMode ?? .off), for: id) {
                await PlayerModes.setShuffle(mode.isOn, in: id)
            }
        } else {
            send(.setShuffle(mode))
            if var s = snapshot { s.shuffle = mode; optimistic(s) }
        }
    }

    func cycleRepeat() {
        if let s = snapshot, PlayerModes.handles(s.bundleID) {
            let id = s.bundleID
            let mode = PlayerModes.nextRepeat(after: s.repeatMode ?? .off, for: id)
            changeModes(PlayerModes.Modes(shuffle: s.shuffle ?? .off, repeatMode: mode), for: id) {
                await PlayerModes.setRepeat(mode, in: id)
            }
        } else {
            let mode = (snapshot?.repeatMode ?? .off).next
            send(.setRepeat(mode))
            if var s = snapshot { s.repeatMode = mode; optimistic(s) }
        }
    }

    /// Asks Spotify or Music for its shuffle and repeat, which MediaRemote
    /// doesn't pass on reliably.
    func refreshModes() {
        guard let id = snapshot?.bundleID, PlayerModes.handles(id) else { return }
        let epoch = modesEpoch
        Task { [weak self] in
            guard let modes = await PlayerModes.read(id), let self, self.modesEpoch == epoch else { return }
            self.setModes(modes, for: id)
        }
    }

    /// Shows the change straight away, sends it, and only checks back with
    /// the player once it has had time to take it.
    private func changeModes(_ modes: PlayerModes.Modes, for id: String, send: @escaping () async -> Void) {
        modesEpoch += 1
        let epoch = modesEpoch
        setModes(modes, for: id)
        modesConfirm?.cancel()
        modesConfirm = Task { [weak self] in
            await send()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled, let self, self.modesEpoch == epoch else { return }
            self.refreshModes()
        }
    }

    private func setModes(_ modes: PlayerModes.Modes, for bundleID: String) {
        scriptedModes = (bundleID, modes)
        guard var s = snapshot, s.bundleID == bundleID,
              s.shuffle != modes.shuffle || s.repeatMode != modes.repeatMode else { return }
        s.shuffle = modes.shuffle
        s.repeatMode = modes.repeatMode
        withAnimation(Motion.small) { snapshot = s }
    }

    /// Where the Save button sends the current song, if anywhere.
    var saveDestination: SaveDestination? {
        snapshot.flatMap { SaveDestination.forPlayer($0.bundleID) }
    }

    /// Save takes AirPlay's place only where it can show what's saved:
    /// Music always, Spotify once an account is connected.
    var showsSave: Bool {
        switch saveDestination {
        case .music: return true
        case .spotify: return spotify.isConnected
        default: return false
        }
    }

    func toggleSave() {
        guard let s = snapshot, let destination = SaveDestination.forPlayer(s.bundleID) else { return }
        switch destination {
        case .spotify where spotify.isConnected:
            // Through the Web API: no keystroke, and the state is real.
            let target = !isSaved
            withAnimation(Motion.small) { isSaved = target }
            Task { [weak self, spotify] in
                var now: Bool?
                if let uri = await LibrarySave.spotifyURI(matching: s.title) {
                    _ = await spotify.setSaved(uri, target)
                    now = await spotify.isSaved(uri)
                }
                guard let self, self.snapshot?.trackKey == s.trackKey else { return }
                withAnimation(Motion.small) { self.isSaved = now ?? !target }
            }
        case .spotify:
            LibrarySave.toggleSpotifyLike()
            if likedInSpotify.remove(s.trackKey) == nil { likedInSpotify.insert(s.trackKey) }
            withAnimation(Motion.small) { isSaved = likedInSpotify.contains(s.trackKey) }
        case .music:
            let target = !isSaved
            withAnimation(Motion.small) { isSaved = target }
            LibrarySave.setMusicFavourite(target) { [weak self] result in
                guard let self, let result, self.snapshot?.trackKey == s.trackKey else { return }
                withAnimation(Motion.small) { self.isSaved = result }
            }
        case .findInSpotify, .findInMusic:
            LibrarySave.find(s, in: destination)
            controller?.collapse()
        }
    }

    /// Asks again whether the current song is saved (the player opening:
    /// it may have been liked in Spotify or Music meanwhile).
    func refreshSavedState() {
        if let s = snapshot { refreshSaved(for: s, newSong: false) }
    }

    private func refreshSaved(for s: NowPlayingSnapshot, newSong: Bool = true) {
        if newSong {
            isSaved = s.bundleID == SaveDestination.spotifyID && likedInSpotify.contains(s.trackKey)
        }
        switch s.bundleID {
        case SaveDestination.spotifyID where spotify.isConnected:
            Task { [weak self, spotify] in
                guard let uri = await LibrarySave.spotifyURI(matching: s.title),
                      let saved = await spotify.isSaved(uri),
                      let self, self.snapshot?.trackKey == s.trackKey else { return }
                withAnimation(Motion.small) { self.isSaved = saved }
            }
        case SaveDestination.musicID:
            LibrarySave.musicFavourite { [weak self] result in
                guard let self, self.snapshot?.trackKey == s.trackKey else { return }
                withAnimation(Motion.small) { self.isSaved = result ?? false }
            }
        default:
            break
        }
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

    private func apply(_ incoming: NowPlayingSnapshot?) {
        guard var new = incoming else {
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
                self.updateHiddenByPlayer()
            }
            return
        }
        vanishTask?.cancel()
        if let m = scriptedModes, m.bundleID == new.bundleID {
            new.shuffle = m.modes.shuffle
            new.repeatMode = m.modes.repeatMode
        }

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
        let newSong = old?.trackKey != new.trackKey || old?.bundleID != new.bundleID
        if stored != snapshot { snapshot = stored }
        // Before the activity is registered, so it doesn't flash up first.
        if old?.bundleID != new.bundleID { updateHiddenByPlayer() }
        if newSong {
            refreshSaved(for: new)
            refreshModes()
        }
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
