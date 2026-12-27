import AppKit
import SwiftUI

/// The Shelf: held drops and clipboard history, persisted to
/// ~/Library/Application Support/Lagoon/Shelf (an index, image / rich-text
/// blobs, and copies of held files). Limits: history count, retention for
/// unpinned items, and a cap on blob disk use. Pinned items never expire,
/// nor do held files: the Shelf may have the only copy within reach.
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
    private let io = DispatchQueue(label: "app.lagoon.shelf.io", qos: .utility)
    private var saveTask: Task<Void, Never>?
    private var copiedTask: Task<Void, Never>?
    private var pruneTimer: Timer?
    /// Copying files in; apart from `io`, so saving never waits for it.
    private let copyQueue = DispatchQueue(label: "app.lagoon.shelf.copy", qos: .userInitiated)
    private var copyJobs: [UUID: CopyJob] = [:]
    /// The item the clipboard holds, if we wrote it last.
    private var clipboardItem: UUID?
    /// When each stored folder was last handed to another app.
    private var lent: [String: Date] = [:]

    /// Held items were AirDropped, shared or dragged out.
    var onHandOff: ((Set<UUID>) -> Void)?

    private static let heldLimit = 200
    private static let diskLimit = 300 * 1024 * 1024
    /// How long another app may still be reading a file it was given.
    private static let lendTime: TimeInterval = 30 * 60

    var held: [ShelfItem] { items.filter { $0.source == .held } }
    var isCopying: Bool { items.contains { $0.copyState == .copying } }
    var history: [ShelfItem] { items.filter { $0.source == .clipboard } }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Lagoon/Shelf", isDirectory: true)
        blobDir = base.appendingPathComponent("blobs", isDirectory: true)
        indexURL = base.appendingPathComponent("shelf.json")
        try? FileManager.default.createDirectory(at: blobDir, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([ShelfItem].self, from: data) {
            items = decoded
            restoreCopies()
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
        case .files(let urls):
            finish(.files(urls.map { source == .held ? FileRef(copying: $0) : FileRef(url: $0) }))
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

    /// Files Lagoon made itself: they move into the Shelf's folder, which is
    /// the only place they exist.
    func addConverted(_ urls: [URL]) throws {
        let fm = FileManager.default
        var refs: [FileRef] = []
        do {
            for url in urls {
                let stored = UUID().uuidString + "/" + url.lastPathComponent
                let home = FileRef.storeDir.appendingPathComponent(stored)
                try fm.createDirectory(at: home.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: url, to: home)
                var ref = FileRef(url: home)
                ref.stored = stored
                refs.append(ref)
            }
        } catch {
            deleteFolders(refs.compactMap(\.storedFolder))
            throw error
        }
        add(.files(refs), source: .held, app: nil)
    }

    @discardableResult
    private func add(_ content: ShelfContent, source: ShelfSource, app: String?) -> ShelfItem {
        var item = ShelfItem(content: content, source: source, appBundleID: app)
        let sig = item.signature
        var replaced: [ShelfItem] = []
        if let i = items.firstIndex(where: { $0.source == source && $0.signature == sig }) {
            let old = items.remove(at: i)
            item.pinned = old.pinned
            // The same files again: keep the copy that's already here.
            if !old.storedFolders.isEmpty, old.copyState != .failed {
                item.id = old.id
                item.content = old.content
            }
            replaced = [old]
        }
        withAnimation(Motion.bouncy) { items.insert(item, at: 0) }
        discard(replaced)
        enforceLimits()
        scheduleSave()
        if item.copyState == .copying { storeCopies(of: item) }
        return item
    }

    // MARK: Actions

    func copy(_ item: ShelfItem, feedback: Bool = true) {
        lend(item)
        clipboardItem = item.id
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
        clipboardItem = nil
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
        case .files(let refs):
            lend(item)
            refs.forEach { NSWorkspace.shared.open($0.workingURL) }
        case .link(let s): if let u = URL(string: s) { NSWorkspace.shared.open(u) }
        case .image(let b, _, _): NSWorkspace.shared.open(blobURL(b))
        default: break
        }
    }

    func reveal(_ item: ShelfItem) {
        switch item.content {
        case .files(let refs): NSWorkspace.shared.activateFileViewerSelecting(refs.map(\.workingURL))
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
        discard([item])
        scheduleSave()
    }

    func remove(ids: Set<UUID>) {
        let gone = items.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        withAnimation(Motion.wings) { items.removeAll { ids.contains($0.id) } }
        discard(gone)
        scheduleSave()
    }

    /// Removes everything unpinned from one source.
    func clear(_ source: ShelfSource) {
        let gone = items.filter { $0.source == source && !$0.pinned }
        withAnimation(Motion.wings) { items.removeAll { $0.source == source && !$0.pinned } }
        discard(gone)
        scheduleSave()
    }

    /// Objects for dragging an item out to another app.
    func writers(for item: ShelfItem) -> [NSPasteboardWriting] {
        lend(item)
        return switch item.content {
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
            let expired: (ShelfItem) -> Bool = { !$0.pinned && $0.storedFolders.isEmpty && $0.date < cutoff }
            gone = items.filter(expired)
            items.removeAll(where: expired)
        }
        gone += enforceLimits(save: false)
        gone += enforceDiskLimit()
        if !gone.isEmpty {
            discard(gone)
            scheduleSave()
        }
    }

    @discardableResult
    private func enforceLimits(save: Bool = true) -> [ShelfItem] {
        var gone: [ShelfItem] = []
        for (source, limit) in [(ShelfSource.clipboard, prefs.clipboardHistoryLimit), (.held, Self.heldLimit)] {
            let unpinned = items.filter { $0.source == source && !$0.pinned && $0.storedFolders.isEmpty }
            guard unpinned.count > limit else { continue }
            let drop = Set(unpinned.suffix(unpinned.count - limit).map(\.id))
            gone += items.filter { drop.contains($0.id) }
            items.removeAll { drop.contains($0.id) }
        }
        if save, !gone.isEmpty { discard(gone) }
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

    // MARK: Copies of held files

    /// Copies an item's files in, then swaps the copies in for the originals.
    /// Each lands in a ".partial" folder that is renamed once it's whole, so
    /// a folder without that suffix is always a complete copy.
    private func storeCopies(of item: ShelfItem) {
        guard case .files(let refs) = item.content, copyJobs[item.id] == nil else { return }
        let pending = refs.filter { $0.copy == .copying }
        guard !pending.isEmpty else { return }
        let id = item.id
        let job = CopyJob()
        copyJobs[id] = job
        copyQueue.async {
            var done: Set<String> = []
            for ref in pending {
                if job.isCancelled { break }
                if let stored = ref.stored, ShelfFiles.copyIn(ref.originalURL, to: stored) { done.insert(stored) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.finishCopies(id, job: job, pending: pending, done: done) }
            }
        }
    }

    private func finishCopies(_ id: UUID, job: CopyJob, pending: [FileRef], done: Set<String>) {
        if copyJobs[id] === job { copyJobs[id] = nil }
        guard let i = items.firstIndex(where: { $0.id == id }), case .files(var refs) = items[i].content else {
            // Removed from the Shelf meanwhile.
            deleteFolders(pending.compactMap(\.storedFolder))
            return
        }
        for (n, ref) in refs.enumerated() where ref.copy == .copying {
            guard let stored = ref.stored else { continue }
            refs[n].copy = done.contains(stored) ? nil : .failed
        }
        withAnimation(Motion.small) { items[i].content = .files(refs) }
        saveTask?.cancel()
        saveNow()
        // The clipboard still points at the originals.
        if clipboardItem == id, NSPasteboard.general.changeCount == ownChangeCount {
            copy(items[i], feedback: false)
        }
    }

    /// At launch: pick up copies a quit interrupted, and delete folders
    /// nothing on the Shelf uses any more.
    private func restoreCopies() {
        let fm = FileManager.default
        for i in items.indices {
            guard case .files(var refs) = items[i].content, items[i].copyState == .copying else { continue }
            for n in refs.indices where refs[n].copy == .copying {
                // Finished, but quit before that was saved.
                if let s = refs[n].stored, fm.fileExists(atPath: FileRef.storeDir.appendingPathComponent(s).path) {
                    refs[n].copy = nil
                }
            }
            items[i].content = .files(refs)
        }
        let used = Set(items.flatMap(\.storedFolders))
        copyQueue.async { ShelfFiles.removeAll(except: used) }
        items.filter { $0.copyState == .copying }.forEach(storeCopies)
        scheduleSave()
    }

    /// Another app is about to read these, so their copies outlive them a while.
    func lend(ids: Set<UUID>) {
        items.filter { ids.contains($0.id) }.forEach(lend)
    }

    private func lend(_ item: ShelfItem) {
        item.storedFolders.forEach { lent[$0] = Date() }
    }

    /// Cleans up after items that have left the Shelf. Only ever deletes the
    /// Shelf's own copies, never an original.
    private func discard(_ gone: [ShelfItem]) {
        guard !gone.isEmpty else { return }
        deleteUnused(gone.flatMap(\.blobs))
        let here = Set(items.map(\.id)), used = Set(items.flatMap(\.storedFolders))
        for item in gone where !here.contains(item.id) { copyJobs[item.id]?.cancel() }
        var now: [String] = [], later: [String] = []
        for folder in gone.flatMap(\.storedFolders) where !used.contains(folder) {
            let age = lent.removeValue(forKey: folder).map { Date().timeIntervalSince($0) } ?? .infinity
            if age < Self.lendTime { later.append(folder) } else { now.append(folder) }
        }
        deleteFolders(now)
        // A drop or an AirDrop may still be reading these. If Lagoon quits
        // first, the next launch clears them.
        guard !later.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lendTime) { [weak self] in
            MainActor.assumeIsolated { self?.deleteFolders(later) }
        }
    }

    private func deleteFolders(_ folders: [String]) {
        guard !folders.isEmpty else { return }
        copyQueue.async { folders.forEach(ShelfFiles.remove) }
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

/// Lets a removed item stop the rest of its files from being copied.
private final class CopyJob: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

/// File work for the Shelf's own copies; runs on the copy queue.
enum ShelfFiles {
    private static let partial = ".partial"

    static func copyIn(_ source: URL, to stored: String, dir: URL = FileRef.storeDir) -> Bool {
        let fm = FileManager.default
        let target = dir.appendingPathComponent(stored)
        let folder = target.deletingLastPathComponent()
        let temp = dir.appendingPathComponent(folder.lastPathComponent + partial, isDirectory: true)
        delete(temp)
        do {
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            // A clone on the same disk: instant, and takes no extra space.
            try fm.copyItem(at: source, to: temp.appendingPathComponent(target.lastPathComponent))
            try fm.moveItem(at: temp, to: folder)
            return true
        } catch {
            delete(temp)
            return false
        }
    }

    static func remove(_ folder: String) {
        guard !folder.isEmpty else { return }
        delete(FileRef.storeDir.appendingPathComponent(folder, isDirectory: true))
    }

    static func removeAll(except used: Set<String>, dir: URL = FileRef.storeDir) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where !used.contains(name) {
            delete(dir.appendingPathComponent(name, isDirectory: true))
        }
    }

    /// Cameras lock protected photos, and the lock comes along with the copy:
    /// lift it if it gets in the way.
    private static func delete(_ url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path), (try? fm.removeItem(at: url)) == nil else { return }
        func unlock(_ u: URL) {
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard v?.isSymbolicLink != true else { return }
            try? fm.setAttributes([.immutable: false], ofItemAtPath: u.path)
            guard v?.isDirectory == true else { return }
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: u.path)
            ((try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []).forEach(unlock)
        }
        unlock(url)
        try? fm.removeItem(at: url)
    }
}
