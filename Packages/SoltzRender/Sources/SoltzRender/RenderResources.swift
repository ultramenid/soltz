// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Metal

/// What the renderers on one device share, so that a window of many panes pays for it once: the command queue, the
/// pipeline, whose shaders are compiled when it is first asked for, and a glyph atlas for each font and size. It
/// may be asked for from any thread (`TerminalRenderer.warm`), so finding it takes a lock. Its atlases are the main
/// thread's, as the renderers are.
final class RenderResources: @unchecked Sendable {
    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Instance { float4 rect; float4 uv; float4 color; float4 kind; };
    struct Out { float4 position [[position]]; float2 uv; float4 color; float kind [[flat]]; };
    // The picture's size in pixels, for what is selected (kind.w) the point it swells about and by how much, and
    // how far down the whole the picture's top is: a band of it is drawn as the whole would be, cut there.
    struct Frame { float2 viewport; float2 centre; float swell; float top; float2 unused; };
    vertex Out cell_vertex(uint corner_id [[vertex_id]], uint index [[instance_id]],
                           const device Instance *instances [[buffer(0)]], constant Frame &frame [[buffer(1)]]) {
        Instance i = instances[index];
        float2 corner = float2(corner_id & 1, corner_id >> 1);
        float2 at = i.rect.xy + corner * i.rect.zw;
        if (i.kind.w > 0.5) at = frame.centre + (at - frame.centre) * frame.swell;
        Out out;
        out.position = float4(at.x / frame.viewport.x * 2 - 1, 1 - (at.y - frame.top) / frame.viewport.y * 2, 0, 1);
        out.uv = mix(i.uv.xy, i.uv.zw, corner);
        if (i.kind.x > 2.5 && i.kind.x < 3.5) out.uv.x -= 0.5 * frame.top; // the light leans by the whole's y, not the band's
        out.color = i.color;
        out.kind = i.kind.x;
        return out;
    }
    // kind 0 is a plain rectangle, 1 a glyph in its text's colour, 2 one with colours of its own, kept as strong
    // as its text is (dimmed text has dimmed emoji), 3 a band of light across a rectangle, leaning half a
    // pixel for each pixel down, strongest where x + y / 2 is uv.x and fading over uv.y pixels to either side. Texels are asked for by their place, not by a share
    // of a side. 4 is an image a program sent, in a texture of its own, its colours not premultiplied, scaled smoothly.
    fragment float4 cell_fragment(Out in [[stage_in]], texture2d<float> grey [[texture(0)]], texture2d<float> coloured [[texture(1)]],
                                  texture2d<float> picture [[texture(2)]]) {
        constexpr sampler nearest(coord::pixel, filter::nearest);
        constexpr sampler smooth(coord::pixel, filter::linear, address::clamp_to_edge);
        if (in.kind > 3.5) { float4 c = picture.sample(smooth, in.uv); return float4(c.rgb * c.a, c.a); }
        if (in.kind > 2.5) { float d = (in.position.x + 0.5 * in.position.y - in.uv.x) / in.uv.y; return in.color * exp(-2.0 * d * d); }
        if (in.kind > 1.5) return coloured.sample(nearest, in.uv) * in.color.a;
        return in.color * (in.kind > 0.5 ? grey.sample(nearest, in.uv).r : 1.0);
    }
    """

    private static let lock = NSLock()
    private nonisolated(unsafe) static var made: [UInt64: RenderResources] = [:]

    /// The device's, made now if this is the first to ask: a thread that asks meanwhile waits for it and does not
    /// compile the shaders a second time.
    static func shared(for device: MTLDevice) -> RenderResources? {
        lock.withLock {
            if let have = made[device.registryID] { return have }
            let new = RenderResources(device)
            made[device.registryID] = new
            return new
        }
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    private struct Held { weak var atlas: GlyphAtlas? }
    @MainActor private var atlases: [String: Held] = [:]

    private init?(_ device: MTLDevice) {
        guard let queue = device.makeCommandQueue(),
              // Compiled here, at run time: the Command Line Tools have no Metal compiler to do it at build time.
              let library = try? device.makeLibrary(source: Self.shaders, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "cell_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "cell_fragment")
        let color = descriptor.colorAttachments[0]!
        color.pixelFormat = .bgra8Unorm
        // Colours are premultiplied, as a layer over glass has to be.
        color.isBlendingEnabled = true
        (color.sourceRGBBlendFactor, color.sourceAlphaBlendFactor) = (.one, .one)
        (color.destinationRGBBlendFactor, color.destinationAlphaBlendFactor) = (.oneMinusSourceAlpha, .oneMinusSourceAlpha)
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        (self.device, self.queue, self.pipeline) = (device, queue, pipeline)
    }

    /// The atlas of a font at a size in pixels: the one its other renderers have, for as long as any of them has it.
    @MainActor func atlas(fontName: String?, size: CGFloat) -> GlyphAtlas? {
        let key = "\(fontName ?? "") \(size)"
        if let have = atlases[key]?.atlas { return have }
        let new = GlyphAtlas(device: device, fontName: fontName, size: size)
        atlases[key] = Held(atlas: new)
        return new
    }
}
