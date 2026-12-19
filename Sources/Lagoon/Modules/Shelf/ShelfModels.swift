import AppKit

/// A file kept on the Shelf. Held files are copied into Lagoon's own folder,
/// so the disk they came from can be ejected; files in the clipboard history
/// are only referenced. The bookmark follows the original if it is moved.
struct FileRef: Codable, Hashable {
    enum CopyState: String, Codable { case copying, failed }

    /// Where the original was; also gives the name.
    var path: String
    var bookmark: Data?
    /// The Shelf's own copy, relative to `storeDir` ("<UUID>/<name>").
    var stored: String?
    /// nil once the copy is complete (or when none is wanted).
    var copy: CopyState?
    /// Tells apart files with the same path on different cards.
    var stamp: String?

    static let storeDir = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Lagoon/Shelf/files", isDirectory: true)

    init(url: URL) {
        path = url.path
        bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// A file to be copied onto the Shelf.
    init(copying url: URL) {
        self.init(url: url)
        stored = UUID().uuidString + "/" + url.lastPathComponent
        copy = .copying
        let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                                                  .volumeUUIDStringKey])
        if v?.isDirectory == false, let size = v?.fileSize, let date = v?.contentModificationDate {
            stamp = "\(v?.volumeUUIDString ?? "")-\(size)-\(date.timeIntervalSince1970)"
        } else {
            // A folder can change inside without showing it: never the same.
            stamp = UUID().uuidString
        }
    }

    /// The folder in `storeDir` holding this file's copy, once there is one.
    var storedFolder: String? {
        stored.map { String($0.prefix { $0 != "/" }) }
    }

    /// The Shelf's copy once complete, otherwise the original.
    var url: URL {
        if copy == nil, let stored { return Self.storeDir.appendingPathComponent(stored) }
        return originalURL
    }

    var originalURL: URL {
        if let bookmark {
            var stale = false
            if let u = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                relativeTo: nil, bookmarkDataIsStale: &stale) { return u }
        }
        return URL(fileURLWithPath: path)
    }

    /// For opening and showing in Finder: the original while it's there, so
    /// edits land in it rather than in the Shelf's copy.
    var workingURL: URL {
        let o = originalURL
        return FileManager.default.fileExists(atPath: o.path) ? o : url
    }

    var name: String { (path as NSString).lastPathComponent }
}

enum ShelfContent: Codable, Hashable {
    case text(String)
    /// `rtf` is a blob file name; `plain` is used for previews and search.
    case richText(plain: String, rtf: String)
    case link(String)
    case image(blob: String, width: Int, height: Int)
    /// One file, or several dropped together (shown as a stack).
    case files([FileRef])
    case color(hex: String)
}

enum ShelfSource: String, Codable {
    /// Dropped on the island with "Hold".
    case held
    /// Captured from the system clipboard.
    case clipboard
}

struct ShelfItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var content: ShelfContent
    var source: ShelfSource
    var pinned = false
    var appBundleID: String?
}

extension ShelfItem {
    var title: String {
        switch content {
        case .text(let s), .richText(let s, _): s.firstLine
        case .link(let s): URL(string: s)?.host ?? s
        case .image(_, let w, let h): "Image \(w)×\(h)"
        case .files(let f): f.count == 1 ? f[0].name : "\(f.count) Items"
        case .color(let hex): hex
        }
    }

    var searchText: String {
        switch content {
        case .text(let s), .richText(let s, _): s
        case .link(let s): s
        case .image: "image picture screenshot"
        case .files(let f): f.map(\.name).joined(separator: " ")
        case .color(let hex): "colour color \(hex)"
        }
    }

    /// Same signature = same content; re-copying moves the item to the front.
    var signature: String {
        switch content {
        case .text(let s), .richText(let s, _): "t:" + s
        case .link(let s): "l:" + s
        case .image(let b, _, _): "i:" + b
        case .files(let f): "f:" + f.map { $0.path + ($0.stamp.map { "|" + $0 } ?? "") }.joined(separator: "\n")
        case .color(let hex): "c:" + hex
        }
    }

    var blobs: [String] {
        switch content {
        case .richText(_, let rtf): [rtf]
        case .image(let b, _, _): [b]
        default: []
        }
    }

    /// Folders in the Shelf's file store that belong to this item.
    var storedFolders: [String] {
        if case .files(let f) = content { return f.compactMap(\.storedFolder) }
        return []
    }

    var copyState: FileRef.CopyState? {
        guard case .files(let f) = content else { return nil }
        if f.contains(where: { $0.copy == .copying }) { return .copying }
        return f.contains { $0.copy == .failed } ? .failed : nil
    }

    /// Changes when a card's thumbnail and details need loading again.
    var loadKey: String { "\(id)-\(copyState?.rawValue ?? "")" }

    var isFileLike: Bool {
        switch content {
        case .files, .image: true
        default: false
        }
    }

    var canOpen: Bool {
        switch content {
        case .files, .image, .link: true
        default: false
        }
    }
}

extension String {
    var firstLine: String {
        let line = split(whereSeparator: \.isNewline).first.map(String.init) ?? self
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.count > 60 ? String(t.prefix(60)) + "…" : t
    }
}

extension NSColor {
    var hexString: String {
        guard let c = usingColorSpace(.sRGB) else { return "#000000" }
        let r = Int((c.redComponent * 255).rounded()), g = Int((c.greenComponent * 255).rounded())
        let b = Int((c.blueComponent * 255).rounded()), a = Int((c.alphaComponent * 255).rounded())
        return a == 255 ? String(format: "#%02X%02X%02X", r, g, b) : String(format: "#%02X%02X%02X%02X", r, g, b, a)
    }

    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let has = s.count == 8
        let r = CGFloat((v >> (has ? 24 : 16)) & 0xFF) / 255
        let g = CGFloat((v >> (has ? 16 : 8)) & 0xFF) / 255
        let b = CGFloat((v >> (has ? 8 : 0)) & 0xFF) / 255
        let a = has ? CGFloat(v & 0xFF) / 255 : 1
        self.init(srgbRed: r, green: g, blue: b, alpha: a)
    }
}

/// What a pasteboard held, read synchronously (cheap) before any disk work.
enum RawCapture {
    case text(String)
    case richText(String, Data)
    case link(String)
    /// Image bytes plus their file extension ("png", "jpg" or "tiff").
    case image(Data, ext: String)
    case files([URL])
    case color(NSColor)

    var count: Int {
        if case .files(let u) = self { return u.count }
        return 1
    }

    var summary: String {
        switch self {
        case .text, .richText: "Text"
        case .link: "Link"
        case .image: "Image"
        case .color: "Colour"
        case .files(let u):
            u.count == 1 ? u[0].lastPathComponent : "\(u.count) items"
        }
    }

    /// Items for NSSharingService.
    var shareItems: [Any] {
        switch self {
        case .text(let s), .richText(let s, _): [s]
        case .link(let s): [URL(string: s) ?? s]
        case .image(let d, _): NSImage(data: d).map { [$0] } ?? []
        case .files(let u): u
        case .color(let c): [c.hexString]
        }
    }
}

/// Reads pasteboards (the clipboard, or the drag pasteboard on drop).
enum ShelfCapture {
    static let acceptedTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, .URL, .string, .rtf, .png, .tiff, .color, .init("public.jpeg"),
    ]

    /// Password managers and similar mark items that must never be recorded.
    /// See nspasteboard.org.
    private static let privateTypes: Set<NSPasteboard.PasteboardType> = [
        .init("org.nspasteboard.ConcealedType"),
        .init("org.nspasteboard.TransientType"),
        .init("org.nspasteboard.AutoGeneratedType"),
        .init("com.agilebits.onepassword"),
        .init("de.petermaurer.TransientPasteboardType"),
        .init("com.typeit4me.clipping"),
        .init("Pasteboard generator type"),
    ]

    static func isPrivate(_ pb: NSPasteboard) -> Bool {
        guard let types = pb.types else { return false }
        return types.contains(where: privateTypes.contains)
    }

    static func isAcceptable(_ pb: NSPasteboard) -> Bool {
        guard let types = pb.types else { return false }
        return types.contains(where: acceptedTypes.contains)
    }

    static func read(_ pb: NSPasteboard) -> RawCapture? {
        guard let types = pb.types, !types.isEmpty else { return nil }

        if let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return .files(urls)
        }

        let string = pb.string(forType: .string)
        let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let link = linkValue(pb, trimmed: trimmed)

        // Images win over text only when there is no real text alongside
        // (apps like Keynote put a picture of copied text on the clipboard).
        if trimmed.isEmpty || link != nil {
            if let d = pb.data(forType: .png) { return .image(d, ext: "png") }
            if let d = pb.data(forType: .init("public.jpeg")) { return .image(d, ext: "jpg") }
            if let d = pb.data(forType: .tiff) { return .image(d, ext: "tiff") }
        }
        if let link { return .link(link) }
        if trimmed.isEmpty, types.contains(.color), let c = NSColor(from: pb) { return .color(c) }
        guard let string, !trimmed.isEmpty else { return nil }
        let text = string.count > 100_000 ? String(string.prefix(100_000)) : string
        if let rtf = pb.data(forType: .rtf), rtf.count < 2_000_000 { return .richText(text, rtf) }
        return .text(text)
    }

    private static func linkValue(_ pb: NSPasteboard, trimmed: String) -> String? {
        if let s = pb.string(forType: .URL), let u = URL(string: s), ["http", "https"].contains(u.scheme ?? "") {
            return s
        }
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace),
              let u = URL(string: trimmed), ["http", "https"].contains(u.scheme ?? ""), u.host != nil else { return nil }
        return trimmed
    }
}
