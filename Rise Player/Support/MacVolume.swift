import AudioToolbox
import CoreAudio

/// The volume of the Mac's sound output, which is the only one MusicKit's songs have.
@MainActor
enum MacVolume {
    private static var output: AudioObjectID? {
        var id = AudioObjectID(0)
        return read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, &id) && id != 0 ? id : nil
    }

    private static func place(_ what: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: what, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func read<T: BitwiseCopyable>(_ id: AudioObjectID, _ what: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope, _ value: inout T) -> Bool {
        var at = place(what, scope), size = UInt32(MemoryLayout<T>.size)
        return AudioObjectHasProperty(id, &at) && AudioObjectGetPropertyData(id, &at, 0, nil, &size, &value) == noErr
    }

    @discardableResult
    private static func write<T: BitwiseCopyable>(_ what: AudioObjectPropertySelector, _ value: T) -> Bool {
        guard let id = output else { return false }
        var at = place(what, kAudioObjectPropertyScopeOutput), can = DarwinBoolean(false), value = value
        guard AudioObjectHasProperty(id, &at), AudioObjectIsPropertySettable(id, &at, &can) == noErr, can.boolValue else { return false }
        return AudioObjectSetPropertyData(id, &at, 0, nil, UInt32(MemoryLayout<T>.size), &value) == noErr
    }

    /// From 0 to 100. Nil for an output that has none, as many displays.
    static var percent: Int? {
        if AirPlay.shared.isHeard { return AirPlay.shared.percent }
        var level = Float32(0)
        guard let id = output, read(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput, &level) else { return nil }
        return Int((level * 100).rounded())
    }

    static func set(_ percent: Int) {
        if AirPlay.shared.isHeard { return AirPlay.shared.set(percent) }
        write(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(min(max(percent, 0), 100)) / 100)
    }

    static var isMuted: Bool {
        if AirPlay.shared.isHeard { return AirPlay.shared.isMuted }
        var on = UInt32(0)
        guard let id = output else { return false }
        return read(id, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, &on) && on != 0
    }

    static func mute(_ on: Bool) { if AirPlay.shared.isHeard { AirPlay.shared.mute(on) } else { write(kAudioDevicePropertyMute, UInt32(on ? 1 : 0)) } }
}
