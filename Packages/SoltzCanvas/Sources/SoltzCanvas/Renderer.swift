// SPDX-License-Identifier: AGPL-3.0-only
import CoreGraphics
import Metal

/// Draws a `Scene` in one pass: one instanced draw call, in the scene's order, each instance a rounded rectangle, a
/// glyph from the mask atlas or a glyph or picture from the colour atlas (from the page its uv says), each cut to its clip
/// rectangle and faded at its edges where the clip says. The device, pipeline and atlases are one per renderer; a window
/// has one.
@MainActor
public final class CanvasRenderer {
    public let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    public let glyphs: GlyphCache
    public static let pixelFormat = MTLPixelFormat.bgra8Unorm
    /// The app's one: its shaders compiled once, its atlases shared by every canvas.
    public static let shared = CanvasRenderer()

    /// `atlasSide`: each atlas page's side in texels (tests make it small to fill pages).
    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice(), atlasSide: Int = 2048) {
        guard let device, let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.shaders, options: nil),
              let glyphs = GlyphCache(device: device, side: atlasSide) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "canvas_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "canvas_fragment")
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = Self.pixelFormat
        // Premultiplied: the shader returns colour times alpha.
        attachment.isBlendingEnabled = true
        (attachment.rgbBlendOperation, attachment.alphaBlendOperation) = (.add, .add)
        (attachment.sourceRGBBlendFactor, attachment.sourceAlphaBlendFactor) = (.one, .one)
        (attachment.destinationRGBBlendFactor, attachment.destinationAlphaBlendFactor) = (.oneMinusSourceAlpha, .oneMinusSourceAlpha)
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        (self.device, self.queue, self.pipeline, self.glyphs) = (device, queue, pipeline, glyphs)
    }

    /// What the shader is told of the frame.
    private struct Frame {
        var size: SIMD2<Float>
        var scale: Float
        /// An atlas page's side: a uv's page is how many of them down it is.
        var side: Float
        /// The scene's point at the picture's top left corner (a canvas's overscan: above its top).
        var origin: SIMD2<Float> = .zero
    }

    /// Instance buffers the GPU is done with: a frame's instances are copied into one, a new one made only when none is
    /// free or large enough (twice the size asked, so a list that grows does not make one a frame). An editor scrolling
    /// draws 60 frames a second of some 10,000 instances; a buffer made for each was that much memory made and freed.
    private var spare: [MTLBuffer] = []
    /// How many were made: what tests read.
    private(set) var buffersMade = 0

    private func instanceBuffer(_ scene: Scene) -> MTLBuffer? {
        let bytes = scene.instances.count * MemoryLayout<Instance>.stride
        let buffer: MTLBuffer
        if let index = spare.firstIndex(where: { $0.length >= bytes }) {
            buffer = spare.remove(at: index)
        } else {
            guard let made = device.makeBuffer(length: max(bytes * 2, 64 * 1024), options: .storageModeShared) else { return nil }
            buffersMade += 1
            buffer = made
        }
        scene.instances.withUnsafeBytes { buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        return buffer
    }

    /// `buffer`, read by a frame the GPU has finished, for a later frame: the three largest are kept.
    private func giveBack(_ buffer: MTLBuffer) {
        spare.append(buffer)
        if spare.count > 3, let smallest = spare.indices.min(by: { spare[$0].length < spare[$1].length }) { spare.remove(at: smallest) }
    }

    /// Encodes `scene`, `size` points at `scale` pixels a point, into `texture`, cleared to `clear` first.
    public func encode(_ scene: Scene, into texture: MTLTexture, size: CGSize, scale: CGFloat, origin: CGPoint = .zero,
                       clear: MTLClearColor = MTLClearColor(), on buffer: MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = clear
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }
        guard !scene.instances.isEmpty else { return }
        var frame = Frame(size: SIMD2(Float(size.width), Float(size.height)), scale: Float(scale), side: Float(glyphs.mask.side),
                          origin: SIMD2(Float(origin.x), Float(origin.y)))
        encoder.setRenderPipelineState(pipeline)
        guard let instances = instanceBuffer(scene) else { return }
        let held = Held(instances)
        buffer.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.giveBack(held.buffer) } }
        }
        encoder.setVertexBuffer(instances, offset: 0, index: 0)
        encoder.setVertexBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
        for page in 0..<GlyphCache.maskPages { encoder.setFragmentTexture(glyphs.mask.texture(page), index: page) }
        for page in 0..<GlyphCache.colorPages { encoder.setFragmentTexture(glyphs.colored.texture(page), index: GlyphCache.maskPages + page) }
        guard !scene.textures.isEmpty else {
            return encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.instances.count)
        }
        // Pictures of their own textures: a draw for each, between draws of what is before and after it, in order.
        var start = 0
        for index in scene.textures.keys.sorted() {
            if index > start {
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: index - start, baseInstance: start)
            }
            encoder.setFragmentTexture(scene.textures[index], index: GlyphCache.maskPages + GlyphCache.colorPages)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1, baseInstance: index)
            start = index + 1
        }
        if start < scene.instances.count {
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.instances.count - start, baseInstance: start)
        }
    }

    /// The scene drawn into a picture: what tests and captures read.
    public func image(_ scene: Scene, size: CGSize, scale: CGFloat, clear: CanvasColor = .clear) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor), let buffer = queue.makeCommandBuffer() else { return nil }
        let premultiplied = MTLClearColor(red: Double(clear.r * clear.a), green: Double(clear.g * clear.a),
                                          blue: Double(clear.b * clear.a), alpha: Double(clear.a))
        encode(scene, into: texture, size: size, scale: scale, clear: premultiplied, on: buffer)
        buffer.commit()
        buffer.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let space = CGColorSpace(name: CGColorSpace.displayP3), // as the layer shows it
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// A buffer handed to the GPU's completion, on its queue, and back to the main thread: it is only kept there.
    private struct Held: @unchecked Sendable {
        let buffer: MTLBuffer
        init(_ buffer: MTLBuffer) { self.buffer = buffer }
    }

    static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct Instance { float4 rect; float4 uv; float4 color; float4 border; float4 params; float4 clip; float4 fade; };
    struct Frame { float2 size; float scale; float side; float2 origin; };
    struct Out {
        float4 position [[position]];
        float2 at;
        float2 uv;
        float4 color [[flat]];
        float4 border [[flat]];
        float4 rect [[flat]];
        float4 params [[flat]];
        float4 clip [[flat]];
        float4 fade [[flat]];
        uint page [[flat]];
    };
    vertex Out canvas_vertex(uint corner_id [[vertex_id]], uint index [[instance_id]],
                             const device Instance *instances [[buffer(0)]], constant Frame &frame [[buffer(1)]]) {
        Instance i = instances[index];
        float2 corner = float2(corner_id & 1, corner_id >> 1);
        // A shape is drawn a pixel beyond its edge each way, for the edge's softness; a glyph is its bitmap.
        float grow = i.params.z < 0.5 ? 1.0 / frame.scale : 0.0;
        float2 at = i.rect.xy - grow + corner * (i.rect.zw + 2.0 * grow);
        Out out;
        float2 placed = at - frame.origin;
        out.position = float4(placed.x / frame.size.x * 2.0 - 1.0, 1.0 - placed.y / frame.size.y * 2.0, 0.0, 1.0);
        out.at = at;
        // A glyph's page: how many sides down its uv starts; its uv then within that page.
        float page = floor(i.uv.y / frame.side);
        out.uv = mix(i.uv.xy, i.uv.zw, corner) - float2(0.0, page * frame.side);
        out.page = uint(page);
        out.color = i.color;
        out.border = i.border;
        out.rect = i.rect;
        out.params = i.params;
        out.clip = i.clip;
        out.fade = i.fade;
        return out;
    }
    fragment float4 canvas_fragment(Out in [[stage_in]], constant Frame &frame [[buffer(1)]],
                                    array<texture2d<float>, 4> mask [[texture(0)]], array<texture2d<float>, 2> colored [[texture(4)]],
                                    texture2d<float> picture [[texture(6)]]) {
        if (in.at.x < in.clip.x || in.at.y < in.clip.y || in.at.x >= in.clip.x + in.clip.z || in.at.y >= in.clip.y + in.clip.w)
            discard_fragment();
        // Faded towards a clip's edges: transparent at the edge, opaque its width in.
        float faded = 1.0;
        if (in.fade.y > 0.0) faded *= clamp((in.at.x - in.fade.x) / in.fade.y, 0.0, 1.0);
        if (in.fade.w > 0.0) faded *= clamp((in.fade.z - in.at.x) / in.fade.w, 0.0, 1.0);
        constexpr sampler nearest(coord::pixel, filter::nearest);
        float kind = in.params.z;
        if (kind > 2.5) { // its own texture, scaled: its uv 0…1 across the rectangle
            constexpr sampler smooth(coord::normalized, filter::linear, address::clamp_to_edge);
            return picture.sample(smooth, (in.at - in.rect.xy) / in.rect.zw) * in.color.a * faded;
        }
        if (kind > 1.5) return colored[min(in.page, 1u)].sample(nearest, in.uv) * in.color.a * faded; // premultiplied in the atlas
        if (kind > 0.5) {
            float a = mask[min(in.page, 3u)].sample(nearest, in.uv).r * in.color.a * faded;
            return float4(in.color.rgb * a, a);
        }
        // A rounded rectangle by its distance field, in points: negative inside.
        float2 half_size = in.rect.zw * 0.5;
        float2 p = in.at - (in.rect.xy + half_size);
        float radius = in.params.x;
        float2 q = abs(p) - half_size + radius;
        float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
        float pixel = 1.0 / frame.scale;
        float outer = clamp(0.5 - d / pixel, 0.0, 1.0);
        float width = in.params.y;
        float inner = width > 0.0 ? clamp(0.5 - (d + width) / pixel, 0.0, 1.0) : outer;
        return (float4(in.color.rgb * in.color.a, in.color.a) * inner
              + float4(in.border.rgb * in.border.a, in.border.a) * (outer - inner)) * faded;
    }
    """
}
