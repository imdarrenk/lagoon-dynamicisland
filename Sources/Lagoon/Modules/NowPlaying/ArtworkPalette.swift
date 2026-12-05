import AppKit
import ImageIO
import SwiftUI

/// Decoded album art plus its dominant colour. Built off the main thread.
struct ProcessedArtwork: @unchecked Sendable {
    let image: NSImage
    let accent: NSColor
    /// A second colour from the art for gradients (a different hue when the
    /// art has one, else a shade of the accent).
    let secondary: NSColor

    /// Decodes at display size (never the full 3000 px original) and picks
    /// the dominant *vivid* colour, lifted so it glows on pure black.
    static func make(from data: Data, maxPixel: Int = 320) -> ProcessedArtwork? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        let (accent, secondary) = palette(of: cg)
        return ProcessedArtwork(image: image, accent: accent, secondary: secondary)
    }

    static func dominantColor(of image: CGImage) -> NSColor { palette(of: image).0 }

    /// Hue histogram weighted by saturation × brightness on a 24×24 sample.
    /// Greys barely count, so a colourful detail beats a large grey area,
    /// which is what makes the glow feel "right".
    static func palette(of image: CGImage) -> (NSColor, NSColor) {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return (NSColor(white: 0.62, alpha: 1), NSColor(white: 0.4, alpha: 1)) }

        let bins = 18
        var weight = [Double](repeating: 0, count: bins)
        var sums = [(Double, Double, Double)](repeating: (0, 0, 0), count: bins)
        var greyWeight = 0.0
        var grey = (0.0, 0.0, 0.0)

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b)
            let v = mx, s = mx == 0 ? 0 : (mx - mn) / mx
            if s < 0.18 || v < 0.16 {
                if v > 0.2 { greyWeight += v; grey.0 += r * v; grey.1 += g * v; grey.2 += b * v }
                continue
            }
            var h: Double
            let d = mx - mn
            if mx == r { h = (g - b) / d } else if mx == g { h = 2 + (b - r) / d } else { h = 4 + (r - g) / d }
            h = (h / 6).truncatingRemainder(dividingBy: 1)
            if h < 0 { h += 1 }
            let bin = min(bins - 1, Int(h * Double(bins)))
            let w = s * s * v
            weight[bin] += w
            sums[bin].0 += r * w; sums[bin].1 += g * w; sums[bin].2 += b * w
        }

        // Merge each bin with its neighbours so a hue split across bins still wins.
        var best = -1
        var bestScore = 0.0
        for i in 0..<bins {
            let score = weight[i] + 0.5 * (weight[(i + 1) % bins] + weight[(i + bins - 1) % bins])
            if score > bestScore { bestScore = score; best = i }
        }

        let base: NSColor
        if best >= 0, bestScore > 0.6 {
            let w = weight[best]
            base = NSColor(srgbRed: sums[best].0 / w, green: sums[best].1 / w, blue: sums[best].2 / w, alpha: 1)
        } else if greyWeight > 0 {
            base = NSColor(srgbRed: grey.0 / greyWeight, green: grey.1 / greyWeight, blue: grey.2 / greyWeight, alpha: 1)
        } else {
            base = NSColor(white: 0.8, alpha: 1)
        }
        let accent = lifted(base)

        // Second colour: the strongest hue at least 3 bins (60°) away.
        var second = -1
        var secondScore = 0.0
        if best >= 0 {
            for i in 0..<bins {
                let dist = min(abs(i - best), bins - abs(i - best))
                guard dist >= 3 else { continue }
                let score = weight[i] + 0.5 * (weight[(i + 1) % bins] + weight[(i + bins - 1) % bins])
                if score > secondScore { secondScore = score; second = i }
            }
        }
        let secondary: NSColor
        if second >= 0, secondScore > 0.25 * bestScore, secondScore > 0.3 {
            let w = weight[second]
            secondary = lifted(NSColor(srgbRed: sums[second].0 / w, green: sums[second].1 / w,
                                       blue: sums[second].2 / w, alpha: 1))
        } else {
            secondary = shifted(accent)
        }
        return (accent, secondary)
    }

    /// Single-hue art: a neighbouring, deeper shade so the gradient still reads.
    private static func shifted(_ c: NSColor) -> NSColor {
        guard let rgb = c.usingColorSpace(.sRGB) else { return c }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s < 0.12 { return NSColor(white: 0.55, alpha: 1) }
        var nh = h + 0.07
        if nh > 1 { nh -= 1 }
        return NSColor(hue: nh, saturation: min(1, s + 0.15), brightness: b * 0.78, alpha: 1)
    }

    /// Readable on black: bright, never neon.
    private static func lifted(_ c: NSColor) -> NSColor {
        guard let rgb = c.usingColorSpace(.sRGB) else { return c }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return NSColor(hue: h, saturation: min(s, 0.78), brightness: max(b, 0.82), alpha: 1)
    }
}
