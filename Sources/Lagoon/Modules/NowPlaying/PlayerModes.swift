import AppKit

/// Shuffle and repeat for Spotify and Music, through AppleScript.
///
/// MediaRemote's set-repeat and set-shuffle reach Music but Spotify ignores
/// them, and neither app reports its modes through MediaRemote reliably, so
/// for these two the app itself is asked and told directly.
@MainActor
enum PlayerModes {
    struct Modes: Equatable {
        var shuffle: ShuffleMode
        var repeatMode: RepeatMode
    }

    private static let scriptQueue = DispatchQueue(label: "app.lagoon.player-modes", qos: .userInitiated)

    static func handles(_ bundleID: String) -> Bool {
        bundleID == SaveDestination.spotifyID || bundleID == SaveDestination.musicID
    }

    /// Spotify's scripting only knows repeat on or off; Repeat One goes
    /// through the connected Spotify account, so without one it's skipped.
    static func nextRepeat(after mode: RepeatMode, for bundleID: String) -> RepeatMode {
        guard bundleID == SaveDestination.spotifyID, !SpotifyAccount.shared.canControlPlayback else { return mode.next }
        return mode == .off ? .all : .off
    }

    static func read(_ bundleID: String) async -> Modes? {
        let isMusic = bundleID == SaveDestination.musicID
        let source = isMusic
            ? "tell application \"Music\" to if it is running then return {shuffle enabled, song repeat as text}"
            : "tell application \"Spotify\" to if it is running then return {shuffling, repeating}"
        guard let result = await run(source), result.numberOfItems >= 2 else { return nil }
        let shuffle: ShuffleMode = (result.atIndex(1)?.booleanValue ?? false) ? .songs : .off
        let repeatMode: RepeatMode
        if isMusic {
            switch result.atIndex(2)?.stringValue {
            case "one": repeatMode = .one
            case "all": repeatMode = .all
            default: repeatMode = .off
            }
        } else if result.atIndex(2)?.booleanValue ?? false {
            // On: ask the account whether it's all or one.
            repeatMode = await SpotifyAccount.shared.repeatMode() ?? .all
        } else {
            repeatMode = .off
        }
        return Modes(shuffle: shuffle, repeatMode: repeatMode)
    }

    static func setRepeat(_ mode: RepeatMode, in bundleID: String) async {
        if bundleID == SaveDestination.musicID {
            let value = mode == .off ? "off" : mode == .one ? "one" : "all"
            _ = await run("tell application \"Music\" to if it is running then set song repeat to \(value)")
        } else if await SpotifyAccount.shared.setRepeat(mode) {
            return
        } else {
            _ = await run("tell application \"Spotify\" to if it is running then set repeating to \(mode != .off)")
        }
    }

    static func setShuffle(_ on: Bool, in bundleID: String) async {
        let app = bundleID == SaveDestination.musicID ? "Music" : "Spotify"
        let property = bundleID == SaveDestination.musicID ? "shuffle enabled" : "shuffling"
        _ = await run("tell application \"\(app)\" to if it is running then set \(property) to \(on)")
    }

    private static func run(_ source: String) async -> NSAppleEventDescriptor? {
        await withCheckedContinuation { (c: CheckedContinuation<NSAppleEventDescriptor?, Never>) in
            scriptQueue.async {
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                c.resume(returning: error == nil ? result : nil)
            }
        }
    }
}
