import CoreGraphics
import Foundation
import IOSurface

/// The pictures of something that moves, in memory the app and the screen share. There are only ever a few of them, used again and again: a new one
/// for every picture comes to hundreds of megabytes in a large window, as the system keeps a copy of each for a while.
final class Frames: @unchecked Sendable {
    private var kept: [IOSurface] = []
    private var rows: UnsafeMutableBufferPointer<UInt32>?
    private var last = 0
    static let most = 4

    /// Has `read` fill one the screen is done with, with rows of BGRA. Nil when all are in use, or nothing was read.
    func next(_ width: Int, _ height: Int, _ read: (UnsafeMutablePointer<UInt32>, Int) -> Bool) -> IOSurface? {
        guard width > 0, height > 0 else { return nil }
        if kept.first.map({ $0.width != width || $0.height != height }) ?? false { clear() }
        guard let surface = free(width, height) else { return nil }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        if surface.bytesPerRow == width * 4 {
            return read(surface.baseAddress.assumingMemoryBound(to: UInt32.self), width * height) ? surface : nil
        }
        // The system wants its rows longer than they are read.
        let rows = rows ?? .allocate(capacity: width * height)
        self.rows = rows
        guard let from = rows.baseAddress, read(from, rows.count) else { return nil }
        for row in 0..<height { memcpy(surface.baseAddress + row * surface.bytesPerRow, from + row * width, width * 4) }
        return surface
    }

    private func free(_ width: Int, _ height: Int) -> IOSurface? {
        // The one used the longest ago first, as the newest may not have reached the screen yet.
        for step in 1...max(kept.count, 1) where !kept.isEmpty {
            let place = (last + step) % kept.count
            if place != last, !kept[place].isInUse { last = place; return kept[place] }
        }
        guard kept.count < Self.most, let made = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: 0x4247_5241 as UInt32]) else { return nil }
        IOSurfaceSetValue(made, kIOSurfaceColorSpace, CGColorSpace.sRGB)
        kept.append(made)
        last = kept.count - 1
        return made
    }

    func clear() {
        kept = []
        last = 0
        rows?.deallocate()
        rows = nil
    }

    deinit { rows?.deallocate() }
}
