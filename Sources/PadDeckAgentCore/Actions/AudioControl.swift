import AudioToolbox
import CoreAudio
import PadDeckKit

/// Default output and input device volume and mute through CoreAudio. Thread-safe.
enum AudioControl {
    static func defaultDevice(input: Bool) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    static func name(of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var name: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    private static func address(_ selector: AudioObjectPropertySelector, input: Bool) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func volume(of device: AudioDeviceID, input: Bool) -> Double? {
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, input: input)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var volume = Float32(0)
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr else { return nil }
        return Double(volume)
    }

    @discardableResult
    static func setVolume(_ level: Double, of device: AudioDeviceID, input: Bool) -> Bool {
        var address = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, input: input)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var volume = Float32(min(1, max(0, level)))
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume) == noErr
    }

    static func isMuted(_ device: AudioDeviceID, input: Bool) -> Bool? {
        var address = address(kAudioDevicePropertyMute, input: input)
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var muted = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr else { return nil }
        return muted != 0
    }

    @discardableResult
    static func setMuted(_ muted: Bool, _ device: AudioDeviceID, input: Bool) -> Bool {
        var address = address(kAudioDevicePropertyMute, input: input)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var value = UInt32(muted ? 1 : 0)
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    static func currentState() -> AudioState {
        let output = defaultDevice(input: false)
        let input = defaultDevice(input: true)
        return AudioState(
            outputDevice: output.flatMap(name(of:)),
            outputVolume: output.flatMap { volume(of: $0, input: false) },
            outputMuted: output.flatMap { isMuted($0, input: false) } ?? false,
            inputDevice: input.flatMap(name(of:)),
            inputMuted: input.flatMap { isMuted($0, input: true) }
        )
    }
}
