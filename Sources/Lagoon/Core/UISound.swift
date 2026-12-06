import AVFoundation
import Foundation

/// A short interface sound, loaded once and rewound on every play, so rapid
/// repeats (holding a volume key) each sound. `NSSound` would drop a play
/// that lands right after `stop()`. Nothing runs between plays.
@MainActor
final class UISound {
    private let player: AVAudioPlayer

    init?(contentsOf url: URL) {
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return nil }
        player = p
        player.prepareToPlay()
    }

    init?(data: Data) {
        guard let p = try? AVAudioPlayer(data: data) else { return nil }
        player = p
        player.prepareToPlay()
    }

    var duration: TimeInterval { player.duration }

    func play(volume: Float = 1) {
        player.stop()
        player.currentTime = 0
        player.volume = volume
        player.play()
    }

    /// On unless "Play user interface sound effects" is off (Sound settings).
    static var effectsEnabled: Bool {
        (UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["com.apple.sound.uiaudio.enabled"]
            as? NSNumber)?.boolValue ?? true
    }

    /// 16-bit mono PCM WAV.
    static func wav(_ samples: [Float], rate: Int) -> Data {
        var d = Data()
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = samples.count * 2
        d.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + bytes))
        d.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        d.append(contentsOf: Array("data".utf8)); put(UInt32(bytes))
        for s in samples { put(Int16(max(-1, min(1, s)) * 32_000)) }
        return d
    }
}
