// Renders Support/Resources/AppIcon.icns: a night-lake squircle with the
// island pill at the top and ripples spreading from it.
// Run: swift scripts/make-icon.swift
import AppKit

func render(_ px: Int) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let cg = NSGraphicsContext.current!.cgContext
    let s = CGFloat(px) / 1024
    cg.scaleBy(x: s, y: s)

    // macOS icon grid: 824 pt body, 100 pt margin, continuous corners.
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

    // Drop shadow under the tile.
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    NSColor.black.setFill(); squircle.fill()
    cg.restoreGState()

    // Lake: deep night at the top, teal water below.
    cg.saveGState()
    squircle.addClip()
    NSGradient(colors: [NSColor(red: 0.02, green: 0.03, blue: 0.07, alpha: 1),
                        NSColor(red: 0.03, green: 0.10, blue: 0.20, alpha: 1),
                        NSColor(red: 0.04, green: 0.32, blue: 0.42, alpha: 1)],
               atLocations: [0, 0.45, 1], colorSpace: .deviceRGB)!
        .draw(in: body, angle: -90)

    // Glow rising from the water under the island.
    let glowCenter = CGPoint(x: 512, y: 640)
    NSGradient(colors: [NSColor(red: 0.35, green: 0.85, blue: 0.95, alpha: 0.30),
                        NSColor(red: 0.35, green: 0.85, blue: 0.95, alpha: 0)])!
        .draw(fromCenter: glowCenter, radius: 0, toCenter: glowCenter, radius: 420, options: [])

    // Ripples: flattened ellipses widening and fading downward.
    for i in 0..<4 {
        let t = CGFloat(i)
        let w = 330 + t * 150, h = 74 + t * 44
        let r = CGRect(x: 512 - w / 2, y: 650 - h / 2 - t * 70, width: w, height: h)
        let ring = NSBezierPath(ovalIn: r)
        ring.lineWidth = 9 - t * 1.5
        NSColor(red: 0.55, green: 0.92, blue: 1, alpha: 0.42 - t * 0.09).setStroke()
        ring.stroke()
    }
    cg.restoreGState()

    // The island: a black capsule with a soft rim light.
    let pill = CGRect(x: 512 - 190, y: 700, width: 380, height: 104)
    let pillPath = NSBezierPath(roundedRect: pill, xRadius: 52, yRadius: 52)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -8), blur: 30,
                 color: NSColor(red: 0.3, green: 0.85, blue: 1, alpha: 0.55).cgColor)
    NSColor.black.setFill(); pillPath.fill()
    cg.restoreGState()
    let rim = NSBezierPath(roundedRect: pill.insetBy(dx: 2, dy: 2), xRadius: 50, yRadius: 50)
    rim.lineWidth = 3
    NSColor.white.withAlphaComponent(0.16).setStroke(); rim.stroke()

    // Camera dot and a live-activity glint inside the pill.
    NSColor(white: 0.12, alpha: 1).setFill()
    NSBezierPath(ovalIn: CGRect(x: 512 + 92, y: 735, width: 34, height: 34)).fill()
    NSColor(red: 0.30, green: 0.95, blue: 0.55, alpha: 1).setFill()
    NSBezierPath(ovalIn: CGRect(x: 512 - 140, y: 738, width: 28, height: 28)).fill()

    // Top sheen on the tile.
    cg.saveGState()
    squircle.addClip()
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.10), NSColor.white.withAlphaComponent(0)])!
        .draw(in: CGRect(x: 100, y: 620, width: 824, height: 304), angle: -90)
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(base)x\(base).png" : "icon_\(base)x\(base)@2x.png"
        try! render(base * scale).representation(using: .png, properties: [:])!
            .write(to: set.appendingPathComponent(name))
    }
}
try! render(1024).representation(using: .png, properties: [:])!
    .write(to: root.appendingPathComponent("build/AppIcon-preview.png"))
let out = root.appendingPathComponent("Support/Resources/AppIcon.icns")
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", out.path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "✓ \(out.path)" : "iconutil failed")
