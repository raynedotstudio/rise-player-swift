import Foundation

/// Follows the song, so that an extension with lyrics can ask which line is sung at every frame.
final class LyricsClock {
    private(set) var handle: OpaquePointer?

    init() { _ = rise_lyrics_clock_open(&handle) }
    deinit { rise_lyrics_clock_close(handle) }

    func sample(_ ms: Int64, playing: Bool) { if let handle { _ = rise_lyrics_clock_sample(handle, Double(ms), playing) } }
    func jump(_ ms: Int64) { if let handle { _ = rise_lyrics_clock_jump(handle, Double(ms)) } }
}
