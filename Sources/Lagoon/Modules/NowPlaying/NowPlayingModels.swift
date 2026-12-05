import Foundation

/// One reading of the system's now playing state, from either backend.
struct NowPlayingSnapshot: Equatable {
    var title: String
    var artist: String
    var album: String
    /// Bundle ID of the app playing (the parent app for browser tabs).
    var bundleID: String
    var duration: TimeInterval?
    /// Elapsed time *at* `timestamp`; extrapolate with `rate` while playing.
    var elapsed: TimeInterval
    var timestamp: Date
    var rate: Double
    var isPlaying: Bool
    var shuffle: ShuffleMode?
    var repeatMode: RepeatMode?
    /// Changes whenever the artwork changes (even if `artwork` is nil because
    /// the backend only sends the bytes once).
    var artworkID: String?
    /// New artwork bytes, present only when they changed.
    var artwork: Data?

    /// Same song? (Used to decide when to show the "track changed" peek.)
    var trackKey: String { "\(title)\u{1F}\(artist)\u{1F}\(album)" }

    func elapsed(at date: Date) -> TimeInterval {
        guard isPlaying else { return clamp(elapsed) }
        let r = rate > 0 ? rate : 1
        return clamp(elapsed + date.timeIntervalSince(timestamp) * r)
    }

    private func clamp(_ t: TimeInterval) -> TimeInterval {
        guard let duration, duration > 0 else { return max(0, t) }
        return min(max(0, t), duration)
    }

    static func == (a: Self, b: Self) -> Bool {
        a.trackKey == b.trackKey && a.bundleID == b.bundleID && a.duration == b.duration
            && a.elapsed == b.elapsed && a.timestamp == b.timestamp && a.rate == b.rate
            && a.isPlaying == b.isPlaying && a.shuffle == b.shuffle && a.repeatMode == b.repeatMode
            && a.artworkID == b.artworkID
    }
}

/// MediaRemote's values (MRMediaRemoteShuffleMode).
enum ShuffleMode: Int {
    case off = 1, albums = 2, songs = 3
    var isOn: Bool { self != .off }
}

/// MediaRemote's values (MRMediaRemoteRepeatMode).
enum RepeatMode: Int {
    case off = 1, one = 2, all = 3

    /// Off → All → One → Off, like Music.
    var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

enum MediaCommand: Equatable {
    case play, pause, togglePlayPause, next, previous
    case seek(TimeInterval)
    case setShuffle(ShuffleMode)
    case setRepeat(RepeatMode)
}

/// A source of now playing information.
@MainActor
protocol NowPlayingBackend: AnyObject {
    /// Called with every change; nil means nothing is playing.
    var onUpdate: ((NowPlayingSnapshot?) -> Void)? { get set }
    /// The backend gave up (e.g. MediaRemote unavailable); switch to another.
    var onFailure: (() -> Void)? { get set }
    var name: String { get }
    func start()
    func stop()
    func send(_ command: MediaCommand)
}
