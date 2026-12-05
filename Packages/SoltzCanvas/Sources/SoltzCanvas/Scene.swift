// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Metal
import simd

/// A colour as the canvas draws it: Display P3, gamma-encoded as its layer is, not premultiplied (the shader
/// premultiplies). The system's colours are P3, and a colour outside sRGB is reachable. Greys are the same numbers in
/// either: their white point and curve are one.
public struct CanvasColor: Equatable, Sendable {
    public var r: Float, g: Float, b: Float, a: Float

    public init(r: Float, g: Float, b: Float, a: Float = 1) {
        (self.r, self.g, self.b, self.a) = (r, g, b, a)
    }

    public static let clear = CanvasColor(r: 0, g: 0, b: 0, a: 0)

    /// `color` as it is in `appearance` (a dynamic colour, `labelColor` and the like, is one per appearance): resolved
    /// once and kept (`ResolvedColors`), as rows ask for the same few colours every frame.
    public init(_ color: NSColor, in appearance: NSAppearance? = nil) {
        self = ResolvedColors.shared.color(color, in: appearance ?? NSAppearance.currentDrawing())
    }

    /// `color` resolved in `appearance` and converted to Display P3: what the cache keeps.
    static func converted(_ color: NSColor, in appearance: NSAppearance) -> CanvasColor {
        var resolved = color
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.displayP3) ?? color.usingColorSpace(.deviceRGB) ?? .clear
        }
        return CanvasColor(r: Float(resolved.redComponent), g: Float(resolved.greenComponent),
                           b: Float(resolved.blueComponent), a: Float(resolved.alphaComponent))
    }

    public func opacity(_ factor: Float) -> CanvasColor { CanvasColor(r: r, g: g, b: b, a: a * factor) }

    var vector: SIMD4<Float> { SIMD4(r, g, b, a) }
}

/// Colours resolved once for each appearance and kept: resolving a system colour in an appearance and converting it to
/// P3 was most of a frame's main-thread time in a scroll of the Changes view (38 of 60 samples; its CPU twice what it
/// was). Keyed by the colour (a system colour is equal to itself by its name, one made with components by them) and the
/// appearance's name; emptied when the system's colours, the accent, the theme or the display's contrast change, and
/// past 1024 colours. Locked, as a colour may be made off the main thread.
final class ResolvedColors: @unchecked Sendable {
    static let shared = ResolvedColors()

    private struct Key: Hashable {
        let color: NSColor
        let appearance: NSAppearance.Name
    }

    private let lock = NSLock()
    private var kept: [Key: CanvasColor] = [:]
    /// How many were resolved, not found kept: what tests read.
    private(set) var conversions = 0
    private var watching: [NSObjectProtocol] = []

    private init() {
        let forget: @Sendable (Notification) -> Void = { [weak self] _ in self?.empty() }
        watching.append(NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: nil,
                                                               using: forget))
        watching.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: nil, using: forget))
        for name in ["AppleColorPreferencesChangedNotification", "AppleInterfaceThemeChangedNotification", "AppleAquaColorVariantChanged"] {
            watching.append(DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: nil, using: forget))
        }
    }

    func color(_ color: NSColor, in appearance: NSAppearance) -> CanvasColor {
        let key = Key(color: color, appearance: appearance.name)
        lock.lock()
        if let have = kept[key] {
            lock.unlock()
            return have
        }
        lock.unlock()
        let made = CanvasColor.converted(color, in: appearance)
        lock.lock()
        if kept.count >= 1024 { kept.removeAll(keepingCapacity: true) }
        kept[key] = made
        conversions += 1
        lock.unlock()
        return made
    }

    /// Everything forgotten: the system's colours changed.
    func empty() {
        lock.lock()
        kept.removeAll(keepingCapacity: true)
        lock.unlock()
    }
}

/// One thing the canvas draws, as the shader reads it (`Renderer.shaders`): seven float4s.
struct Instance {
    /// x, y, width, height in points, the canvas's top left at 0, 0.
    var rect: SIMD4<Float>
    /// The atlas's texels the rect shows: x0, y0, x1, y1.
    var uv: SIMD4<Float>
    var color: SIMD4<Float>
    var border: SIMD4<Float>
    /// Corner radius and border width in points, the kind (`Kind`), and nothing.
    var params: SIMD4<Float>
    /// What it is cut to: x, y, width, height in points.
    var clip: SIMD4<Float>
    /// Where it fades out across: from transparent at x to opaque that many points in, and from opaque that many points
    /// before x to transparent at it (left edge, its width, right edge, its width; a width of 0 fades nothing).
    var fade: SIMD4<Float> = .zero

    enum Kind: Float {
        /// A rounded rectangle: its fill, and its border inside its edge.
        case shape = 0
        /// A glyph's coverage from the mask atlas, in `color`.
        case mask = 1
        /// A glyph or picture with colours of its own, from the colour atlas, as opaque as `color.a`.
        case colored = 2
        /// A picture of its own texture (`Scene.picture`), scaled into its rectangle, as opaque as `color.a`.
        case picture = 3
    }
}

/// What one frame draws, in order: what is added later is drawn over what was added before. Cut to the clip
/// rectangles pushed, each inside the one before, and faded at their edges where a clip says so.
public struct Scene {
    var instances: [Instance] = []
    /// The instances drawn from a picture's own texture, by where they are in `instances`.
    var textures: [Int: MTLTexture] = [:]
    /// Something painted moves by itself (an indeterminate progress bar): the canvas draws again a 24th of a second on,
    /// while its window is in sight.
    public var animates = false
    private var clips: [CGRect]
    private var fades: [SIMD4<Float>]

    /// A scene of `size` points: nothing is drawn outside it.
    public init(size: CGSize) {
        self.init(bounds: CGRect(origin: .zero, size: size))
    }

    /// A scene of what is in `bounds`: a canvas's overscan reaches above its top.
    public init(bounds: CGRect) {
        clips = [bounds]
        fades = [.zero]
    }

    public var isEmpty: Bool { instances.isEmpty }
    public var count: Int { instances.count }

    /// What is drawn now is cut to `rect` (and to what it was cut to already), until `popClip`.
    public mutating func pushClip(_ rect: CGRect) {
        clips.append(rect.intersection(clips[clips.count - 1]))
        fades.append(fades[fades.count - 1]) // a clip inside a faded one fades as it does
    }

    /// The same, and what is drawn fades out over `fade.leading` points to the clip's left edge and `fade.trailing` to
    /// its right, as a strip of tabs fades where tabs are hidden past it.
    public mutating func pushClip(_ rect: CGRect, fade: (leading: CGFloat, trailing: CGFloat)) {
        pushClip(rect)
        let clip = clip
        fades[fades.count - 1] = SIMD4(Float(clip.minX), Float(max(fade.leading, 0)), Float(clip.maxX), Float(max(fade.trailing, 0)))
    }

    public mutating func popClip() {
        if clips.count > 1 {
            clips.removeLast()
            fades.removeLast()
        }
    }

    var clip: CGRect { clips[clips.count - 1] }

    /// A rectangle, its corners rounded by `radius`, filled with `fill`, with a border of `width` points inside its
    /// edge in `border`.
    public mutating func shape(_ rect: CGRect, radius: CGFloat = 0, fill: CanvasColor = .clear,
                               border: CanvasColor = .clear, width: CGFloat = 0) {
        guard rect.width > 0, rect.height > 0, fill.a > 0 || (border.a > 0 && width > 0), rect.intersects(clip) else { return }
        let radius = min(radius, min(rect.width, rect.height) / 2)
        add(rect, uv: .zero, color: fill, border: border, radius: radius, width: width, kind: .shape)
    }

    mutating func add(_ rect: CGRect, uv: SIMD4<Float>, color: CanvasColor, border: CanvasColor = .clear,
                      radius: CGFloat = 0, width: CGFloat = 0, kind: Instance.Kind) {
        let clip = clip
        guard !clip.isEmpty, rect.intersects(clip) else { return }
        instances.append(Instance(
            rect: SIMD4(Float(rect.minX), Float(rect.minY), Float(rect.width), Float(rect.height)),
            uv: uv, color: color.vector, border: border.vector,
            params: SIMD4(Float(radius), Float(width), kind.rawValue, 0),
            clip: SIMD4(Float(clip.minX), Float(clip.minY), Float(clip.width), Float(clip.height)), fade: fades[fades.count - 1]))
    }
}

extension Scene {
    /// An SF Symbol, `size` points of `weight`, its middle at `center`, in `color`. Its middle is put on a pixel.
    @MainActor
    public mutating func symbol(_ name: String, center: CGPoint, size: CGFloat, weight: NSFont.Weight = .regular,
                                color: CanvasColor, cache: GlyphCache, scale: CGFloat, monochrome: Bool = false) {
        guard let entry = cache.symbol(name, size: size, weight: weight, scale: scale, monochrome: monochrome) else { return }
        let x = (center.x * scale).rounded() + CGFloat(entry.left), y = (center.y * scale).rounded() + CGFloat(entry.top)
        let rect = CGRect(x: x / scale, y: y / scale, width: CGFloat(entry.width) / scale, height: CGFloat(entry.height) / scale)
        add(rect, uv: SIMD4(Float(entry.x), Float(entry.y), Float(entry.x + entry.width), Float(entry.y + entry.height)),
            color: color, kind: .mask)
    }
}

extension Scene {
    /// A picture in its own colours filling `rect`, its corner on a pixel, drawn once for its `key` by `make`. With a
    /// `tint`, its shape alone in that colour, as a symbol is drawn: a template image (an agent's glyph).
    @MainActor
    public mutating func image(_ key: String, in rect: CGRect, opacity: Float = 1, tint: CanvasColor? = nil, cache: GlyphCache,
                               scale: CGFloat, make: () -> NSImage?) {
        guard let entry = cache.image(key, size: rect.size, scale: scale, mask: tint != nil, make: make) else { return }
        let origin = CGPoint(x: (rect.minX * scale).rounded() / scale, y: (rect.minY * scale).rounded() / scale)
        add(CGRect(origin: origin, size: CGSize(width: CGFloat(entry.width) / scale, height: CGFloat(entry.height) / scale)),
            uv: SIMD4(Float(entry.x), Float(entry.y), Float(entry.x + entry.width), Float(entry.y + entry.height)),
            color: tint?.opacity(opacity) ?? CanvasColor(r: 1, g: 1, b: 1, a: opacity), kind: tint == nil ? .colored : .mask)
    }
}

extension Scene {
    /// A picture filling `rect` from a texture of its own (`GlyphCache.picture`), made once by `make` for its `key` at
    /// its own pixel size and scaled by the GPU: for pictures too large for the colour atlas, or drawn at sizes that
    /// change (a Markdown picture as the pane is resized). Smaller ones go through `image`.
    @MainActor
    public mutating func picture(_ key: String, in rect: CGRect, opacity: Float = 1, cache: GlyphCache, make: () -> CGImage?) {
        guard let texture = cache.picture(key, make: make) else { return }
        let index = instances.count
        add(rect, uv: SIMD4(0, 0, 1, 1), color: CanvasColor(r: 1, g: 1, b: 1, a: opacity), kind: .picture)
        if instances.count > index { textures[index] = texture } // drawn: not cut away whole by the clip
    }
}
