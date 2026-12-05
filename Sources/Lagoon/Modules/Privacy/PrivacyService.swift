import Combine
import CoreAudio
import CoreMediaIO
import Foundation

/// Notices when an app turns the camera or microphone on, and gives the
/// island a short heads-up in the matching colour: green for the camera,
/// orange for the microphone (the same colours as the menu bar dot).
/// Event driven: CoreMediaIO and CoreAudio call back when a device starts
/// or stops, so nothing is polled. Our own mirror is left out.
@MainActor
final class PrivacyService: ObservableObject {
    enum Kind { case camera, microphone }

    /// What the island is showing right now.
    @Published private(set) var kind: Kind = .camera
    @Published private(set) var eventSerial = 0

    private let controller: IslandController
    private let mirror: MirrorService
    private var started = false
    private var cameraOn = false
    private var micOn = false
    /// Camera devices we've put a listener on.
    private var cameras: Set<CMIOObjectID> = []
    private var micDevice: AudioObjectID = 0

    init(controller: IslandController, mirror: MirrorService) {
        self.controller = controller
        self.mirror = mirror
    }

    func start() {
        guard !started else { return }
        started = true
        watchCameraList()
        refreshCameras()
        watchDefaultInput()
        refreshMic()
        // Quiet on launch: only changes from here on get a heads-up.
        cameraOn = Self.anyCameraRunning(cameras)
        micOn = Self.isRunning(micDevice)
    }

    // MARK: Changes

    private func cameraChanged() {
        let on = Self.anyCameraRunning(cameras)
        guard on != cameraOn else { return }
        cameraOn = on
        // The mirror tab is us: the island is already showing the camera.
        if on, !mirror.running { announce(.camera) }
    }

    private func micChanged() {
        let on = Self.isRunning(micDevice)
        guard on != micOn else { return }
        micOn = on
        // Camera and mic together (a call): the camera note says enough.
        if on, !(cameraOn && !mirror.running) { announce(.microphone) }
    }

    private func announce(_ k: Kind) {
        kind = k
        eventSerial &+= 1
        islandLog.info("privacy: \(k == .camera ? "camera" : "microphone", privacy: .public) on")
        controller.register(Activity(id: .privacy, priority: .device, lifetime: 3, wideWings: true))
    }

    // MARK: Camera (CoreMediaIO)

    private func watchCameraList() {
        var addr = Self.cmioAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &addr, .main) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.refreshCameras() }
        }
    }

    /// Puts a listener on every camera we haven't seen (one plugged in later too).
    private func refreshCameras() {
        var addr = Self.cmioAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == 0, size > 0 else { return }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &addr, 0, nil, size, &used, &ids) == 0 else { return }
        for id in ids where !cameras.contains(id) {
            cameras.insert(id)
            var running = Self.cmioAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
            CMIOObjectAddPropertyListenerBlock(id, &running, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.cameraChanged() }
            }
        }
        cameras.formIntersection(ids)
    }

    private static func anyCameraRunning(_ ids: Set<CMIOObjectID>) -> Bool {
        ids.contains { id in
            var addr = cmioAddress(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere))
            var on: UInt32 = 0
            var used: UInt32 = 0
            let r = CMIOObjectGetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &on)
            return r == 0 && on != 0
        }
    }

    private static func cmioAddress(_ selector: CMIOObjectPropertySelector) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector,
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    // MARK: Microphone (CoreAudio)

    private func watchDefaultInput() {
        var addr = Self.audioAddress(kAudioHardwarePropertyDefaultInputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.refreshMic()
                self?.micChanged()
            }
        }
    }

    /// Follows the default input: a headset mic plugged in becomes the one watched.
    private func refreshMic() {
        var addr = Self.audioAddress(kAudioHardwarePropertyDefaultInputDevice)
        var id: AudioObjectID = 0
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr,
              id != micDevice else { return }
        micDevice = id
        var running = Self.audioAddress(kAudioDevicePropertyDeviceIsRunningSomewhere)
        AudioObjectAddPropertyListenerBlock(id, &running, .main) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.micDevice == id else { return }
                self.micChanged()
            }
        }
    }

    private static func isRunning(_ id: AudioObjectID) -> Bool {
        guard id != 0 else { return false }
        var addr = audioAddress(kAudioDevicePropertyDeviceIsRunningSomewhere)
        var on: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &on) == noErr && on != 0
    }

    private static func audioAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}
