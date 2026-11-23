import AppKit
import AVFoundation
import Combine

/// Front-camera preview for the Mirror tab. The camera runs only while the
/// tab is on screen; leaving the tab or closing the island stops it (and the
/// green camera light) straight away.
@MainActor
final class MirrorService: ObservableObject {
    enum Access { case unknown, granted, denied, noCamera }

    @Published private(set) var access: Access = .unknown
    /// True once the first frames are flowing (the preview fades in).
    @Published private(set) var running = false

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "app.dynamiclake.mirror", qos: .userInitiated)
    private var configured = false
    private var wanted = false
    private var startObserver: NSObjectProtocol?

    init() {
        startObserver = NotificationCenter.default.addObserver(
            forName: AVCaptureSession.didStartRunningNotification, object: session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.wanted else { return }
                self.running = true
            }
        }
    }

    /// The tab appeared: ask for access in context, then start the camera.
    func start() {
        wanted = true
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

    func stop() {
        wanted = false
        running = false
        let session = session
        queue.async { if session.isRunning { session.stopRunning() } }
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
            session.commitConfiguration()
            configured = true
        }
        let session = session
        queue.async { if !session.isRunning { session.startRunning() } }
    }

    /// The built-in FaceTime camera, else whatever camera macOS picks.
    private static var frontCamera: AVCaptureDevice? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified)
            ?? AVCaptureDevice.default(for: .video)
    }
}
