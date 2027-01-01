import AppKit
import ImageIO
import IOSurface

/// Pictures whose pixels the app and the screen share. An ordinary one is there twice, once as it was read and once as the
/// system copied it to draw it, which for the covers of a library comes to hundreds of megabytes.
extension NSImage {
    private static var key: UInt8 = 0

    /// What to give a layer to show.
    var drawn: Any { objc_getAssociatedObject(self, &Self.key) ?? self }

    /// No side of it is longer than `pixels`.
    static func shared(_ data: Data, atMost pixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return shared(source, pixels)
    }

    static func shared(file: String, atMost pixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: file) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return shared(source, pixels)
    }

    private static func shared(_ source: CGImageSource, _ pixels: Int) -> NSImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
                                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCache: false]
        return autoreleasepool { CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).flatMap(shared) }
    }

    static func shared(_ image: CGImage) -> NSImage? {
        shared(image.width, image.height) { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
    }

    static func shared(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) -> NSImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: 0x4247_5241 as UInt32]) else { return nil }
        let how = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        surface.lock(options: [], seed: nil)
        let canvas = CGContext(data: surface.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: space, bitmapInfo: how)
        canvas?.interpolationQuality = .high
        canvas.map(draw)
        surface.unlock(options: [], seed: nil)
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, CGColorSpace.sRGB)
        // For whoever draws it by hand, from the same pixels.
        guard canvas != nil,
              let pixels = CGDataProvider(dataInfo: Unmanaged.passRetained(surface).toOpaque(), data: surface.baseAddress, size: surface.bytesPerRow * height,
                                          releaseData: { surface, _, _ in surface.map { Unmanaged<IOSurface>.fromOpaque($0).release() } }),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: surface.bytesPerRow, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: how), provider: pixels, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let made = NSImage(cgImage: image, size: NSSize(width: width, height: height))
        objc_setAssociatedObject(made, &key, surface, .OBJC_ASSOCIATION_RETAIN)
        return made
    }
}
