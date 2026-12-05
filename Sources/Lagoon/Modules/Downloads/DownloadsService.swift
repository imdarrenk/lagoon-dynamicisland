import AppKit
import Combine

struct DownloadItem: Identifiable, Equatable {
    /// Path of the in-progress file (or of the published progress).
    let id: String
    var name: String
    /// 0…1 when the browser publishes progress, nil when only the size is known.
    var fraction: Double?
    var bytes: Int64
    var totalBytes: Int64?
    /// Last time the size or progress moved.
    var lastChange: Date
    let finalURL: URL
}

struct CompletedDownload: Equatable {
    let name: String
    let url: URL
    let bytes: Int64
}

/// Watches ~/Downloads for browser downloads. Two sources, merged:
/// - progress that Safari, Chrome & co. publish for the file (NSProgress
///   file subscription, the same thing Finder's progress bars use), and
/// - the in-progress files themselves (.download, .crdownload, .part) as a
///   fallback, sized while they grow.
/// Idle cost is zero: a directory event source wakes it, and the 1 s sampler
/// runs only while something is downloading.
@MainActor
final class DownloadsService: ObservableObject {
    @Published private(set) var items: [DownloadItem] = []
    @Published private(set) var completed: CompletedDownload?
    /// Bumped per completion so views replay their animation.
    @Published private(set) var completionSerial = 0

    private let controller: IslandController
    private let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    private var source: DispatchSourceFileSystemObject?
    private var subscriber: Any?
    private var progresses: [String: Progress] = [:]
    private var tracked: [String: DownloadItem] = [:]
    /// Partial files found at launch that never moved: leftovers, not downloads.
    private var ignored: Set<String> = []
    private var sampler: Timer?
    private var started = false

    static let partialSuffixes = ["download", "crdownload", "part", "partial", "opdownload"]
    /// A partial file that doesn't grow for this long stops being shown.
    static let staleAfter: TimeInterval = 20

    init(controller: IslandController) {
        self.controller = controller
    }

    var aggregateFraction: Double? {
        let known = items.compactMap(\.fraction)
        guard !known.isEmpty, known.count == items.count else { return nil }
        return known.reduce(0, +) / Double(known.count)
    }

    func start() {
        guard !started else { return }
        started = true
        let fd = open(folder.path, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename], queue: .main)
            src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.scan() } }
            src.setCancelHandler { close(fd) }
            src.resume()
            source = src
        }
        subscriber = Progress.addSubscriber(forFileURL: folder) { [weak self] progress in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.attach(progress) } }
            return {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.detach(progress) } }
            }
        }
        // Whatever is half-downloaded right now only counts once it moves.
        for (path, _) in partials() { ignored.insert(path) }
    }

    func stop() {
        source?.cancel()
        source = nil
        if let subscriber { Progress.removeSubscriber(subscriber) }
        subscriber = nil
        sampler?.invalidate()
        sampler = nil
        progresses.removeAll()
        tracked.removeAll()
        items = []
        started = false
        controller.remove(.download)
    }

    func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Sources

    private func attach(_ p: Progress) {
        guard let url = p.fileURL?.standardizedFileURL else { return }
        let key = url.path
        progresses[key] = p
        islandLog.info("download progress published")
        if tracked[key] == nil, matchingPartial(for: url) == nil {
            let final = Self.finalURL(for: url)
            tracked[key] = DownloadItem(id: key, name: final.lastPathComponent, fraction: nil,
                                        bytes: 0, totalBytes: nil, lastChange: Date(), finalURL: final)
        }
        ignored.remove(matchingPartial(for: url) ?? key)
        sample()
    }

    private func detach(_ p: Progress) {
        guard let url = p.fileURL?.standardizedFileURL else { return }
        let key = url.path
        progresses[key] = nil
        // A progress-only item ends with its progress.
        if let item = tracked[key], !FileManager.default.fileExists(atPath: key) || !Self.isPartial(url) {
            tracked[key] = nil
            let done = p.isFinished || p.fractionCompleted >= 0.999 || p.completedUnitCount >= p.totalUnitCount
            if done, !p.isCancelled { complete(item) }
        }
        sample()
    }

    /// Directory changed: pick up new partial files, notice finished ones.
    private func scan() {
        let found = partials()
        let paths = Set(found.map(\.0))
        for (path, url) in found where tracked[path] == nil && !ignored.contains(path) {
            let final = Self.finalURL(for: url)
            tracked[path] = DownloadItem(id: path, name: final.lastPathComponent, fraction: nil,
                                         bytes: Self.size(of: url), totalBytes: nil, lastChange: Date(),
                                         finalURL: final)
        }
        ignored.formIntersection(paths)
        // Partials that vanished: finished if their final file now exists.
        for (path, item) in tracked where Self.isPartial(URL(fileURLWithPath: path)) && !paths.contains(path) {
            tracked[path] = nil
            if FileManager.default.fileExists(atPath: item.finalURL.path) { complete(item) }
        }
        sample()
    }

    /// Updates sizes and fractions, drops stale items, and publishes.
    private func sample() {
        let now = Date()
        for (key, var item) in tracked {
            let url = URL(fileURLWithPath: key)
            let progress = progresses[key] ?? progressForPartial(url)
            var moved = false
            if let p = progress {
                let f = p.totalUnitCount > 0 ? p.fractionCompleted : nil
                if f != item.fraction { item.fraction = f; moved = true }
                if p.kind == .file || p.fileTotalCount == nil, p.totalUnitCount > 0 {
                    item.totalBytes = p.totalUnitCount
                }
            }
            if Self.isPartial(url) {
                let s = Self.size(of: url)
                if s != item.bytes { item.bytes = s; moved = true }
            } else if let p = progress {
                item.bytes = max(item.bytes, p.completedUnitCount)
            }
            if moved { item.lastChange = now }
            if progress == nil, now.timeIntervalSince(item.lastChange) > Self.staleAfter {
                tracked[key] = nil
                ignored.insert(key)
                continue
            }
            tracked[key] = item
        }
        let list = tracked.values.sorted { $0.id < $1.id }
        if list != items { items = list }

        if items.isEmpty {
            sampler?.invalidate()
            sampler = nil
            if completed == nil || !controller.isActive(.download) { controller.remove(.download) }
        } else {
            if sampler == nil {
                let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.sample() } }
                }
                t.tolerance = 0.3
                RunLoop.main.add(t, forMode: .common)
                sampler = t
                // A new download: a short peek with its name.
                controller.register(Activity(id: .download, priority: .download, wideWings: aggregateFraction == nil))
                controller.peek(.download, duration: 2.6)
            }
            controller.register(Activity(id: .download, priority: .download, wideWings: aggregateFraction == nil))
        }
    }

    private func complete(_ item: DownloadItem) {
        let bytes = max(item.bytes, Self.size(of: item.finalURL))
        completed = CompletedDownload(name: item.finalURL.lastPathComponent, url: item.finalURL, bytes: bytes)
        completionSerial &+= 1
        islandLog.info("download finished")
        let others = tracked.values.contains { $0.id != item.id }
        controller.register(Activity(id: .download, priority: .download, lifetime: others ? nil : 3.5,
                                     wideWings: !others))
        controller.peek(.download, duration: 3)
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.completed?.url == item.finalURL else { return }
                self.completed = nil
            }
        }
    }

    // MARK: Files

    private func partials() -> [(String, URL)] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return urls.filter(Self.isPartial).map { ($0.standardizedFileURL.path, $0.standardizedFileURL) }
    }

    private func matchingPartial(for url: URL) -> String? {
        if Self.isPartial(url) { return url.path }
        return tracked.keys.first { Self.finalURL(for: URL(fileURLWithPath: $0)).path == url.path }
    }

    private func progressForPartial(_ partial: URL) -> Progress? {
        let final = Self.finalURL(for: partial).path
        return progresses.first { key, _ in
            key == final || key.hasPrefix(partial.path + "/")
        }?.value
    }

    static func isPartial(_ url: URL) -> Bool {
        partialSuffixes.contains(url.pathExtension.lowercased())
    }

    /// "photo.jpg.download" → "photo.jpg".
    static func finalURL(for url: URL) -> URL {
        isPartial(url) ? url.deletingPathExtension() : url
    }

    /// File size, or the summed contents of a Safari .download bundle.
    static func size(of url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0
        }
        var total: Int64 = 0
        let e = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        while let f = e?.nextObject() as? URL {
            if let v = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true {
                total += Int64(v.fileSize ?? 0)
            }
        }
        return total
    }

    // MARK: Debug

    func simulate() {
        let key = "/demo/\(UUID().uuidString)"
        let final = folder.appendingPathComponent("Demo Download.zip")
        tracked[key] = DownloadItem(id: key, name: final.lastPathComponent, fraction: 0, bytes: 0,
                                    totalBytes: 48_000_000, lastChange: Date(), finalURL: final)
        sample()
        for step in 1...10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.6) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, var item = self.tracked[key] else { return }
                    item.fraction = Double(step) / 10
                    item.bytes = Int64(Double(48_000_000) * Double(step) / 10)
                    item.lastChange = Date()
                    self.tracked[key] = item
                    if step == 10 {
                        self.tracked[key] = nil
                        self.complete(item)
                        self.sample()
                    } else {
                        self.items = self.tracked.values.sorted { $0.id < $1.id }
                    }
                }
            }
        }
    }
}

extension Int64 {
    var byteText: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
