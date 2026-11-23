import AppKit
import SwiftUI

/// The Shelf: held drops and clipboard history, persisted to
/// ~/Library/Application Support/DynamicLake/Shelf (an index plus image /
/// rich-text blobs). Limits: history count, retention for unpinned items,
/// and a cap on blob disk use. Pinned items never expire.
@MainActor
final class ShelfStore: ObservableObject {
    @Published private(set) var items: [ShelfItem] = []
    /// Briefly set after "click to copy" for feedback on that card.
    @Published private(set) var copiedID: UUID?

    /// changeCount of the last clipboard write we made, so the monitor skips it.
    private(set) var ownChangeCount = -1

    let blobDir: URL
    private let indexURL: URL
    private let prefs = Preferences.shared
    private let io = DispatchQueue(label: "app.dynamiclake.shelf.io", qos: .utility)
    private var saveTask: Task<Void, Never>?
    private var copiedTask: Task<Void, Never>?
    private var pruneTimer: Timer?

    private static let heldLimit = 200
    private static let diskLimit = 300 * 1024 * 1024

    var held: [ShelfItem] { items.filter { $0.source == .held } }
    var history: [ShelfItem] { items.filter { $0.source == .clipboard } }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DynamicLake/Shelf", isDirectory: true)
        blobDir = base.appendingPathComponent("blobs", isDirectory: true)
        indexURL = base.appendingPathComponent("shelf.json")
        try? FileManager.default.createDirectory(at: blobDir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([ShelfItem].self, from: data) {
            items = decoded
        }
        prune()
        // Expiry check; long tolerance so it never wakes the CPU on its own.
        let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.prune() }
        }
        t.tolerance = 600
        RunLoop.main.add(t, forMode: .common)
        pruneTimer = t
    }

    func blobURL(_ name: String) -> URL { blobDir.appendingPathComponent(name) }

    // MARK: Adding

    func ingest(_ raw: RawCapture, source: ShelfSource, app: String?, copyToClipboard: Bool = false) {
        let finish: (ShelfContent) -> Void = { [weak self] content in
            guard let self else { return }
            let item = self.add(content, source: source, app: app)
            if copyToClipboard { self.copy(item, feedback: false) }
        }
        switch raw {
        case .text(let s): finish(.text(s))
        case .link(let s): finish(.link(s))
        case .files(let urls): finish(.files(urls.map(FileRef.init(url:))))
        case .color(let c): finish(.color(hex: c.hexString))
        case .richText(let plain, let rtf):
            let name = UUID().uuidString + ".rtf"
            try? rtf.write(to: blobURL(name))
            finish(.richText(plain: plain, rtf: name))
        case .image(let data, let ext):
            // Decode / convert / write off the main thread (screenshots can be large).
            let dir = blobDir
            io.async {
                guard let rep = NSBitmapImageRep(data: data) else { return }
                let outExt = ext == "tiff" ? "png" : ext
                guard let out = ext == "tiff" ? rep.representation(using: .png, properties: [:]) : data else { return }
                let name = UUID().uuidString + "." + outExt
                guard (try? out.write(to: dir.appendingPathComponent(name))) != nil else { return }
                let w = rep.pixelsWide, h = rep.pixelsHigh
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { finish(.image(blob: name, width: w, height: h)) }
                }
            }
        }
    }

    @discardableResult
    private func add(_ content: ShelfContent, source: ShelfSource, app: String?) -> ShelfItem {
        var item = ShelfItem(content: content, source: source, appBundleID: app)
        let sig = item.signature
        var removedBlobs: [String] = []
        if let i = items.firstIndex(where: { $0.source == source && $0.signature == sig }) {
            item.pinned = items[i].pinned
            removedBlobs = items[i].blobs
            items.remove(at: i)
        }
        withAnimation(Motion.bouncy) { items.insert(item, at: 0) }
        deleteUnused(removedBlobs)
        enforceLimits()
        scheduleSave()
        return item
    }

    // MARK: Actions

    func copy(_ item: ShelfItem, feedback: Bool = true) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch item.content {
        case .text(let s):
            pb.setString(s, forType: .string)
        case .richText(let plain, let rtf):
            if let d = try? Data(contentsOf: blobURL(rtf)) { pb.setData(d, forType: .rtf) }
            pb.setString(plain, forType: .string)
        case .link(let s):
            pb.setString(s, forType: .URL)
            pb.setString(s, forType: .string)
        case .image(let b, _, _):
            if let img = NSImage(contentsOf: blobURL(b)) { pb.writeObjects([img]) }
        case .files(let refs):
            pb.writeObjects(refs.map { $0.url as NSURL })
        case .color(let hex):
            if let c = NSColor(hex: hex) { pb.writeObjects([c]) }
            pb.setString(hex, forType: .string)
        }
        ownChangeCount = pb.changeCount
        guard feedback else { return }
        withAnimation(Motion.small) { copiedID = item.id }
        copiedTask?.cancel()
        copiedTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(Motion.small) { self?.copiedID = nil }
        }
    }

    /// Copies several items at once (a selection). One item keeps the
    /// richer single-item path.
    func copy(_ items: [ShelfItem]) {
        guard items.count > 1 else { if let i = items.first { copy(i) }; return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(items.flatMap { writers(for: $0) })
        ownChangeCount = pb.changeCount
        withAnimation(Motion.small) { copiedID = items.first?.id }
        copiedTask?.cancel()
        copiedTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(Motion.small) { self?.copiedID = nil }
        }
    }

    func open(_ item: ShelfItem) {
        switch item.content {
        case .files(let refs): refs.forEach { NSWorkspace.shared.open($0.url) }
        case .link(let s): if let u = URL(string: s) { NSWorkspace.shared.open(u) }
        case .image(let b, _, _): NSWorkspace.shared.open(blobURL(b))
        default: break
        }
    }

    func reveal(_ item: ShelfItem) {
        switch item.content {
        case .files(let refs): NSWorkspace.shared.activateFileViewerSelecting(refs.map(\.url))
        case .image(let b, _, _): NSWorkspace.shared.activateFileViewerSelecting([blobURL(b)])
        default: break
        }
    }

    func togglePin(_ item: ShelfItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        withAnimation(Motion.small) { items[i].pinned.toggle() }
        scheduleSave()
    }

    func remove(_ item: ShelfItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        _ = withAnimation(Motion.wings) { items.remove(at: i) }
        deleteUnused(item.blobs)
        scheduleSave()
    }

    func remove(ids: Set<UUID>) {
        let gone = items.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        withAnimation(Motion.wings) { items.removeAll { ids.contains($0.id) } }
        deleteUnused(gone.flatMap(\.blobs))
        scheduleSave()
    }

    /// After held items were dragged out: files that no longer exist where
    /// they were have been moved, so they leave the Shelf (a copy, e.g.
    /// with ⌥ or to another disk, keeps them). Snippets leave on a move.
    /// Finder moves asynchronously, so files are checked twice.
    func finishDragOut(ids: Set<UUID>, operation: NSDragOperation) {
        guard !operation.isEmpty else { return }
        let dragged = items.filter { ids.contains($0.id) && $0.source == .held }
        guard !dragged.isEmpty else { return }
        let moveLike = operation.contains(.move) || operation == .generic
        let snippets = dragged.filter { if case .files = $0.content { return false } else { return true } }
        if moveLike { remove(ids: Set(snippets.map(\.id))) }

        let files = dragged.compactMap { item -> (UUID, [String])? in
            if case .files(let refs) = item.content { return (item.id, refs.map(\.path)) }
            return nil
        }
        guard !files.isEmpty else { return }
        for delay in [0.4, 1.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                let fm = FileManager.default
                let moved = files.filter { $0.1.allSatisfy { !fm.fileExists(atPath: $0) } }.map(\.0)
                self?.remove(ids: Set(moved))
            }
        }
    }

    /// Removes everything unpinned from one source.
    func clear(_ source: ShelfSource) {
        let gone = items.filter { $0.source == source && !$0.pinned }
        withAnimation(Motion.wings) { items.removeAll { $0.source == source && !$0.pinned } }
        deleteUnused(gone.flatMap(\.blobs))
        scheduleSave()
    }

    /// Objects for dragging an item out to another app.
    func writers(for item: ShelfItem) -> [NSPasteboardWriting] {
        switch item.content {
        case .text(let s): [s as NSString]
        case .richText(let plain, let rtf):
            if let d = try? Data(contentsOf: blobURL(rtf)),
               let a = NSAttributedString(rtf: d, documentAttributes: nil) { [a] } else { [plain as NSString] }
        case .link(let s): URL(string: s).map { [$0 as NSURL] } ?? [s as NSString]
        case .image(let b, _, _): [blobURL(b) as NSURL]
        case .files(let refs): refs.map { $0.url as NSURL }
        case .color(let hex): NSColor(hex: hex).map { [$0] } ?? [hex as NSString]
        }
    }

    func shareItems(for item: ShelfItem) -> [Any] {
        switch item.content {
        case .text(let s), .richText(let s, _): [s]
        case .link(let s): [URL(string: s) ?? s]
        case .image(let b, _, _): [blobURL(b)]
        case .files(let refs): refs.map(\.url)
        case .color(let hex): [hex]
        }
    }

    // MARK: Limits & persistence

    func prune() {
        let days = prefs.shelfRetentionDays
        var gone: [ShelfItem] = []
        if days > 0 {
            let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
            gone = items.filter { !$0.pinned && $0.date < cutoff }
            items.removeAll { !$0.pinned && $0.date < cutoff }
        }
        gone += enforceLimits(save: false)
        gone += enforceDiskLimit()
        if !gone.isEmpty {
            deleteUnused(gone.flatMap(\.blobs))
            scheduleSave()
        }
    }

    @discardableResult
    private func enforceLimits(save: Bool = true) -> [ShelfItem] {
        var gone: [ShelfItem] = []
        for (source, limit) in [(ShelfSource.clipboard, prefs.clipboardHistoryLimit), (.held, Self.heldLimit)] {
            let unpinned = items.filter { $0.source == source && !$0.pinned }
            guard unpinned.count > limit else { continue }
            let drop = Set(unpinned.suffix(unpinned.count - limit).map(\.id))
            gone += items.filter { drop.contains($0.id) }
            items.removeAll { drop.contains($0.id) }
        }
        if save, !gone.isEmpty { deleteUnused(gone.flatMap(\.blobs)) }
        return gone
    }

    /// Oldest unpinned blob items go first once blobs exceed the cap.
    private func enforceDiskLimit() -> [ShelfItem] {
        let fm = FileManager.default
        func size(_ i: ShelfItem) -> Int {
            i.blobs.reduce(0) { $0 + ((try? fm.attributesOfItem(atPath: blobURL($1).path)[.size] as? Int) ?? 0) }
        }
        var sizes = items.map { ($0, size($0)) }
        var total = sizes.reduce(0) { $0 + $1.1 }
        var gone: [ShelfItem] = []
        while total > Self.diskLimit, let i = sizes.lastIndex(where: { !$0.0.pinned && $0.1 > 0 }) {
            total -= sizes[i].1
            gone.append(sizes[i].0)
            sizes.remove(at: i)
        }
        let ids = Set(gone.map(\.id))
        items.removeAll { ids.contains($0.id) }
        return gone
    }

    private func deleteUnused(_ blobs: [String]) {
        let inUse = Set(items.flatMap(\.blobs))
        let dir = blobDir
        let dead = blobs.filter { !inUse.contains($0) }
        guard !dead.isEmpty else { return }
        io.async { dead.forEach { try? FileManager.default.removeItem(at: dir.appendingPathComponent($0)) } }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard let self, !Task.isCancelled else { return }
            self.saveNow()
        }
    }

    func saveNow() {
        let snapshot = items
        let url = indexURL
        io.async {
            if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: url, options: .atomic) }
        }
    }

    /// Blocks until pending writes land (app quit).
    func flush() {
        saveTask?.cancel()
        saveNow()
        io.sync {}
    }
}
