// Renders the app icon: the island opened into a Now Playing card on midnight
// indigo. Writes Support/AppIcon.icon (Icon Composer layers, compiled by the
// build when Xcode is installed) and Support/Resources/AppIcon.icns (fallback).
// Run: swift scripts/make-icon.swift
import AppKit
import CoreImage

let cs = CGColorSpace(name: CGColorSpace.displayP3)!

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r, g, b, a])!
}
func hex(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    rgb(CGFloat((h >> 16) & 255) / 255, CGFloat((h >> 8) & 255) / 255, CGFloat(h & 255) / 255, a)
}

/// Continuous-corner tile (superellipse), the macOS icon shape.
func squircle(_ r: CGRect, n: CGFloat = 5) -> CGPath {
    let p = CGMutablePath()
    let a = r.width / 2, b = r.height / 2, c = CGPoint(x: r.midX, y: r.midY)
    for i in 0...360 {
        let t = CGFloat(i) * .pi / 180
        let ct = cos(t), st = sin(t)
        let x = pow(abs(ct), 2 / n) * a * (ct < 0 ? -1 : 1)
        let y = pow(abs(st), 2 / n) * b * (st < 0 ? -1 : 1)
        i == 0 ? p.move(to: CGPoint(x: c.x + x, y: c.y + y)) : p.addLine(to: CGPoint(x: c.x + x, y: c.y + y))
    }
    p.closeSubpath()
    return p
}

func capsule(_ r: CGRect) -> CGPath { CGPath(roundedRect: r, cornerWidth: r.height / 2, cornerHeight: r.height / 2, transform: nil) }
func rounded(_ r: CGRect, _ rad: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) }

func linear(_ ctx: CGContext, _ colors: [CGColor], _ locs: [CGFloat], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func radial(_ ctx: CGContext, _ colors: [CGColor], _ locs: [CGFloat], at c: CGPoint, radius: CGFloat, scaleY: CGFloat = 1) {
    let g = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
    ctx.saveGState()
    ctx.translateBy(x: c.x, y: c.y); ctx.scaleBy(x: 1, y: scaleY)
    ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius, options: [])
    ctx.restoreGState()
}

func newContext(_ px: Int) -> CGContext {
    CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// Draws into a 1024 layer, blurs it, and composites it.
func blurredLayer(_ ctx: CGContext, radius: CGFloat, _ draw: (CGContext) -> Void) {
    let l = newContext(1024)
    draw(l)
    let ci = CIImage(cgImage: l.makeImage()!).clampedToExtent()
        .applyingGaussianBlur(sigma: radius).cropped(to: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    let img = CIContext(options: [.workingColorSpace: cs]).createCGImage(ci, from: ci.extent, format: .RGBA8, colorSpace: cs)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
}

let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let tile = squircle(body)

/// Shared frame: shadow, clip, then the art, then a top sheen and a hairline rim.
func icon(_ px: Int, _ art: (CGContext) -> Void) -> CGImage {
    let ctx = newContext(px)
    ctx.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0, 0, 0, 0.4))
    ctx.addPath(tile); ctx.setFillColor(rgb(0, 0, 0)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    art(ctx)
    // Sheen: light catching the top of the glass.
    linear(ctx, [rgb(1, 1, 1, 0.12), rgb(1, 1, 1, 0)], [0, 1], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 640))
    ctx.restoreGState()
    // Hairline rim, brighter at the top.
    ctx.saveGState()
    ctx.addPath(tile); ctx.setLineWidth(4); ctx.replacePathWithStrokedPath(); ctx.clip()
    linear(ctx, [rgb(1, 1, 1, 0.35), rgb(1, 1, 1, 0.06), rgb(1, 1, 1, 0.12)], [0, 0.5, 1],
           from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    ctx.restoreGState()
    return ctx.makeImage()!
}

/// The island: black glass capsule with a top rim highlight.
func island(_ ctx: CGContext, _ r: CGRect, glow: CGColor? = nil) {
    if let glow {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 40, color: glow)
        ctx.addPath(capsule(r)); ctx.setFillColor(rgb(0, 0, 0)); ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(capsule(r)); ctx.clip()
    linear(ctx, [hex(0x1c1d22), hex(0x050506)], [0, 1], from: CGPoint(x: r.midX, y: r.maxY), to: CGPoint(x: r.midX, y: r.minY))
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(capsule(r.insetBy(dx: 1.5, dy: 1.5))); ctx.setLineWidth(3); ctx.replacePathWithStrokedPath(); ctx.clip()
    linear(ctx, [rgb(1, 1, 1, 0.38), rgb(1, 1, 1, 0.04)], [0, 1], from: CGPoint(x: r.midX, y: r.maxY), to: CGPoint(x: r.midX, y: r.midY))
    ctx.restoreGState()
}

func bars(_ ctx: CGContext, x: CGFloat, midY: CGFloat, heights: [CGFloat], color: [CGColor]) {
    for (i, h) in heights.enumerated() {
        let r = CGRect(x: x + CGFloat(i) * 22, y: midY - h / 2, width: 14, height: h)
        ctx.saveGState(); ctx.addPath(rounded(r, 4.5)); ctx.clip()
        linear(ctx, color, [0, 1], from: CGPoint(x: r.midX, y: r.maxY), to: CGPoint(x: r.midX, y: r.minY))
        ctx.restoreGState()
    }
}


/// The island opened into a Now Playing card, on a midnight indigo tile.
func art(_ ctx: CGContext) {
    linear(ctx, [hex(0x0b0d1a), hex(0x111735), hex(0x1d2a6b)], [0, 0.5, 1],
           from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    blurredLayer(ctx, radius: 60) { l in
        radial(l, [hex(0x6a7dff, 0.75), hex(0x6a7dff, 0)], [0, 1], at: CGPoint(x: 512, y: 360), radius: 380, scaleY: 0.8)
        radial(l, [hex(0xb06bff, 0.5), hex(0xb06bff, 0)], [0, 1], at: CGPoint(x: 300, y: 220), radius: 300)
        radial(l, [hex(0x3fd0ff, 0.45), hex(0x3fd0ff, 0)], [0, 1], at: CGPoint(x: 740, y: 230), radius: 300)
    }
    // The open island: rounded black glass with an indigo glow beneath.
    let card = CGRect(x: 190, y: 330, width: 644, height: 640)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 60, color: hex(0x5d6cff, 0.55))
    ctx.addPath(rounded(card, 120)); ctx.setFillColor(hex(0x050506)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(rounded(card, 120)); ctx.clip()
    linear(ctx, [hex(0x0b0c14), hex(0x050506)], [0, 1], from: CGPoint(x: 512, y: card.maxY), to: CGPoint(x: 512, y: card.minY))
    ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(rounded(card.insetBy(dx: 1.5, dy: 1.5), 118)); ctx.setLineWidth(3)
    ctx.replacePathWithStrokedPath(); ctx.clip()
    linear(ctx, [hex(0xa9b4ff, 0.30), hex(0xa9b4ff, 0.06)], [0, 1], from: CGPoint(x: 512, y: card.minY), to: CGPoint(x: 512, y: card.maxY))
    ctx.restoreGState()
    // Album art in the midnight palette.
    let cover = CGRect(x: 250, y: 500, width: 220, height: 220)
    ctx.saveGState(); ctx.addPath(rounded(cover, 44)); ctx.clip()
    linear(ctx, [hex(0x3fd0ff), hex(0x6a7dff), hex(0xb06bff)], [0, 0.5, 1],
           from: CGPoint(x: cover.minX, y: cover.maxY), to: CGPoint(x: cover.maxX, y: cover.minY))
    radial(ctx, [rgb(1, 1, 1, 0.45), rgb(1, 1, 1, 0)], [0, 1], at: CGPoint(x: cover.minX + 60, y: cover.maxY - 50), radius: 140)
    ctx.restoreGState()
    // Title lines and a waveform.
    ctx.addPath(capsule(CGRect(x: 510, y: 650, width: 250, height: 34))); ctx.setFillColor(rgb(1, 1, 1, 0.92)); ctx.fillPath()
    ctx.addPath(capsule(CGRect(x: 510, y: 590, width: 170, height: 28))); ctx.setFillColor(rgb(1, 1, 1, 0.4)); ctx.fillPath()
    bars(ctx, x: 512, midY: 530, heights: [24, 46, 34, 52, 28], color: [hex(0xffffff), hex(0xa9b4ff)])
    // Progress.
    ctx.addPath(capsule(CGRect(x: 250, y: 420, width: 330, height: 14))); ctx.setFillColor(rgb(1, 1, 1, 0.18)); ctx.fillPath()
    ctx.addPath(capsule(CGRect(x: 250, y: 420, width: 210, height: 14))); ctx.setFillColor(rgb(1, 1, 1, 0.9)); ctx.fillPath()
}


// MARK: - Icon Composer layers
//
// macOS 26 wants an Icon Composer icon (compiled into Assets.car) and puts
// older icons on a grey plate. The same art is written as separate,
// full-bleed layers in Support/AppIcon.icon; the system adds the shape,
// Liquid Glass, shadows and the dark and tinted looks. The .icns above stays
// as the fallback.

/// Draws on the full 1024 canvas, mapping the old tile (100…924) to its edges.
func layer(_ draw: (CGContext) -> Void) -> Data {
    let ctx = newContext(1024)
    let k: CGFloat = 1024 / 824
    ctx.scaleBy(x: k, y: k); ctx.translateBy(x: -100, y: -100)
    draw(ctx)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let cardRect = CGRect(x: 190, y: 330, width: 644, height: 640)
let coverRect = CGRect(x: 250, y: 500, width: 220, height: 220)

/// Light: a daylight periwinkle sky. Dark: midnight indigo. Both full bleed.
func background(_ ctx: CGContext, light: Bool) {
    ctx.saveGState(); ctx.addRect(CGRect(x: 0, y: 0, width: 1124, height: 1124)); ctx.clip()
    linear(ctx, light ? [hex(0xf5f6ff), hex(0xdce1ff), hex(0xa9b8ff)] : [hex(0x0b0d1a), hex(0x111735), hex(0x1d2a6b)], [0, 0.5, 1],
           from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
    ctx.restoreGState()
    let k: CGFloat = 1024 / 824
    let a: CGFloat = light ? 0.6 : 1
    ctx.saveGState(); ctx.translateBy(x: 100, y: 100); ctx.scaleBy(x: 1 / k, y: 1 / k)
    blurredLayer(ctx, radius: 70) { l in
        l.scaleBy(x: k, y: k); l.translateBy(x: -100, y: -100)
        radial(l, [hex(0x6a7dff, 0.75 * a), hex(0x6a7dff, 0)], [0, 1], at: CGPoint(x: 512, y: 360), radius: 380, scaleY: 0.8)
        radial(l, [hex(0xb06bff, 0.5 * a), hex(0xb06bff, 0)], [0, 1], at: CGPoint(x: 300, y: 220), radius: 300)
        radial(l, [hex(0x3fd0ff, 0.45 * a), hex(0x3fd0ff, 0)], [0, 1], at: CGPoint(x: 740, y: 230), radius: 300)
    }
    ctx.restoreGState()
}

/// The island stays dark glass in every appearance — it is the notch.
func island(_ ctx: CGContext, _ colors: [CGColor]) {
    ctx.saveGState(); ctx.addPath(rounded(cardRect, 120)); ctx.clip()
    linear(ctx, colors, [0, 1], from: CGPoint(x: 512, y: cardRect.maxY), to: CGPoint(x: 512, y: cardRect.minY))
    ctx.restoreGState()
}

let layerArt: [(String, (CGContext) -> Void)] = [
    ("Background-Light", { ctx in background(ctx, light: true) }),
    ("Background-Dark", { ctx in background(ctx, light: false) }),
    ("Island-Light", { ctx in island(ctx, [hex(0x1c2040, 0.8), hex(0x0b0c18, 0.9)]) }),
    ("Island-Dark", { ctx in island(ctx, [hex(0x2a2f55, 0.55), hex(0x0b0c18, 0.72)]) }),
    ("Artwork", { ctx in
        ctx.saveGState(); ctx.addPath(rounded(coverRect, 44)); ctx.clip()
        linear(ctx, [hex(0x3fd0ff), hex(0x6a7dff), hex(0xb06bff)], [0, 0.5, 1],
               from: CGPoint(x: coverRect.minX, y: coverRect.maxY), to: CGPoint(x: coverRect.maxX, y: coverRect.minY))
        ctx.restoreGState()
    }),
    ("Player", { ctx in
        ctx.addPath(capsule(CGRect(x: 510, y: 650, width: 250, height: 34))); ctx.setFillColor(rgb(1, 1, 1, 0.92)); ctx.fillPath()
        ctx.addPath(capsule(CGRect(x: 510, y: 590, width: 170, height: 28))); ctx.setFillColor(rgb(1, 1, 1, 0.4)); ctx.fillPath()
        bars(ctx, x: 512, midY: 530, heights: [24, 46, 34, 52, 28], color: [hex(0xffffff), hex(0xa9b4ff)])
        ctx.addPath(capsule(CGRect(x: 250, y: 420, width: 330, height: 14))); ctx.setFillColor(rgb(1, 1, 1, 0.18)); ctx.fillPath()
        ctx.addPath(capsule(CGRect(x: 250, y: 420, width: 210, height: 14))); ctx.setFillColor(rgb(1, 1, 1, 0.9)); ctx.fillPath()
    }),
    ("Play", { ctx in
        let c = CGPoint(x: 712, y: 372), r: CGFloat = 104
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        path.move(to: CGPoint(x: c.x - 30, y: c.y + 44))
        path.addLine(to: CGPoint(x: c.x + 50, y: c.y))
        path.addLine(to: CGPoint(x: c.x - 30, y: c.y - 44))
        path.closeSubpath()
        ctx.addPath(path); ctx.setFillColor(rgb(1, 1, 1, 0.6)); ctx.fillPath(using: .evenOdd)
    }),
]

func writeIconComposerIcon(to dir: URL) {
    let fm = FileManager.default
    let assets = dir.appendingPathComponent("Assets", isDirectory: true)
    try? fm.removeItem(at: dir)
    try! fm.createDirectory(at: assets, withIntermediateDirectories: true)
    for (name, draw) in layerArt {
        try! layer(draw).write(to: assets.appendingPathComponent("\(name).png"))
    }
    // Groups and layers are listed front to back.
    func img(_ name: String, glass: Bool) -> [String: Any] {
        ["name": name, "image-name": "\(name).png", "glass": glass]
    }
    /// A layer whose artwork differs between light and dark (tinted and clear follow light).
    func themed(_ name: String, glass: Bool) -> [String: Any] {
        ["name": name, "glass": glass,
         "image-name-specializations": [
            ["value": "\(name)-Light.png"],
            ["appearance": "dark", "value": "\(name)-Dark.png"],
         ]]
    }
    let json: [String: Any] = [
        "fill-specializations": [
            ["value": ["solid": "display-p3:0.86275,0.88235,1.00000,1.00000"]],
            ["appearance": "dark", "value": ["solid": "display-p3:0.04314,0.05098,0.10196,1.00000"]],
        ],
        "groups": [
            ["name": "Play", "layers": [img("Play", glass: true)],
             "shadow": ["kind": "neutral", "opacity": 0.5],
             "translucency": ["enabled": true, "value": 0.5]],
            ["name": "Player", "layers": [img("Player", glass: true), img("Artwork", glass: true)],
             "shadow": ["kind": "layer-color", "opacity": 0.5],
             "translucency": ["enabled": true, "value": 0.2]],
            ["name": "Island", "layers": [themed("Island", glass: true)],
             "shadow": ["kind": "neutral", "opacity": 0.6],
             "translucency": ["enabled": true, "value": 0.35]],
            // Tinted and clear drop the glows so the glass island carries the icon.
            ["name": "Background", "layers": [themed("Background", glass: false)],
             "hidden-specializations": [["value": false], ["appearance": "tinted", "value": true]]],
        ],
        "supported-platforms": ["squares": ["macOS"]],
    ]
    let data = try! JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
    try! data.write(to: dir.appendingPathComponent("icon.json"))
}

let master = icon(1024, art)

/// Smaller sizes are scaled down from the master, so the shadow and glows shrink with the tile.
func png(_ px: Int) -> Data {
    let ctx = newContext(px)
    ctx.interpolationQuality = .high
    ctx.draw(master, in: CGRect(x: 0, y: 0, width: px, height: px))
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! png(base * scale).write(to: set.appendingPathComponent(name))
    }
}
try! png(1024).write(to: root.appendingPathComponent("build/AppIcon-preview.png"))
let out = root.appendingPathComponent("Support/Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "✓ \(out.path)" : "iconutil failed")
let iconDir = root.appendingPathComponent("Support/AppIcon.icon")
writeIconComposerIcon(to: iconDir)
print("✓ \(iconDir.path)")
