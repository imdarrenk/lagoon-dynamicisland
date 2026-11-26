import AppKit
import AVFoundation
import Combine
import CoreImage
import os

let mirrorLog = Logger(subsystem: "app.dynamiclake", category: "mirror")

/// Front-camera preview for the Mirror tab. The camera starts when the tab
/// shows, and keeps running for a short grace period after the tab is left
/// or the island closes, so flicking back is instant; after that it stops
/// (and so does the green camera light).
@MainActor
final class MirrorService: ObservableObject {
    enum Access { case unknown, granted, denied, noCamera }

    @Published private(set) var access: Access = .unknown
    /// True once frames are flowing (the preview fades in).
    @Published private(set) var running = false {
        didSet { if running { failed = false } }
    }
    /// True once every retry has run out without a frame: the mirror shows
    /// a restart button in place of the camera glyph.
    @Published private(set) var failed = false
    /// The last frame, frozen as the island closes (the live Metal view has
    /// to leave before the close), so the picture shrinks away with it.
    @Published private(set) var still: CGImage?

    /// How long the camera stays on after the mirror goes off screen.
    static let stopGrace: TimeInterval = 5

    let session = AVCaptureSession()
    /// Latest camera frame, drawn by the Mirror tab's lens renderer.
    let frames = FrameStore()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "app.dynamiclake.mirror", qos: .userInitiated)
    private let frameQueue = DispatchQueue(label: "app.dynamiclake.mirror.frames", qos: .userInteractive)
    private var configured = false
    private var wanted = false
    private var stopTask: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init() {
        // The picture fades in on the first real frame, not on "started".
        frames.onFirstFrame = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.wanted else { return }
                    self.running = true
                }
            }
        }
        let nc = NotificationCenter.default
        // A runtime error or an interruption (another app grabbed the
        // camera) can leave the session stopped: start it again while the
        // mirror is still wanted. A session that is running is left alone,
        // since restarting it blanks the preview.
        for name in [AVCaptureSession.runtimeErrorNotification,
                     AVCaptureSession.interruptionEndedNotification] {
            observers.append(nc.addObserver(forName: name, object: session, queue: .main) { [weak self] n in
                MainActor.assumeIsolated {
                    let err = n.userInfo?[AVCaptureSessionErrorKey] as? NSError
                    mirrorLog.info("\(n.name.rawValue, privacy: .public) \(err?.localizedDescription ?? "", privacy: .public)")
                    guard let self, self.wanted else { return }
                    self.retry(after: 0.4)
                }
            })
        }
    }

    /// The tab appeared: ask for access in context, then start the camera.
    func start() {
        wanted = true
        retries = 0
        failed = false
        stopTask?.cancel(); stopTask = nil
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            access = .granted
            run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.access = ok ? .granted : .denied
                        if ok, self.wanted { self.run() }
                    }
                }
            }
        default:
            access = .denied
        }
    }

    /// The mirror left the screen: stop after the grace period unless it
    /// comes back first.
    func stop() {
        guard wanted, stopTask == nil else { return }
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.stopGrace))
            guard !Task.isCancelled else { return }
            self?.stopNow()
        }
    }

    func stopNow() {
        stopTask?.cancel(); stopTask = nil
        watchdog?.cancel(); watchdog = nil
        wanted = false
        running = false
        failed = false
        still = nil
        let session = session, frames = frames
        queue.async {
            if session.isRunning { session.stopRunning() }
            frames.reset()
        }
    }

    /// The restart button: cycle the camera from scratch.
    func restart() {
        guard access == .granted else { start(); return }
        wanted = true
        retries = 0
        failed = false
        stopTask?.cancel(); stopTask = nil
        running = false
        let session = session
        queue.async {
            if session.isRunning { session.stopRunning() }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if self.wanted { self.run() } }
            }
        }
    }

    func freeze() {
        still = running ? frames.snapshot() : nil
    }

    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
    }

    private func run() {
        if !configured {
            guard let device = Self.frontCamera,
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                access = .noCamera
                return
            }
            session.beginConfiguration()
            // 720p is plenty for a preview this size, and lighter than 1080p.
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            session.addInput(input)
            // BGRA frames for Metal; the shader mirrors them.
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(frames, queue: frameQueue)
            if session.canAddOutput(output) { session.addOutput(output) }
            session.commitConfiguration()
            configured = true
        }
        let session = session, frames = frames
        queue.async {
            let wasRunning = session.isRunning
            if !wasRunning {
                frames.reset()
                session.startRunning()
            }
            let ok = session.isRunning
            let hasFrame = frames.hasFrame
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.wanted else { return }
                    if !ok { self.retry(after: 0.5) }
                    // Back inside the grace period: frames are already flowing.
                    else if hasFrame { self.running = true }
                }
            }
        }
        // startRunning can return without frames ever arriving (camera
        // still waking, or held by a stop that just finished): if nothing
        // shows soon, cycle the session once more.
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, self.wanted, !self.running else { return }
            self.retry(after: 0, force: true)
        }
    }

    private var retries = 0
    /// `force` cycles a session that runs but sends no frames.
    private func retry(after delay: TimeInterval, force: Bool = false) {
        guard retries < 3 else {
            if wanted, !running {
                mirrorLog.info("camera gave up after retries")
                failed = true
            }
            return
        }
        retries += 1
        let session = session, frames = frames
        queue.asyncAfter(deadline: .now() + delay) {
            if session.isRunning {
                guard force, !frames.hasFrame else { return }
                session.stopRunning()
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if self.wanted { self.run() } }
            }
        }
    }

    /// The built-in FaceTime camera, else whatever camera macOS picks.
    private static var frontCamera: AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
    }
}

/// Holds the newest camera frame for the renderer. Written on the capture
/// queue, read on the main thread at draw time.
final class FrameStore: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?
    private var seq: UInt64 = 0
    private var notified = false
    var onFirstFrame: (() -> Void)?

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lock.lock()
        buffer = pb
        seq &+= 1
        let first = !notified
        notified = true
        lock.unlock()
        if first { onFirstFrame?() }
    }

    /// The newest frame and its sequence number (changes with every frame).
    func latest() -> (CVPixelBuffer, UInt64)? {
        lock.lock(); defer { lock.unlock() }
        guard let buffer else { return nil }
        return (buffer, seq)
    }

    var hasFrame: Bool {
        lock.lock(); defer { lock.unlock() }
        return buffer != nil
    }

    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// The newest frame as a mirrored image.
    func snapshot() -> CGImage? {
        guard let (pb, _) = latest() else { return nil }
        let image = CIImage(cvPixelBuffer: pb).oriented(.upMirrored)
        return Self.ciContext.createCGImage(image, from: image.extent)
    }

    /// Drop the held frame (camera stopping) so the next start fades in fresh.
    func reset() {
        lock.lock()
        buffer = nil
        notified = false
        lock.unlock()
    }
}
