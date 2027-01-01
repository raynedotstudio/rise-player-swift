import AppKit
import AVFoundation
import CoreAudio
import os

/// Brings the sound of a program that plays for this app to the AirPlay speakers, which only what the app plays itself goes to.
///
/// It takes what the program plays, which the Mac then does not play any more, and plays it with AVFoundation. macOS asks the listener whether the app may. Until real sound came, the program goes on being heard on the Mac.
final class Relay: @unchecked Sendable {
    /// What it does changed. On the main thread.
    var changed: () -> Void = {}
    /// The program is heard through this now.
    var isCarrying: Bool { state.withLock { $0.carries } }
    /// How far what is heard is behind the program.
    var behind: Double { state.withLock { $0.carries ? $0.behind : 0 } }
    /// Since when there is only silence, which is all one without permission gets.
    var silentSince: Date? { state.withLock { $0.silentSince } }

    private struct State { var carries = false, behind = 0.0, silentSince: Date?, process: pid_t? }
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Opens and closes, which takes a moment.
    private let work = DispatchQueue(label: "Rise relay")
    /// Takes the sound. All that follows is only used there.
    private let sound = DispatchQueue(label: "Rise relay sound", qos: .userInteractive)
    private var renderer: AVSampleBufferAudioRenderer?
    private var synchronizer: AVSampleBufferRenderSynchronizer?
    private var next = CMTime.zero
    private var runs = false
    /// What a speaker has to have before it starts, so that it doesn't run dry.
    private static let lead = 1.0
    private static let log = Logger(subsystem: "studio.rayne.rise.player", category: "airplay")

    // MARK: What it takes the sound of

    /// To be called now and then, as the program can be a new one.
    func follow(_ process: pid_t?) {
        guard state.withLock({ state in
            defer { state.process = process }
            return state.process != process
        }) else { return }
        work.async { [self] in
            close()
            if let process { open(process, silences: false) }
        }
    }

    /// The listener wants to hear something else at once: what is on its way is not played.
    func drop() { sound.async { [self] in rest() } }

    /// The program of a name that this one started.
    static func child(named name: String) -> pid_t? {
        var ids = [pid_t](repeating: 0, count: 64)
        let count = proc_listchildpids(getpid(), &ids, Int32(ids.count * MemoryLayout<pid_t>.size))
        return ids.prefix(Int(max(0, min(count, 64)))).first { id in
            var words = [CChar](repeating: 0, count: 256)
            return id > 0 && proc_name(id, &words, 256) > 0 && String(cString: words) == name
        }
    }

    // MARK: The tap

    private var tap = AudioObjectID(0), device = AudioObjectID(0), procedure: AudioDeviceIOProcID?

    private func open(_ process: pid_t, silences: Bool) {
        var id = process, object = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var ask = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let found = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &ask, UInt32(MemoryLayout<pid_t>.size), &id, &size, &object)
        // It has no part in sound until it first plays, so that is asked again.
        guard found == noErr, object != 0 else { return state.withLock { $0.process = nil } }
        let about = CATapDescription(stereoMixdownOfProcesses: [object])
        about.isPrivate = true
        about.muteBehavior = silences ? .mutedWhenTapped : .unmuted
        var format = AudioStreamBasicDescription(), description: CMAudioFormatDescription?
        size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        ask.mSelector = kAudioTapPropertyFormat
        let uid = about.uuid.uuidString
        let parts: [String: Any] = [kAudioAggregateDeviceUIDKey: "rise-relay-\(uid)", kAudioAggregateDeviceNameKey: "Rise Player", kAudioAggregateDeviceIsPrivateKey: true,
                                    kAudioAggregateDeviceTapAutoStartKey: true,
                                    kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: uid, kAudioSubTapDriftCompensationKey: true]]]
        var status = AudioHardwareCreateProcessTap(about, &tap)
        if status == noErr { status = AudioObjectGetPropertyData(tap, &ask, 0, nil, &size, &format) }
        if status == noErr { status = CMAudioFormatDescriptionCreate(allocator: nil, asbd: &format, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description) }
        if status == noErr { status = AudioHardwareCreateAggregateDevice(parts as CFDictionary, &device) }
        if status == noErr, let description {
            let rate = CMTimeScale(format.mSampleRate), width = Int(max(format.mBytesPerFrame, 1))
            status = AudioDeviceCreateIOProcIDWithBlock(&procedure, device, sound) { [weak self] _, list, _, _, _ in
                self?.take(list, description, rate, width, from: process, silences: silences)
            }
        }
        if status == noErr { status = AudioDeviceStart(device, procedure) }
        guard status == noErr else {
            Self.log.error("Could not take the sound of a helper: \(status).")
            close()
            return state.withLock { $0.process = nil }
        }
        state.withLock { ($0.carries, $0.silentSince) = (silences, silences ? nil : Date()) }
        if silences { Self.log.notice("A helper's sound goes to AirPlay.") }
        DispatchQueue.main.async { self.changed() }
    }

    private func close() {
        if let procedure {
            AudioDeviceStop(device, procedure)
            AudioDeviceDestroyIOProcID(device, procedure)
        }
        if device != 0 { AudioHardwareDestroyAggregateDevice(device) }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        (tap, device, procedure) = (0, 0, nil)
        let did = state.withLock { state in
            defer { (state.carries, state.silentSince, state.behind) = (false, nil, 0) }
            return state.carries
        }
        sound.async { [self] in
            rest()
            (renderer, synchronizer) = (nil, nil)
        }
        if did { DispatchQueue.main.async { self.changed() } }
    }

    // MARK: The sound

    private var isTurning = false

    private func take(_ list: UnsafePointer<AudioBufferList>, _ format: CMAudioFormatDescription, _ rate: CMTimeScale, _ width: Int, from process: pid_t, silences: Bool) {
        let bytes = Int(list.pointee.mBuffers.mDataByteSize), frames = bytes / width
        guard frames > 0, let data = list.pointee.mBuffers.mData else { return }
        guard silences else {
            // Now it may listen, and there is something to hear, so the Mac can be silent.
            guard !isTurning, UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: bytes / 4).contains(where: { $0 != 0 }) else { return }
            isTurning = true
            return work.async { [self] in
                if state.withLock({ $0.process == process }) {
                    close()
                    open(process, silences: true)
                }
                sound.async { self.isTurning = false }
            }
        }
        if renderer == nil || renderer?.status == .failed { build() }
        guard let renderer, let synchronizer else { return }
        let now = synchronizer.currentTime()
        if runs, CMTimeGetSeconds(next - now) < 0.03 {
            // It ran dry, as after a pause.
            next = now + CMTime(seconds: Self.lead, preferredTimescale: rate)
        }
        let ahead = CMTimeGetSeconds(next - now)
        if ahead > 12 { return rest() }
        var buffer: CMSampleBuffer?
        guard CMAudioSampleBufferCreateWithPacketDescriptions(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format,
                                                              sampleCount: frames, presentationTimeStamp: next, packetDescriptions: nil, sampleBufferOut: &buffer) == noErr, let buffer,
              CMSampleBufferSetDataBufferFromAudioBufferList(buffer, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: list) == noErr else { return }
        renderer.enqueue(buffer)
        next = next + CMTime(value: CMTimeValue(frames), timescale: rate)
        if !runs, CMTimeGetSeconds(next) >= Self.lead {
            runs = true
            // The system itself waits longer where the speaker needs more.
            synchronizer.setRate(1, time: .zero)
        }
        state.withLock { $0.behind = max(0, ahead) }
    }

    private func build() {
        let (renderer, synchronizer) = (AVSampleBufferAudioRenderer(), AVSampleBufferRenderSynchronizer())
        synchronizer.addRenderer(renderer)
        (self.renderer, self.synchronizer, runs, next) = (renderer, synchronizer, false, .zero)
    }

    private func rest() {
        synchronizer?.setRate(0, time: .zero)
        renderer?.flush()
        (runs, next) = (false, .zero)
        state.withLock { $0.behind = 0 }
    }
}
