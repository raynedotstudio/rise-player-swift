import AppKit
import CoreAudio

/// The speakers and headphones this Mac can play on, with those macOS is connected to by AirPlay or Bluetooth.
enum MacOutputs {
    struct Device {
        let id: AudioObjectID, uid, name: String, transport: UInt32

        var symbol: String {
            switch transport {
            case kAudioDeviceTransportTypeAirPlay: "airplayaudio"
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: "headphones"
            case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: "display"
            case kAudioDeviceTransportTypeBuiltIn: "laptopcomputer"
            default: "hifispeaker"
            }
        }
        /// What mpv calls it.
        var engineName: String { "coreaudio/" + uid }
    }

    private static func address(_ what: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: what, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func number(_ of: AudioObjectID, _ what: AudioObjectPropertySelector) -> UInt32? {
        var place = address(what), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(of, &place, 0, nil, &size, &value) == noErr ? value : nil
    }

    private static func text(_ of: AudioObjectID, _ what: AudioObjectPropertySelector) -> String? {
        var place = address(what), value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(of, &place, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static var all: [Device] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var place = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &place, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &place, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), room: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &room) == noErr, room > 0, number(id, kAudioDevicePropertyIsHidden) != 1,
                  let uid = text(id, kAudioDevicePropertyDeviceUID), let name = text(id, kAudioObjectPropertyName) else { return nil }
            return Device(id: id, uid: uid, name: name, transport: number(id, kAudioDevicePropertyTransportType) ?? 0)
        }
    }

    /// The one the Mac itself plays on.
    static var usual: AudioObjectID? { number(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice) }

    /// As in Control Centre, for everything on the Mac. Apple Music and Spotify play where the Mac does, and nowhere else.
    @discardableResult
    static func use(_ device: Device) -> Bool {
        var place = address(kAudioHardwarePropertyDefaultOutputDevice), id = device.id
        return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &place, 0, nil, UInt32(MemoryLayout<AudioObjectID>.size), &id) == noErr
    }
}
