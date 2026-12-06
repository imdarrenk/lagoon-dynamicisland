import AppKit
import Carbon.HIToolbox

/// Where the Save button puts the current song. Spotify comes first: a song
/// playing in Spotify goes to Liked Songs, one in Music becomes a Favourite,
/// and one playing anywhere else is looked up in Spotify (or Music, if
/// Spotify isn't installed) so it can be saved there.
enum SaveDestination: Equatable {
    case spotify
    case music
    case findInSpotify
    case findInMusic

    static let spotifyID = "com.spotify.client"
    static let musicID = "com.apple.Music"

    static func forPlayer(_ bundleID: String) -> SaveDestination? {
        switch bundleID {
        case spotifyID: return .spotify
        case musicID: return .music
        default:
            if installed(spotifyID) { return .findInSpotify }
            if installed(musicID) { return .findInMusic }
            return nil
        }
    }

    private static func installed(_ id: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
    }

    func label(saved: Bool) -> String {
        switch self {
        case .spotify: saved ? "Remove from Liked Songs" : "Save to Liked Songs"
        case .music: saved ? "Remove from Favourites" : "Favourite"
        case .findInSpotify: "Find in Spotify"
        case .findInMusic: "Find in Music"
        }
    }
}

/// The work behind the Save button.
@MainActor
enum LibrarySave {
    private static let scriptQueue = DispatchQueue(label: "app.lagoon.library-save", qos: .userInitiated)

    // MARK: Spotify

    /// Spotify can't be asked to like a song by script, so this presses its
    /// own Like shortcut (⌥⇧B): Spotify comes forward for a moment, then
    /// whatever was in front before returns. The shortcut toggles, like the
    /// heart in Spotify.
    static func toggleSpotifyLike() {
        guard let spotify = NSRunningApplication.runningApplications(withBundleIdentifier: SaveDestination.spotifyID).first,
              let url = spotify.bundleURL else { return }
        let previous = NSWorkspace.shared.frontmostApplication
        let wasHidden = spotify.isHidden
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            Task { @MainActor in
                for _ in 0..<40 where !spotify.isActive {
                    try? await Task.sleep(nanoseconds: 25_000_000)
                }
                guard spotify.isActive else { return }
                try? await Task.sleep(nanoseconds: 80_000_000)
                press(CGKeyCode(kVK_ANSI_B), flags: [.maskAlternate, .maskShift])
                try? await Task.sleep(nanoseconds: 150_000_000)
                if wasHidden {
                    spotify.hide()
                } else if let previous, previous != spotify, let back = previous.bundleURL {
                    let quiet = NSWorkspace.OpenConfiguration()
                    quiet.activates = true
                    NSWorkspace.shared.openApplication(at: back, configuration: quiet, completionHandler: nil)
                }
            }
        }
    }

    /// The Spotify URI of the song Spotify is playing, if it's the one
    /// titled `title` (the island may be a beat ahead of Spotify's script).
    static func spotifyURI(matching title: String) async -> String? {
        let out = await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            scriptQueue.async {
                var error: NSDictionary?
                let result = NSAppleScript(source: """
                tell application "Spotify"
                    if not running then return ""
                    return (id of current track) & linefeed & (name of current track)
                end tell
                """)?.executeAndReturnError(&error)
                c.resume(returning: error == nil ? result?.stringValue : nil)
            }
        }
        let parts = (out ?? "").components(separatedBy: "\n")
        guard parts.count >= 2, parts[0].hasPrefix("spotify:track:") || parts[0].hasPrefix("spotify:episode:"),
              parts.dropFirst().joined(separator: "\n") == title else { return nil }
        return parts[0]
    }

    private static func press(_ key: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Music

    /// Whether Music's current song is a Favourite (nil if Music can't say,
    /// e.g. for a radio stream).
    static func musicFavourite(_ done: @escaping @MainActor (Bool?) -> Void) {
        run("tell application \"Music\" to get favorited of current track", done)
    }

    /// Favourites (or un-favourites) Music's current song. A Favourite is
    /// added to the library too. Hands back the state Music reports after.
    static func setMusicFavourite(_ on: Bool, _ done: @escaping @MainActor (Bool?) -> Void) {
        run("""
        tell application "Music"
            set favorited of current track to \(on)
            return favorited of current track
        end tell
        """, done)
    }

    // MARK: Elsewhere

    /// Opens a search for the song in Spotify or Music.
    static func find(_ s: NowPlayingSnapshot, in destination: SaveDestination) {
        let query = [s.title, s.artist].filter { !$0.isEmpty }.joined(separator: " ")
        guard let term = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return }
        let link = destination == .findInMusic
            ? "music://music.apple.com/search?term=\(term)"
            : "spotify:search:\(term)"
        if let url = URL(string: link) { NSWorkspace.shared.open(url) }
    }

    // MARK: Scripting

    private static func run(_ source: String, _ done: @escaping @MainActor (Bool?) -> Void) {
        scriptQueue.async {
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            let value = error == nil ? result?.booleanValue : nil
            DispatchQueue.main.async { MainActor.assumeIsolated { done(value) } }
        }
    }
}
