import Foundation

/// The sounds played as the Mac locks and unlocks, each picked on its own in
/// Settings. Every style has a lock and an unlock version.
enum LockSound: String, CaseIterable, Identifiable {
    case padlock, latch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .padlock: "Padlock"
        case .latch: "Latch"
        }
    }

    @MainActor func play(locking: Bool, volume: Float = 0.8) {
        sound(locking: locking)?.play(volume: volume)
    }

    /// When the sound's clicks land, for a trackpad tap on each.
    func clicks(locking: Bool) -> [TimeInterval] {
        switch self {
        // Measured from unlock.aif: a soft click, then the shackle 0.11 s on.
        case .padlock: locking ? [0] : [0, 0.11]
        // As rendered below (a tap closer than ~40 ms blurs into one).
        case .latch: locking ? [0] : [0, 0.04]
        }
    }

    @MainActor private func sound(locking: Bool) -> UISound? {
        let key = "\(rawValue).\(locking)"
        if let s = Self.cache[key] { return s }
        let s = build(locking: locking)
        Self.cache[key] = s
        return s
    }

    @MainActor private static var cache: [String: UISound?] = [:]

    @MainActor private func build(locking: Bool) -> UISound? {
        switch self {
        case .padlock:
            // Apple's padlock sounds from System Settings, read from macOS at
            // run time (not shipped with Lagoon).
            let dir = URL(fileURLWithPath: "/System/Library/Frameworks/SecurityInterface.framework/Resources")
            return UISound(contentsOf: dir.appendingPathComponent(locking ? "lock.aif" : "unlock.aif"))
                ?? LockSound.latch.build(locking: locking)
        case .latch:
            // A full click then a softer one as it seats; opening is a light
            // click then a brighter one.
            return Self.render(locking
                ? [Click(at: 0, gain: 1, ring: 1_350, thock: 190), Click(at: 0.024, gain: 0.45, ring: 1_200, thock: 170)]
                : [Click(at: 0, gain: 0.4, ring: 1_600, thock: 240), Click(at: 0.032, gain: 0.85, ring: 2_100, thock: 300)])
        }
    }

    /// One click: a sharp tick, the ring of the latch and a low thock.
    private struct Click {
        var at: Double
        var gain: Float
        var ring: Double
        var thock: Double
    }

    @MainActor private static func render(_ clicks: [Click]) -> UISound? {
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
        return UISound(data: UISound.wav(samples, rate: Int(rate)))
    }
}
