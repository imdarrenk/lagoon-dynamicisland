import SwiftUI
import UniformTypeIdentifiers

private let downloadBlue = Color(red: 0.25, green: 0.6, blue: 1)

/// Arrow inside a progress ring. Indeterminate (size-only) downloads get a
/// slowly turning partial arc instead of a fraction.
struct DownloadRing: View {
    let fraction: Double?
    var size: CGFloat = 18
    var line: CGFloat = 2.2
    var done = false

    var body: some View {
        ZStack {
            Circle().stroke(downloadBlue.opacity(0.25), lineWidth: line)
            if done {
                Circle().stroke(Color.green, lineWidth: line)
            } else if let fraction {
                Circle()
                    .trim(from: 0, to: max(0.02, fraction))
                    .stroke(downloadBlue, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(Motion.small, value: fraction)
            } else {
                IndeterminateArc(line: line)
            }
            Image(systemName: done ? "checkmark" : "arrow.down")
                .font(.system(size: size * 0.46, weight: .bold))
                .foregroundStyle(done ? Color.green : downloadBlue)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: size, height: size)
    }
}

private struct IndeterminateArc: View {
    let line: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: Motion.reduceMotion)) { ctx in
            let angle = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4 * 360
            Circle()
                .trim(from: 0, to: 0.28)
                .stroke(downloadBlue, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(angle - 90))
        }
    }
}

extension DownloadsService {
    /// "42%", or "12.3 MB" when the browser gives no total.
    var progressText: String {
        if let f = aggregateFraction { return "\(Int((f * 100).rounded(.down)))%" }
        return items.reduce(Int64(0)) { $0 + $1.bytes }.byteText
    }
}

struct DownloadCompactView: View {
    @ObservedObject var service: DownloadsService
    let layout: IslandLayout

    var body: some View {
        let done = service.items.isEmpty && service.completed != nil
        // A size ("1018 MB") needs the wide wings; a percentage fits the normal ones.
        WingsView(layout: layout, wide: done || service.aggregateFraction == nil) {
            DownloadRing(fraction: service.aggregateFraction, size: 18, done: done)
        } trailing: {
            Group {
                if done {
                    Text("Done")
                        .foregroundStyle(.green)
                } else {
                    Text(service.progressText)
                        .foregroundStyle(downloadBlue)
                        .contentTransition(.numericText())
                        .animation(Motion.small, value: service.progressText)
                }
            }
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(done ? "Download finished" : "Downloading, \(service.progressText)")
    }
}

struct DownloadPeekView: View {
    @ObservedObject var service: DownloadsService
    let layout: IslandLayout

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: layout.notch.height)
            HStack(spacing: 12) {
                icon
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    detail
                }
                Spacer(minLength: 8)
                if let done = service.completed, service.items.isEmpty {
                    Button { service.reveal(done.url) } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(.white.opacity(0.14)))
                    }
                    .buttonStyle(IslandButtonStyle())
                    .help("Show in Finder")
                }
            }
            .padding(.horizontal, layout.peek.bottomRadius * 0.8)
            .frame(height: layout.peekRow - 14)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
        }
        .frame(width: layout.peek.width, height: layout.peek.height)
    }

    private var title: String {
        if service.items.isEmpty, let done = service.completed { return done.name }
        if service.items.count > 1 { return "\(service.items.count) downloads" }
        return service.items.first?.name ?? "Download"
    }

    @ViewBuilder
    private var icon: some View {
        let url = service.items.isEmpty ? service.completed?.url : service.items.first?.finalURL
        ZStack(alignment: .bottomTrailing) {
            if let url {
                Image(nsImage: FileIcon.icon(for: url))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 34, height: 34)
            }
            DownloadRing(fraction: service.aggregateFraction, size: 16, line: 2,
                         done: service.items.isEmpty && service.completed != nil)
                .background(Circle().fill(.black).padding(-2))
                .offset(x: 3, y: 3)
        }
        .frame(width: 34, height: 34)
    }

    @ViewBuilder
    private var detail: some View {
        if service.items.isEmpty, let done = service.completed {
            Text("Downloaded · \(done.bytes.byteText)")
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.55))
        } else {
            HStack(spacing: 8) {
                if let f = service.aggregateFraction {
                    Capsule().fill(.white.opacity(0.14))
                        .overlay(alignment: .leading) {
                            GeometryReader { g in
                                Capsule().fill(downloadBlue).frame(width: g.size.width * f)
                            }
                        }
                        .frame(height: 4)
                        .animation(Motion.small, value: f)
                }
                Text(service.progressText)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize()
            }
        }
    }
}

struct DownloadBubbleView: View {
    @ObservedObject var service: DownloadsService
    let size: CGFloat

    var body: some View {
        DownloadRing(fraction: service.aggregateFraction, size: size * 0.5, line: 2,
                     done: service.items.isEmpty && service.completed != nil)
    }
}

/// Finder icons, cached per extension so the peek doesn't hit disk per frame.
@MainActor
enum FileIcon {
    private static var cache: [String: NSImage] = [:]

    static func icon(for url: URL) -> NSImage {
        if FileManager.default.fileExists(atPath: url.path) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        let ext = url.pathExtension.lowercased()
        if let i = cache[ext] { return i }
        let i = NSWorkspace.shared.icon(for: .init(filenameExtension: ext) ?? .data)
        cache[ext] = i
        return i
    }
}
