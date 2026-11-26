import AudioToolbox
import CoreAudio
import Foundation

/// The default output device's volume and mute, through Core Audio.
enum SystemVolume {
    private static func device() -> AudioObjectID? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return err == noErr && id != 0 ? id : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static var volume: Float? {
        get {
            guard let d = device() else { return nil }
            var v = Float32(0); var size = UInt32(MemoryLayout<Float32>.size)
            var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : nil
        }
        set {
            guard let d = device(), var v = newValue else { return }
            var a = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
        }
    }

    static var muted: Bool? {
        get {
            guard let d = device() else { return nil }
            var v = UInt32(0); var size = UInt32(MemoryLayout<UInt32>.size)
            var a = address(kAudioDevicePropertyMute)
            return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v != 0 : nil
        }
        set {
            guard let d = device(), let newValue else { return }
            var v = UInt32(newValue ? 1 : 0)
            var a = address(kAudioDevicePropertyMute)
            AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v)
        }
    }
}
