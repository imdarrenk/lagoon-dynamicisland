import AppKit
import ImageIO
import QuickLookThumbnailing

/// Small thumbnails for Shelf cards: Quick Look for files, downsampled
/// images, and favicons for links. Bounded in-memory cache (~12 MB);
/// favicons are also cached on disk.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()

    private let cache = NSCache<NSString, NSImage>()
    private var failedHosts: Set<String> = []
    private let faviconDir: URL

    private init() {
        cache.totalCostLimit = 12 * 1024 * 1024
        faviconDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicLake/favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: faviconDir, withIntermediateDirectories: true)
    }

    func cached(_ key: String) -> NSImage? { cache.object(forKey: key as NSString) }

    private func store(_ img: NSImage, _ key: String, px: CGFloat) {
        cache.setObject(img, forKey: key as NSString, cost: Int(px * px * 4))
    }

    /// Thumbnail of a file (Quick Look, falling back to its Finder icon).
    func file(_ url: URL, points: CGFloat) async -> NSImage {
        let key = "f:\(url.path):\(points)"
        if let c = cached(key) { return c }
        let req = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: points, height: points),
                                               scale: 2, representationTypes: .all)
        let img = (try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req))?.nsImage
            ?? NSWorkspace.shared.icon(forFile: url.path)
        store(img, key, px: points * 2)
        return img
    }

    /// Downsampled image from a blob on disk.
    func image(_ url: URL, points: CGFloat) async -> NSImage? {
        let key = "i:\(url.lastPathComponent):\(points)"
        if let c = cached(key) { return c }
        let px = points * 2
        let img = await Task.detached(priority: .utility) { () -> NSImage? in
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: px,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: .zero)
        }.value
        if let img { store(img, key, px: px) }
        return img
    }

    /// The site's icon: apple-touch-icon, then favicon.ico. Network only once
    /// per host; failures are remembered for the session.
    func favicon(for link: String) async -> NSImage? {
        guard let host = URL(string: link)?.host, !host.isEmpty else { return nil }
        let key = "h:\(host)"
        if let c = cached(key) { return c }
        let file = faviconDir.appendingPathComponent(host.replacingOccurrences(of: "/", with: "_") + ".png")
        if let img = NSImage(contentsOf: file) {
            store(img, key, px: 64)
            return img
        }
        guard !failedHosts.contains(host) else { return nil }
        for path in ["/apple-touch-icon.png", "/favicon.ico"] {
            guard let url = URL(string: "https://\(host)\(path)") else { continue }
            var req = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 4)
            req.setValue("DynamicLake", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let img = NSImage(data: data), img.isValid, img.size.width > 0 else { continue }
            if let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: file)
            }
            store(img, key, px: 64)
            return img
        }
        failedHosts.insert(host)
        return nil
    }
}
