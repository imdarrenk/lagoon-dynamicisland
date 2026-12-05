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

    /// Fallback lock and unlock clicks, built from a few decaying partials
    /// per click (a sharp tick, the ring of the
    /// latch, a low thock).
    private struct Click {
        var at: Double
        var gain: Float
        var ring: Double
        var thock: Double
    }

    /// Apple's own padlock sounds, the ones System Settings plays as its
    /// lock closes and opens. They're read from macOS at run time (not
    /// shipped with Lagoon); the synthesised clicks below stand in if a
    /// future macOS moves them.
    private static let securitySounds = URL(fileURLWithPath:
        "/System/Library/Frameworks/SecurityInterface.framework/Resources")

    static let lock: UISound? = UISound(contentsOf: securitySounds.appendingPathComponent("lock.aif")) ?? synthLock
    static let unlock: UISound? = UISound(contentsOf: securitySounds.appendingPathComponent("unlock.aif")) ?? synthUnlock

    /// Latch closing: a full click, then a softer one as it seats. Low.
    private static var synthLock: UISound? { synth([
        Click(at: 0, gain: 1, ring: 1_350, thock: 190),
        Click(at: 0.024, gain: 0.45, ring: 1_200, thock: 170),
    ]) }

    /// Latch springing open: a light click, then a brighter one. Higher and
    /// quicker than the lock, so it reads as the opposite.
    private static var synthUnlock: UISound? { synth([
        Click(at: 0, gain: 0.4, ring: 1_600, thock: 240),
        Click(at: 0.032, gain: 0.85, ring: 2_100, thock: 300),
    ]) }

    private static func synth(_ clicks: [Click]) -> UISound? {
        let rate = 44_100.0
        let n = Int(rate * 0.1)
        var samples = [Float](repeating: 0, count: n)
        var seed: UInt32 = 0x9E37_79B9
        func noise() -> Float {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
            return Float(seed) / Float(UInt32.max) * 2 - 1
        }
        for c in clicks {
            for i in 0..<n {
                let t = Double(i) / rate - c.at
                guard t >= 0 else { continue }
                let tick = noise() * Float(exp(-t / 0.0007)) * 0.55
                let ring = Float(sin(2 * .pi * c.ring * t) * exp(-t / 0.005)) * 0.38
                let thock = Float(sin(2 * .pi * c.thock * t) * exp(-t / 0.016)) * 0.5
                samples[i] += (tick + ring + thock) * c.gain
            }
        }
        return UISound(data: wav(samples, rate: Int(rate)))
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
