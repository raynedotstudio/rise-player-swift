import AppKit
import IOSurface
import Metal
import QuartzCore

/// Draws what the viewer sees of a 360° or 180° video. mpv has a shader for this, but only draws with
/// the processor here, so its whole picture is given to the graphics card instead.
@MainActor
final class SphereRenderer {
    let layer = CAMetalLayer()
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var texture: MTLTexture?
    /// The size of the film itself, as the lines between the sides of a cube are counted in its pixels.
    private var film = NSSize.zero
    private var drawn: LookAround.View?

    // The projections are those of mpv360 by Kacper Michajłow (MIT licence), put in Metal's words.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct View { float yaw, pitch, fov, aspect; float2 film; int layout; };
    struct Corner { float4 at [[position]]; float2 uv; };
    vertex Corner corner(uint id [[vertex_id]]) {
        float2 p = float2(id == 1 ? 3 : -1, id == 2 ? 3 : -1);
        return { float4(p, 0, 1), float2(p.x, -p.y) };
    }
    static float2 round_the_world(float3 d) { return float2((atan2(d.x, d.z) + M_PI_F) / (2 * M_PI_F), (asin(clamp(d.y, -1.0, 1.0)) + M_PI_F / 2) / M_PI_F); }
    static float2 cube(float3 d, float2 size) {
        float3 a = abs(d); int face; float3 v;
        if (a.x >= a.y && a.x >= a.z) { face = d.x > 0 ? 2 : 0; v = d.x > 0 ? float3(-d.z, d.y, d.x) : float3(d.z, d.y, -d.x); }
        else if (a.y >= a.z) { face = d.y > 0 ? 3 : 5; v = d.y > 0 ? float3(d.x, -d.z, d.y) : float3(d.x, d.z, -d.y); }
        else { face = d.z > 0 ? 1 : 4; v = d.z > 0 ? d : float3(-d.x, d.y, -d.z); }
        float2 uv = float2(atan2(v.x, v.z), atan2(v.y, v.z)) * (2 / M_PI_F) + 0.5;
        if (face == 3 || face == 5) uv = float2(uv.y, 1 - uv.x); else if (face == 4) uv = float2(1 - uv.y, uv.x);
        float2 border = 2 / size, side = float2((1 - 2 * border.x) / 3, 0.5);
        float2 from = float2(face % 3, face / 3) * side;
        return mix(from + border, from + side + float2(border.x, -border.y), uv);
    }
    fragment float4 seen(Corner in [[stage_in]], constant View &view [[buffer(0)]], texture2d<float> film [[texture(0)]]) {
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float wide = tan(view.fov / 2);
        float3 d = normalize(float3(in.uv * float2(wide, wide / view.aspect), 1));
        float cp = cos(view.pitch), sp = sin(view.pitch), cy = cos(view.yaw), sy = sin(view.yaw);
        d = float3(d.x, d.y * cp - d.z * sp, d.y * sp + d.z * cp);
        d = float3(d.x * cy + d.z * sy, d.y, -d.x * sy + d.z * cy);
        float2 size = view.film, edge = 0.5 / size, at = round_the_world(d);
        switch (view.layout) {
        case 1: at.y = clamp(at.y * 0.5, edge.y, 0.5 - edge.y); break;
        case 2: at.x = clamp(at.x * 0.5, edge.x, 0.5 - edge.x); break;
        case 3: if (d.z < 0) return float4(0, 0, 0, 1); at.x = at.x * 2 - 0.5; break;
        case 4: if (d.z < 0) return float4(0, 0, 0, 1); at.x = clamp(at.x - 0.25, edge.x, 0.5 - edge.x); break;
        case 5: {
            float r = acos(clamp(d.z, -1.0, 1.0)) / (M_PI_F / 2), turn = atan2(d.y, d.x);
            if (r > 1) return float4(0, 0, 0, 1);
            at = float2(0.25 + cos(turn) * r * 0.25, 0.5 + sin(turn) * r * 0.5); break;
        }
        case 6: at = cube(d, size); break;
        default: break;
        }
        return float4(film.sample(smooth, at, level(0)).rgb, 1);
    }
    """

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shader, options: nil) else { return nil }
        let made = MTLRenderPipelineDescriptor()
        made.vertexFunction = library.makeFunction(name: "corner")
        made.fragmentFunction = library.makeFunction(name: "seen")
        made.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: made) else { return nil }
        (self.device, self.queue, self.pipeline) = (device, queue, pipeline)
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.isOpaque = true
        layer.actions = ["bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    }

    func show(_ surface: IOSurface, of film: NSSize) {
        self.film = film
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: surface.width, height: surface.height, mipmapped: false)
        shape.usage = .shaderRead
        texture = device.makeTexture(descriptor: shape, iosurface: surface, plane: 0)
        drawn = nil
    }

    private struct Uniforms { var yaw, pitch, fov, aspect: Float; var film: SIMD2<Float>; var layout: Int32 }

    /// Draws again when the picture or the view is another.
    func draw(_ view: LookAround.View, size: NSSize) {
        guard size.width > 0, size.height > 0, let texture, drawn != view || layer.drawableSize != size else { return }
        if layer.drawableSize != size { layer.drawableSize = size }
        guard let target = layer.nextDrawable(), let commands = queue.makeCommandBuffer() else { return }
        encode(view, texture, into: target.texture, commands)
        commands.present(target)
        commands.commit()
        drawn = view
    }

    private func encode(_ view: LookAround.View, _ film: MTLTexture, into target: MTLTexture, _ commands: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        let turn = { (degrees: Double) in Float(degrees * .pi / 180) }
        var uniforms = Uniforms(yaw: turn(view.yaw), pitch: turn(view.pitch), fov: turn(view.fov), aspect: Float(target.width) / Float(target.height),
                                film: SIMD2(Float(max(self.film.width, 1)), Float(max(self.film.height, 1))), layout: Int32(LookAround.layouts.firstIndex { $0.0 == view.layout } ?? 0))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(film, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// The same picture as pixels, for a snapshot of what is seen.
    func picture(_ view: LookAround.View, width: Int, height: Int) -> CGImage? {
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        shape.usage = .renderTarget
        shape.storageMode = .shared
        guard let texture, let target = device.makeTexture(descriptor: shape), let commands = queue.makeCommandBuffer() else { return nil }
        encode(view, texture, into: target, commands)
        commands.commit()
        commands.waitUntilCompleted()
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0) }
        return Bitmap.image(pixels, width, height, isOpaque: true)
    }
}

/// Pictures from the core, which are rows of blue, green, red and alpha.
enum Bitmap {
    static func image(_ pixels: Data, _ width: Int, _ height: Int, isOpaque: Bool = false) -> CGImage? {
        guard width > 0, height > 0, pixels.count >= width * height * 4, let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        let alpha: CGImageAlphaInfo = isOpaque ? .noneSkipFirst : .premultipliedFirst
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
