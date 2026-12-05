import AppKit
import Foundation

/// The sound played when the lid closes while Claude Code is working.
/// The built ones are deep beeps: low fundamentals carried by a few
/// harmonics, since laptop speakers barely reproduce anything below 200 Hz
/// and a pure low sine would be felt more than heard.
enum LidChime: String, CaseIterable, Identifiable {
    case sonar, lowBeeps, descend, pulse, submarine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sonar: "Sonar"
        case .lowBeeps: "Low Beeps"
        case .descend: "Descend"
        case .pulse: "Pulse"
        case .submarine: "Submarine"
        }
    }

    /// Plays at `volume` (a share of the current system volume) and
    /// returns how long it lasts.
    @MainActor @discardableResult
    func play(volume: Float = 1) -> TimeInterval {
        if self == .submarine {
            guard let s = NSSound(named: "Submarine") else { return 0 }
            s.volume = volume
            s.play()
            return s.duration
        }
        if Self.cache[self] == nil { Self.cache[self] = Self.build(self) }
        guard let s = Self.cache[self] ?? nil else { return 0 }
        s.play(volume: volume)
        return s.duration
    }

    @MainActor private static var cache: [LidChime: UISound?] = [:]

    /// One beep: a fundamental and harmonic weights, with its own envelope.
    private struct Beep {
        var at: Double
        var freq: Double
        var length: Double
        var harmonics: [Double]
        var decay: Double? = nil // exponential ring-out instead of a flat hold
        var gain: Double = 1
    }

    private static func beeps(_ chime: LidChime) -> [Beep] {
        // Warm: strong 2nd and 3rd harmonics. Hollow: odd ones, a soft square.
        let warm = [1, 0.7, 0.45, 0.2]
        let hollow = [1, 0, 0.45, 0, 0.22]
        switch chime {
        case .sonar:
            // A deep ping, then five echoes, each about 40% softer.
            return (0..<6).map { i in
                Beep(at: Double(i) * 0.36, freq: 196, length: 0.8, harmonics: [1, 0.7, 0.6, 0.35, 0.3],
                     decay: 0.24, gain: pow(0.6, Double(i)))
            }
        case .lowBeeps:
            return [Beep(at: 0, freq: 220, length: 0.16, harmonics: hollow),
                    Beep(at: 0.24, freq: 220, length: 0.16, harmonics: hollow)]
        case .descend:
            return [Beep(at: 0, freq: 294, length: 0.14, harmonics: warm),
                    Beep(at: 0.19, freq: 247, length: 0.14, harmonics: warm),
                    Beep(at: 0.38, freq: 196, length: 0.3, harmonics: warm, decay: 0.2)]
        case .pulse:
            // Longer pulses with a buzzier stack of harmonics: the 3rd-6th
            // land where laptop speakers are loudest.
            let buzzy = [1, 0.6, 0.85, 0.45, 0.55, 0.3]
            return (0..<4).map { Beep(at: Double($0) * 0.15, freq: 165, length: 0.1, harmonics: buzzy) }
        case .submarine:
            return []
        }
    }

    @MainActor private static func build(_ chime: LidChime) -> UISound? {
        let rate = 44_100.0
        let parts = beeps(chime)
        let total = (parts.map { $0.at + $0.length }.max() ?? 0) + 0.02
        var samples = [Double](repeating: 0, count: Int(rate * total))
        // Sonar saturates each ping on its own (before its echo gain), so
        // it's louder without flattening the fade from ping to ping.
        let drive = chime == .sonar ? 3.0 : 0
        for b in parts {
            let start = Int(b.at * rate)
            let count = Int(b.length * rate)
            for i in 0..<count where start + i < samples.count {
                let t = Double(i) / rate
                // 6 ms attack and release so the edges don't click.
                let edge = min(1, t / 0.006, (b.length - t) / 0.006)
                let env = edge * (b.decay.map { exp(-t / $0) } ?? 1)
                var v = 0.0
                for (k, w) in b.harmonics.enumerated() where w > 0 {
                    v += w * sin(2 * .pi * b.freq * Double(k + 1) * t)
                }
                if drive > 0 {
                    v = tanh(v / b.harmonics.reduce(0, +) * env * drive) / tanh(drive)
                    samples[start + i] += v * b.gain
                } else {
                    samples[start + i] += v * env * b.gain
                }
            }
        }
        var peak = samples.map(abs).max() ?? 1
        // Pulse is saturated: it squashes the peaks so the whole beep sits
        // near full level, which reads much louder at the same volume.
        if chime == .pulse {
            samples = samples.map { tanh($0 / max(peak, 0.001) * 3) }
            peak = samples.map(abs).max() ?? 1
        }
        let level = chime == .pulse || chime == .sonar ? 0.98 : 0.9
        let scaled = samples.map { Float($0 / max(peak, 0.001) * level) }
        return UISound(data: UISound.wav(scaled, rate: Int(rate)))
    }
}
