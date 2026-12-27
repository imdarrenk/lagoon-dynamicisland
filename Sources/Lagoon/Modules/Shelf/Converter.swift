import AppKit
import AVFoundation
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers
import WebKit

/// Turns files into other kinds of file. Knows nothing about the island: it's
/// given a file, a format and a folder, and leaves the result in that folder.
/// Originals are only ever read.
///
/// Nearly everything is done with what macOS ships. MP3 is the exception, since
/// macOS can play it but not write it, so that needs ffmpeg to be installed.
enum Converter {

    enum Format: String, CaseIterable, Identifiable {
        case png, jpeg, heic, tiff, gif
        case mp4, mov
        case mp3, m4a, wav, aiff, flac
        case pdf, docx, doc, rtf, txt, html

        var id: String { rawValue }

        var title: String {
            switch self {
            case .jpeg: "JPEG"
            case .docx: "DOCX"
            default: rawValue.uppercased()
            }
        }

        var ext: String { self == .jpeg ? "jpg" : rawValue }

        fileprivate var aliases: Set<String> {
            switch self {
            case .jpeg: ["jpg", "jpeg", "jpe"]
            case .heic: ["heic", "heif"]
            case .tiff: ["tif", "tiff"]
            case .mov: ["mov", "qt"]
            case .aiff: ["aiff", "aif"]
            case .html: ["html", "htm"]
            case .txt: ["txt", "text"]
            default: [rawValue]
            }
        }

        fileprivate var imageType: CFString? {
            switch self {
            case .png: UTType.png.identifier as CFString
            case .jpeg: UTType.jpeg.identifier as CFString
            case .heic: UTType.heic.identifier as CFString
            case .tiff: UTType.tiff.identifier as CFString
            case .gif: UTType.gif.identifier as CFString
            default: nil
            }
        }
    }

    enum Kind { case pdf, image, video, audio, document }

    /// How a PDF should trade quality for size. Only its pictures change; text
    /// stays sharp and selectable.
    enum PDFSize: Equatable {
        case uncompressed, compressed, smallest
        /// The best quality that fits in this many bytes.
        case under(Int)
    }

    struct Options: Equatable {
        /// Pixels per inch. For a PDF's pages it's how finely they're drawn. For
        /// pictures it's the print size they're marked with, and every pixel is
        /// kept. `nil` leaves pictures as they are and draws pages at 200.
        var ppi: Double?
        var pdf: PDFSize = .uncompressed
    }

    struct Output {
        let url: URL
        /// Something the user should know about the result, such as pictures left behind.
        var note: String?
        /// Nice to know when it's the only file, such as how much smaller it got.
        var detail: String?
    }

    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    // MARK: - What can become what

    private static let documentExtensions: Set<String> =
        ["docx", "doc", "rtf", "rtfd", "odt", "txt", "text", "html", "htm"]
    /// Films and sound AVFoundation can't open, which ffmpeg can.
    private static let ffmpegVideo: Set<String> = ["mkv", "webm", "avi", "wmv", "flv", "mpg", "mpeg", "ts"]
    private static let ffmpegAudio: Set<String> = ["ogg", "oga", "opus", "wma"]
    private static let nativeVideo: Set<String> = ["mp4", "m4v", "mov", "qt"]
    private static let nativeAudio: Set<String> =
        ["mp3", "m4a", "aac", "wav", "aif", "aiff", "aifc", "flac", "caf"]
    private static let readableImages = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])

    static var ffmpeg: URL? {
        ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    static func kind(of url: URL) -> Kind? {
        let ext = url.pathExtension.lowercased()
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey])
        if values?.isDirectory == true { return ext == "rtfd" ? .document : nil }
        if documentExtensions.contains(ext) { return .document }
        if ext == "pdf" { return .pdf }
        if nativeVideo.contains(ext) { return .video }
        if nativeAudio.contains(ext) { return .audio }
        if ffmpegVideo.contains(ext) { return ffmpeg == nil ? nil : .video }
        if ffmpegAudio.contains(ext) { return ffmpeg == nil ? nil : .audio }
        guard let type = values?.contentType ?? UTType(filenameExtension: ext) else { return nil }
        if type.conforms(to: .pdf) { return .pdf }
        if type.conforms(to: .image), readableImages.contains(type.identifier) { return .image }
        return nil
    }

    private static func isAlready(_ format: Format, _ url: URL) -> Bool {
        format.aliases.contains(url.pathExtension.lowercased())
    }

    private static func formats(for kind: Kind) -> [Format] {
        let sound: [Format] = (ffmpeg == nil ? [] : [.mp3]) + [.m4a, .wav]
        return switch kind {
        case .pdf: [.png, .jpeg, .heic, .tiff, .txt, .pdf]
        case .image: [.png, .jpeg, .heic, .tiff, .gif, .pdf]
        case .video: [.mp4, .mov] + sound
        case .audio: sound + [.aiff, .flac]
        case .document: [.pdf, .docx, .doc, .rtf, .txt, .html]
        }
    }

    /// The formats every one of these files can become. Empty if any can't be
    /// converted, or they have nothing in common.
    static func formats(for urls: [URL]) -> [Format] {
        guard let first = urls.first, let firstKind = kind(of: first) else { return [] }
        var shared = formats(for: firstKind)
        for url in urls.dropFirst() {
            guard let kind = kind(of: url) else { return [] }
            let own = formats(for: kind)
            shared.removeAll { !own.contains($0) }
        }
        // A PDF can still become a smaller PDF.
        return shared.filter { format in format == .pdf || !urls.allSatisfy { isAlready(format, $0) } }
    }

    // MARK: - Converting

    static func convert(_ url: URL, to format: Format, options: Options = Options(), in folder: URL,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> Output {
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw Failure("Lagoon can’t open this file")
        }
        guard let kind = kind(of: url) else { throw Failure("This file can’t be converted") }
        let name = url.deletingPathExtension().lastPathComponent
        let out = folder.appendingPathComponent(name).appendingPathExtension(format.ext)

        // One of several files that's already what was asked for.
        let asIs = format == .pdf ? options.pdf == .uncompressed : format.imageType == nil || options.ppi == nil
        if isAlready(format, url), asIs {
            try FileManager.default.copyItem(at: url, to: out)
            return Output(url: out)
        }
        var made = switch kind {
        case .pdf: try pdf(url, to: format, ppi: options.ppi ?? 200, name: name, in: folder, out: out, progress: progress)
        case .image: try image(url, to: format, ppi: options.ppi, out: out)
        case .video, .audio: try await media(url, kind: kind, to: format, out: out, progress: progress)
        case .document: try await document(url, to: format, folder: folder, out: out)
        }
        if format == .pdf, options.pdf != .uncompressed {
            let result = try shrink(out, to: options.pdf, name: name)
            made.note = result.note ?? made.note
            made.detail = result.detail
        }
        return made
    }

    // MARK: Pictures

    private static func write(_ image: CGImage, as format: Format, to out: URL, dpi: Double? = nil) throws {
        guard let type = format.imageType,
              let destination = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil)
        else { throw Failure("Couldn’t write the picture") }
        var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        if let dpi {
            options[kCGImagePropertyDPIWidth] = dpi
            options[kCGImagePropertyDPIHeight] = dpi
        }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure("Couldn’t write the picture") }
    }

    /// The picture the right way up, with its rotation applied rather than noted.
    private static func upright(_ source: CGImageSource, _ index: Int) -> CGImage? {
        let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let turn = info?[kCGImagePropertyOrientation] as? Int ?? 1
        if turn == 1 { return CGImageSourceCreateImageAtIndex(source, index, nil) }
        let side = max(info?[kCGImagePropertyPixelWidth] as? Int ?? 0,
                       info?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    private static func onWhite(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(.white)
        context.fill(all)
        context.draw(image, in: all)
        return context.makeImage()
    }

    private static func image(_ url: URL, to format: Format, ppi: Double?, out: URL) throws -> Output {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0 else { throw Failure("This picture couldn’t be read") }

        if format == .pdf {
            guard let context = CGContext(out as CFURL, mediaBox: nil, nil) else {
                throw Failure("Couldn’t write the PDF")
            }
            // Pages of a scanned TIFF belong together; frames of an animation don't.
            let isTIFF = (CGImageSourceGetType(source) as String?) == UTType.tiff.identifier
            for index in 0..<(isTIFF ? CGImageSourceGetCount(source) : 1) {
                try Task.checkCancellation()
                guard let page = upright(source, index) else { throw Failure("This picture couldn’t be read") }
                let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
                let dpi = max(info?[kCGImagePropertyDPIWidth] as? Double ?? 72, 72)
                var box = CGRect(x: 0, y: 0, width: Double(page.width) * 72 / dpi,
                                 height: Double(page.height) * 72 / dpi)
                context.beginPage(mediaBox: &box)
                context.draw(page, in: box)
                context.endPage()
            }
            context.closePDF()
            return Output(url: out)
        }

        let index = CGImageSourceGetPrimaryImageIndex(source)
        let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let clear = info?[kCGImagePropertyHasAlpha] as? Bool ?? false
        // JPEG has no transparency, and left alone it comes out black.
        if (format == .jpeg && clear) || format == .gif {
            guard let flat = upright(source, index),
                  let image = format == .jpeg ? onWhite(flat) : flat
            else { throw Failure("This picture couldn’t be read") }
            try write(image, as: format, to: out, dpi: ppi ?? info?[kCGImagePropertyDPIWidth] as? Double)
            return Output(url: out)
        }
        // Straight from the source, so the date, camera and rotation come along.
        guard let type = format.imageType,
              let destination = CGImageDestinationCreateWithURL(out as CFURL, type, 1, nil)
        else { throw Failure("Couldn’t write the picture") }
        var changes: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        if let ppi {
            changes[kCGImagePropertyDPIWidth] = ppi
            changes[kCGImagePropertyDPIHeight] = ppi
        }
        CGImageDestinationAddImageFromSource(destination, source, index, changes as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure("This picture couldn’t be converted") }
        return Output(url: out)
    }

    // MARK: PDFs

    private static func pdf(_ url: URL, to format: Format, ppi: Double, name: String, in folder: URL, out: URL,
                            progress: @Sendable (Double) -> Void) throws -> Output {
        guard let document = PDFDocument(url: url) else { throw Failure("This PDF couldn’t be read") }
        guard !document.isLocked else { throw Failure("This PDF is locked with a password") }

        if format == .pdf {
            try FileManager.default.copyItem(at: url, to: out)
            return Output(url: out)
        }
        if format == .txt {
            let text = document.string ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Failure("There’s no text in this PDF")
            }
            try text.write(to: out, atomically: true, encoding: .utf8)
            return Output(url: out)
        }

        let count = document.pageCount
        guard count > 0 else { throw Failure("This PDF has no pages") }
        var pages = folder
        if count > 1 {
            pages = folder.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        }
        let digits = String(count).count
        var reduced = false
        for index in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = document.page(at: index), let image = render(page, ppi: ppi) else {
                    throw Failure("Page \(index + 1) couldn’t be read")
                }
                let number = String(format: "%0\(digits)d", index + 1)
                let file = count == 1 ? out
                    : pages.appendingPathComponent("\(name) \(number)").appendingPathExtension(format.ext)
                try write(image.0, as: format, to: file, dpi: image.1)
                if image.1 < ppi - 1 { reduced = true }
            }
            progress(Double(index + 1) / Double(count))
        }
        return Output(url: count == 1 ? out : pages,
                      note: reduced ? "Large pages were made at less than \(Int(ppi)) ppi" : nil)
    }

    /// Ways to make a PDF smaller, gentlest first: pixels per inch and JPEG quality.
    private static let squeezes: [(ppi: Double, quality: Double)] = [
        (300, 0.8), (220, 0.7), (150, 0.5), (120, 0.4), (96, 0.3), (72, 0.2), (50, 0.1), (36, 0),
    ]

    /// Makes a finished PDF smaller by storing its pictures more tightly.
    private static func shrink(_ file: URL, to size: PDFSize, name: String) throws -> (note: String?, detail: String?) {
        func bytes(_ url: URL) -> Int {
            (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? .max
        }
        let before = bytes(file)
        var best: URL?, bestBytes = before
        var tries: [URL] = []
        defer { tries.forEach { try? FileManager.default.removeItem(at: $0) } }

        // The size a step comes out at. The smallest so far is kept, so a PDF that
        // was already tight never gets bigger.
        func attempt(_ step: Int) throws -> (URL, Int) {
            try Task.checkCancellation()
            let out = file.deletingLastPathComponent().appendingPathComponent(".squeeze-\(step).pdf")
            tries.append(out)
            try autoreleasepool {
                guard let document = PDFDocument(url: file) else { throw Failure("This PDF couldn’t be read") }
                // A photo saved as a page a metre wide is really a page of ordinary
                // size, so big pages count as that.
                let side = (0..<document.pageCount).compactMap { document.page(at: $0)?.bounds(for: .mediaBox).size }
                    .map { max($0.width, $0.height) }.max() ?? 842
                let scale = min(1, 1010 / max(side, 1))
                let pictures: [String: Any] = [
                    "Compression Quality": squeezes[step].quality, "ImageCompression": "ImageJPEGCompress",
                    "ImageScaleSettings": ["ImageResolution": squeezes[step].ppi * scale, "ImageScaleInterpolate": 3,
                                           "ImageSizeMax": 0, "ImageSizeMin": 0],
                ]
                guard let filter = QuartzFilter(properties: [
                    "Domains": ["Applications": true], "FilterType": 1, "Name": "Lagoon",
                    "FilterData": ["ColorSettings": ["ImageSettings": pictures]],
                ]), document.write(to: out, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter])
                else { throw Failure("This PDF couldn’t be compressed") }
            }
            return (out, bytes(out))
        }

        var limit: Int?
        switch size {
        case .uncompressed: return (nil, nil)
        case .compressed, .smallest:
            let (url, count) = try attempt(size == .compressed ? 2 : 5)
            if count < before { best = url; bestBytes = count }
        case .under(let most):
            limit = most
            guard before > most else { return (nil, "\(megabytes(before)), already under \(megabytes(most))") }
            // The gentlest step that fits.
            var low = 0, high = squeezes.count
            while low < high {
                let middle = (low + high) / 2
                let (url, count) = try attempt(middle)
                if count <= most {
                    best = url; bestBytes = count
                    high = middle
                } else {
                    if bestBytes > most, count < bestBytes { best = url; bestBytes = count }
                    low = middle + 1
                }
            }
        }
        if let best { _ = try FileManager.default.replaceItemAt(file, withItemAt: best) }
        if let limit, bestBytes > limit {
            return ("“\(name)” can’t go below \(megabytes(bestBytes))", nil)
        }
        return (nil, best == nil ? "Already as small as it goes"
                : "\(megabytes(bestBytes)), down from \(megabytes(before))")
    }

    static func megabytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// A page at `ppi`, or less if it's so large the picture would be unwieldy.
    private static func render(_ page: PDFPage, ppi: Double) -> (CGImage, Double)? {
        var size = page.bounds(for: .cropBox).size
        if page.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(ppi / 72, 16000 / max(size.width, size.height),
                        (100_000_000 / (size.width * size.height)).squareRoot())
        guard let context = CGContext(data: nil, width: max(1, Int((size.width * scale).rounded())),
                                      height: max(1, Int((size.height * scale).rounded())),
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        return context.makeImage().map { ($0, 72 * scale) }
    }

    // MARK: Video and sound

    private static func media(_ url: URL, kind: Kind, to format: Format, out: URL,
                              progress: @escaping @Sendable (Double) -> Void) async throws -> Output {
        let ext = url.pathExtension.lowercased()
        let foreign = ffmpegVideo.contains(ext) || ffmpegAudio.contains(ext)
        let wantsSound = format != .mp4 && format != .mov
        let asset = AVURLAsset(url: url)

        if !foreign {
            let playable = (try? await asset.load(.isReadable)) ?? false
            guard playable else { throw Failure("This file couldn’t be read") }
            if try await asset.load(.hasProtectedContent) { throw Failure("This file is copy-protected") }
            if wantsSound, try await asset.loadTracks(withMediaType: .audio).isEmpty {
                throw Failure("There’s no sound in this video")
            }
        }
        if foreign || format == .mp3 {
            try await runFFmpeg(url, to: format, out: out, progress: progress)
            return Output(url: out)
        }
        switch format {
        case .mp4, .mov:
            let type: AVFileType = format == .mp4 ? .mp4 : .mov
            // Same picture and sound in a new wrapper where that's allowed, which
            // is quick and loses nothing. Otherwise it's encoded again.
            if await AVAssetExportSession.compatibility(ofExportPreset: AVAssetExportPresetPassthrough,
                                                        with: asset, outputFileType: type) {
                do {
                    try await export(asset, preset: AVAssetExportPresetPassthrough, as: type, to: out, progress)
                    return Output(url: out)
                } catch {
                    try Task.checkCancellation()
                    try? FileManager.default.removeItem(at: out)
                }
            }
            try await export(asset, preset: AVAssetExportPresetHighestQuality, as: type, to: out, progress)
        case .m4a:
            try await export(asset, preset: AVAssetExportPresetAppleM4A, as: .m4a, to: out, progress)
        default:
            try await decode(asset, to: format, out: out, progress: progress)
        }
        return Output(url: out)
    }

    private static func export(_ asset: AVAsset, preset: String, as type: AVFileType, to out: URL,
                               _ progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw Failure("This file couldn’t be converted")
        }
        nonisolated(unsafe) let watched = session
        let watcher = Task {
            for await state in watched.states(updateInterval: 0.2) {
                if case .exporting(let done) = state { progress(done.fractionCompleted) }
            }
        }
        defer { watcher.cancel() }
        try await session.export(to: out, as: type)
    }

    private static func decode(_ asset: AVAsset, to format: Format, out: URL,
                               progress: @Sendable (Double) -> Void) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first,
              let description = try await track.load(.formatDescriptions).first,
              let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee
        else { throw Failure("There’s no sound in this file") }
        let length = try await asset.load(.duration).seconds
        let rate = basic.mSampleRate
        let channels = min(Int(basic.mChannelsPerFrame), 2)
        // Anything finer than CD quality stays that way.
        let bits = basic.mBitsPerChannel > 16 ? 24 : 16

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        reader.add(output)
        var settings: [String: Any] = [
            AVFormatIDKey: format == .flac ? kAudioFormatFLAC : kAudioFormatLinearPCM,
            AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: bits,
        ]
        if format != .flac {
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = format == .aiff
        }
        let file = try AVAudioFile(forWriting: out, settings: settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: true)
        guard reader.startReading() else { throw Failure("This file couldn’t be read") }
        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); throw CancellationError() }
            let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                            frameCapacity: frames) else { continue }
            buffer.frameLength = frames
            CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                         into: buffer.mutableAudioBufferList)
            try file.write(from: buffer)
            if length > 0 { progress(CMSampleBufferGetPresentationTimeStamp(sample).seconds / length) }
        }
        guard reader.status == .completed else { throw Failure("This file couldn’t be read to the end") }
    }

    private static func runFFmpeg(_ url: URL, to format: Format, out: URL,
                                  progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let ffmpeg else { throw Failure("This needs ffmpeg, which isn’t installed") }
        let codec: [String] = switch format {
        case .mp3: ["-vn", "-c:a", "libmp3lame", "-q:a", "2"]
        case .m4a: ["-vn", "-c:a", "aac", "-b:a", "256k"]
        case .wav, .flac, .aiff: ["-vn"]
        default: ["-map", "0:v:0", "-map", "0:a:0?", "-c:v", "h264_videotoolbox", "-q:v", "65",
                  "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"]
        }
        let length = Mutex<Double>(0)
        let result = try await run(ffmpeg,
            ["-nostdin", "-hide_banner", "-y", "-progress", "pipe:2", "-i", "file:" + url.path]
            + codec + ["file:" + out.path]) { line in
                let line = line.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("Duration: ") {
                    let clock = line.dropFirst(10).prefix { $0 != "," }.split(separator: ":").compactMap { Double($0) }
                    if clock.count == 3 { length.set(clock[0] * 3600 + clock[1] * 60 + clock[2]) }
                } else if line.hasPrefix("out_time_us="), let done = Double(line.dropFirst(12)) {
                    let all = length.get()
                    if all > 0 { progress(min(done / 1_000_000 / all, 1)) }
                }
            }
        guard result.status == 0 else {
            try? FileManager.default.removeItem(at: out)
            let silent = result.text.contains("does not contain any stream")
            throw Failure(silent ? "There’s no sound in this video" : "This file couldn’t be converted")
        }
    }

    // MARK: Documents

    private static func document(_ url: URL, to format: Format, folder: URL, out: URL) async throws -> Output {
        let ext = url.pathExtension.lowercased()
        let isWord = ext == "docx" || ext == "doc"
        if format == .pdf {
            if isWord {
                try await wordToPDF(url, folder: folder, out: out)
            } else if ext == "html" || ext == "htm" {
                try await WebPrinter.print(url, readingFrom: url.deletingLastPathComponent(), to: out,
                                           paper: nil, margins: 36, isWord: false)
            } else {
                try await textToPDF(url, out: out)
            }
            return Output(url: out)
        }
        let kinds: [Format: String] = [.docx: "docx", .doc: "doc", .rtf: "rtf", .txt: "txt", .html: "html"]
        guard let kind = kinds[format] else { throw Failure("This file can’t be converted") }
        // -noload: a web page's pictures aren't fetched just to be thrown away.
        let result = try await run(URL(fileURLWithPath: "/usr/bin/textutil"),
            ["-noload", "-convert", kind, "-output", out.path, "--", url.path])
        guard result.status == 0, FileManager.default.fileExists(atPath: out.path) else {
            throw Failure("This document couldn’t be read")
        }
        let lost = format != .txt && hasPictures(url, ext: ext)
        return Output(url: out, note: lost ? "Text only, pictures were left out" : nil)
    }

    private static func hasPictures(_ url: URL, ext: String) -> Bool {
        switch ext {
        case "docx", "odt":
            // Names in a zip's directory aren't compressed, so they can be looked for as they are.
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
            return data.range(of: Data((ext == "docx" ? "word/media/" : "Pictures/").utf8)) != nil
        case "rtfd":
            let inside = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
            return inside.contains { !$0.hasPrefix(".") && !$0.lowercased().hasSuffix(".rtf") }
        case "rtf":
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
            return data.range(of: Data("\\pict".utf8)) != nil
        case "html", "htm":
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
            return data.range(of: Data("<img".utf8)) != nil
        default: return false
        }
    }

    /// Word files go through Quick Look, which keeps the pictures and tables that
    /// the text system drops.
    private static func wordToPDF(_ url: URL, folder: URL, out: URL) async throws {
        let work = folder.appendingPathComponent(".preview-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        _ = try await run(URL(fileURLWithPath: "/usr/bin/qlmanage"), ["-p", "-o", work.path, url.path], timeout: 60)
        let preview = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "qlpreview" }
        guard let preview, case let page = preview.appendingPathComponent("Preview.html"),
              FileManager.default.fileExists(atPath: page.path) else {
            throw Failure("This document couldn’t be read")
        }
        let info = NSDictionary(contentsOf: preview.appendingPathComponent("PreviewProperties.plist"))
        // The preview is a little wider than the paper; its viewport is the paper.
        let html = (try? String(contentsOf: page, encoding: .utf8)) ?? ""
        let width = html.firstMatch(of: #/name="viewport" content="width=(\d+)/#).flatMap { Double($0.1) }
        let height = (info?["Height"] as? Double).flatMap { $0 > 200 && $0 < 3000 ? $0 : nil }
        let paper = width.flatMap { w in height.map { CGSize(width: w, height: $0) } }
        try await WebPrinter.print(page, readingFrom: preview, to: out, paper: paper, margins: 72, isWord: true)
    }

    @MainActor
    private static func textToPDF(_ url: URL, out: URL) throws {
        let text: NSAttributedString
        if ["txt", "text"].contains(url.pathExtension.lowercased()) {
            var encoding = String.Encoding.utf8
            guard let string = (try? String(contentsOf: url, encoding: .utf8))
                    ?? (try? String(contentsOf: url, usedEncoding: &encoding))
                    ?? (try? String(contentsOf: url, encoding: .windowsCP1252))
            else { throw Failure("This document couldn’t be read") }
            text = NSAttributedString(string: string, attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black,
            ])
        } else {
            guard let read = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) else {
                throw Failure("This document couldn’t be read")
            }
            text = read
        }
        let info = savingInfo(to: out, paper: nil, margins: 72)
        let width = info.paperSize.width - 144
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        view.appearance = NSAppearance(named: .aqua)
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        view.textStorage?.setAttributedString(text)
        if let container = view.textContainer { view.layoutManager?.ensureLayout(for: container) }
        view.sizeToFit()
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard operation.run(), FileManager.default.fileExists(atPath: out.path) else {
            throw Failure("Couldn’t write the PDF")
        }
    }

    @MainActor
    fileprivate static func savingInfo(to out: URL, paper: CGSize?, margins: CGFloat) -> NSPrintInfo {
        let info = NSPrintInfo(dictionary: [.jobSavingURL: out])
        info.jobDisposition = .save
        info.paperSize = paper ?? NSPrintInfo.shared.paperSize
        info.topMargin = margins; info.bottomMargin = margins
        info.leftMargin = margins; info.rightMargin = margins
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        return info
    }

    // MARK: Running tools

    final class Mutex<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        func get() -> Value { lock.withLock { value } }
        func set(_ new: Value) { lock.withLock { value = new } }
    }

    /// Runs a tool to the end, stopping it if the task is cancelled.
    private static func run(_ tool: URL, _ arguments: [String], timeout: Double? = nil,
                            line: @escaping @Sendable (String) -> Void = { _ in }) async throws
        -> (status: Int32, text: String) {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardError = pipe
        let running = process
        try process.run()
        let timer = timeout.map { limit in
            Task { try await Task.sleep(for: .seconds(limit)); running.terminate() }
        }
        defer { timer?.cancel() }
        let text = await withTaskCancellationHandler {
            var all = ""
            do {
                for try await next in pipe.fileHandleForReading.bytes.lines {
                    line(next)
                    if all.utf8.count < 40_000 { all += next + "\n" }
                }
            } catch {}
            running.waitUntilExit()
            return all
        } onCancel: { running.terminate() }
        try Task.checkCancellation()
        return (process.terminationStatus, text)
    }
}

/// Prints a page to a PDF, broken into sheets, without showing it.
@MainActor
private final class WebPrinter: NSObject, WKNavigationDelegate {
    private var waiting: CheckedContinuation<Void, Error>?

    static func print(_ page: URL, readingFrom folder: URL, to out: URL, paper: CGSize?,
                      margins: CGFloat, isWord: Bool) async throws {
        let printer = WebPrinter()
        let info = Converter.savingInfo(to: out, paper: paper, margins: margins)
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        if isWord {
            // Quick Look draws the margins as padding around the whole document. On
            // paper they belong to each sheet, so the padding goes and the printer adds
            // them. WebKit prints pages at 80%, which the zoom undoes.
            let css = "body{zoom:1.25}body>div{padding:0!important;width:auto!important;min-height:0!important}"
            let script = "var s=document.createElement('style');s.textContent='\(css)';document.head.appendChild(s)"
            configuration.userContentController.addUserScript(
                WKUserScript(source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        let frame = NSRect(origin: .zero, size: info.paperSize)
        let web = WKWebView(frame: frame, configuration: configuration)
        web.navigationDelegate = printer
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = web
        defer { web.navigationDelegate = nil; window.contentView = nil }

        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            printer.waiting = done
            web.loadFileURL(page, allowingReadAccessTo: folder)
        }
        try Task.checkCancellation()
        let operation = web.printOperation(with: info)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = frame
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            printer.waiting = done
            operation.runModal(for: window, delegate: printer,
                               didRun: #selector(printed(_:success:context:)), contextInfo: nil)
        }
    }

    private func finish(_ error: Error? = nil) {
        let done = waiting
        waiting = nil
        if let error { done?.resume(throwing: error) } else { done?.resume() }
    }

    @objc private func printed(_ operation: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        finish(success ? nil : Converter.Failure("Couldn’t write the PDF"))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(Converter.Failure("This document couldn’t be read"))
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(Converter.Failure("This document couldn’t be read"))
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(Converter.Failure("This document couldn’t be read"))
    }
}
