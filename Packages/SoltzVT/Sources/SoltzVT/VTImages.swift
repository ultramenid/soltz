// SPDX-License-Identifier: AGPL-3.0-only
import CoreGraphics
import Foundation
import GhosttyVt
import ImageIO

/// An image a program put on the screen (the kitty graphics protocol), as the library places it for a frame: which
/// part of which image, where in the viewport, how big, and in what order. The library works all of it out, from
/// placements at a cell, relative ones and placeholder cells alike; a renderer only draws it.
public struct VTImage: Equatable, Sendable {
    /// Under the cells' backgrounds, between them and the text, or over the text: drawn in that order.
    public enum Layer: Int, Comparable, Sendable {
        case belowBackground, belowText, aboveText
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public var id: UInt32
    /// Changes with the image's pixels (sent again, or an animation's next frame): what a texture is kept by.
    public var generation: UInt64
    public var layer: Layer
    /// Its order within its layer, lowest first.
    public var z: Int32
    /// The cell its top left corner is in, which may be above or left of the viewport, and how far into that cell.
    public var column, row: Int32
    public var offsetX, offsetY: UInt32
    /// The size it is drawn at, in pixels: already fitted to its cells.
    public var width, height: UInt32
    /// The part of the image drawn, in its own pixels.
    public var sourceX, sourceY, sourceWidth, sourceHeight: UInt32
}

extension VTFrame {
    /// Reads the images placed, after an update: only when the library says the list is not what it was.
    func readImages() {
        var generation: UInt64 = 0
        ghostty_render_state_get(raw, GHOSTTY_RENDER_STATE_DATA_IMAGE_PLACEMENTS_GENERATION, &generation)
        imagesChanged = generation != seenImages
        guard imagesChanged, ghostty_render_state_get(raw, GHOSTTY_RENDER_STATE_DATA_IMAGE_ITERATOR, &imagesIn) == GHOSTTY_SUCCESS else {
            return
        }
        placed = generation
        images.removeAll(keepingCapacity: true)
        while ghostty_render_state_image_iterator_next(imagesIn) {
            func read<T: BitwiseCopyable>(_ data: GhosttyRenderStateImageData, _ value: T) -> T {
                var value = value
                ghostty_render_state_image_get(imagesIn, data, &value)
                return value
            }
            // Another protocol, one day: not drawn, as the library asks.
            guard read(GHOSTTY_RENDER_STATE_IMAGE_DATA_PROTOCOL, GHOSTTY_IMAGE_PROTOCOL_MAX_VALUE) == GHOSTTY_IMAGE_PROTOCOL_KITTY else { continue }
            let layer = read(GHOSTTY_RENDER_STATE_IMAGE_DATA_LAYER, GHOSTTY_IMAGE_LAYER_ABOVE_TEXT)
            images.append(VTImage(
                id: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_IMAGE_ID, UInt32(0)),
                generation: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_IMAGE_GENERATION, UInt64(0)),
                layer: layer == GHOSTTY_IMAGE_LAYER_BELOW_BACKGROUND ? .belowBackground : layer == GHOSTTY_IMAGE_LAYER_BELOW_TEXT ? .belowText : .aboveText,
                z: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_Z, Int32(0)),
                column: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_VIEWPORT_COL, Int32(0)),
                row: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_VIEWPORT_ROW, Int32(0)),
                offsetX: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_CELL_OFFSET_X, UInt32(0)),
                offsetY: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_CELL_OFFSET_Y, UInt32(0)),
                width: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_PIXEL_WIDTH, UInt32(0)),
                height: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_PIXEL_HEIGHT, UInt32(0)),
                sourceX: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_X, UInt32(0)),
                sourceY: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_Y, UInt32(0)),
                sourceWidth: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_WIDTH, UInt32(0)),
                sourceHeight: read(GHOSTTY_RENDER_STATE_IMAGE_DATA_SOURCE_HEIGHT, UInt32(0))))
        }
        // The library's order is not the drawing order.
        images.sort { ($0.layer, $0.z) < ($1.layer, $1.z) }
    }
}

/// Images sent as PNG (f=100, what `kitten icat` and most image viewers send): the library has no decoder of its own
/// and takes one for the process, before any terminal uses it. The system's (ImageIO) decodes into memory the library
/// gives, which refuses an image larger than it allows; the pixels are handed over straight, not premultiplied.
let pngDecoder: Void = {
    let decode: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<GhosttyAllocator>?, UnsafePointer<UInt8>?, Int,
                                UnsafeMutablePointer<GhosttySysImage>?) -> Bool = { _, allocator, data, length, out in
        guard let data, let out, length > 0,
              let source = CGImageSourceCreateWithData(Data(bytes: data, count: length) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0, image.height > 0, image.width <= Int(UInt32.max), image.height <= Int(UInt32.max) else { return false }
        let (width, height) = (image.width, image.height)
        let (area, over) = width.multipliedReportingOverflow(by: height)
        let (count, too) = area.multipliedReportingOverflow(by: 4)
        guard !over, !too, let pixels = ghostty_alloc(allocator, count) else { return false }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            ghostty_free(allocator, pixels, count)
            return false
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // A bitmap context keeps its colours premultiplied; the library's are straight.
        for at in stride(from: 0, to: count, by: 4) {
            let alpha = Int(pixels[at + 3])
            guard alpha != 0, alpha != 255 else { continue }
            for part in at ..< at + 3 { pixels[part] = UInt8(min(255, (Int(pixels[part]) * 255 + alpha / 2) / alpha)) }
        }
        out.pointee = GhosttySysImage(width: UInt32(width), height: UInt32(height), data: pixels, data_len: count)
        return true
    }
    ghostty_sys_set(GHOSTTY_SYS_OPT_DECODE_PNG, unsafeBitCast(decode, to: UnsafeRawPointer.self))
}()

extension VTTerminal {
    /// Plays the images' animations (kitty's `a=f`, `a=a`): each shows the frame due at `now`, the system's uptime in
    /// seconds, and its pixels and generation become that frame's. When the next frame is due, on the same clock; nil
    /// while none plays. Once a frame drawn, with the terminal held.
    public func playImages(now: TimeInterval) -> TimeInterval? {
        var graphics: GhosttyKittyGraphics?
        var next: UInt64 = 0
        guard ghostty_terminal_get(raw, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &graphics) == GHOSTTY_SUCCESS, let graphics,
              ghostty_kitty_graphics_animation_tick(graphics, UInt64(max(0, now) * 1000), &next) == GHOSTTY_SUCCESS else { return nil }
        return TimeInterval(next) / 1000
    }

    /// An image's pixels, for as long as `body` runs and the terminal is held: 4 bytes a pixel, red, green, blue and
    /// alpha (not premultiplied), rows from the top with nothing between them. Nil for an image that is gone or has
    /// not all arrived.
    public func withImagePixels<T>(id: UInt32, _ body: (_ width: Int, _ height: Int, _ rgba: UnsafeRawBufferPointer) -> T) -> T? {
        var graphics: GhosttyKittyGraphics?
        guard ghostty_terminal_get(raw, GHOSTTY_TERMINAL_DATA_KITTY_GRAPHICS, &graphics) == GHOSTTY_SUCCESS, let graphics,
              let image = ghostty_kitty_graphics_image(graphics, id) else { return nil }
        var (width, height, format) = (UInt32(0), UInt32(0), GHOSTTY_KITTY_IMAGE_FORMAT_RGBA)
        var pixels = GhosttyString()
        ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_WIDTH, &width)
        ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_HEIGHT, &height)
        ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_FORMAT, &format)
        guard ghostty_kitty_graphics_image_get(image, GHOSTTY_KITTY_GRAPHICS_IMAGE_DATA_PIXELS, &pixels) == GHOSTTY_SUCCESS,
              let bytes = pixels.ptr, width > 0, height > 0 else { return nil }
        let (wide, high, count) = (Int(width), Int(height), Int(width) * Int(height))
        let given = UnsafeRawBufferPointer(start: bytes, count: pixels.len)
        // The other formats a program may send, made RGBA here: most programs, and terminal-browser, send RGBA.
        let each = switch format {
        case GHOSTTY_KITTY_IMAGE_FORMAT_RGB: 3
        case GHOSTTY_KITTY_IMAGE_FORMAT_GRAY_ALPHA: 2
        case GHOSTTY_KITTY_IMAGE_FORMAT_GRAY: 1
        default: 4
        }
        guard given.count >= count * each else { return nil }
        if each == 4 { return body(wide, high, UnsafeRawBufferPointer(rebasing: given.prefix(count * 4))) }
        var rgba = [UInt8](repeating: 255, count: count * 4)
        for pixel in 0 ..< count {
            let from = pixel * each
            let (grey, alpha) = (given[from], each == 2 ? given[from + 1] : 255)
            rgba[pixel * 4] = each == 3 ? given[from] : grey
            rgba[pixel * 4 + 1] = each == 3 ? given[from + 1] : grey
            rgba[pixel * 4 + 2] = each == 3 ? given[from + 2] : grey
            rgba[pixel * 4 + 3] = alpha
        }
        return rgba.withUnsafeBytes { body(wide, high, $0) }
    }

    /// A program may hand its images over in shared memory, by name, as well as in its output: much the faster for
    /// one that sends many large ones (terminal-browser's frames). For a terminal whose programs run on this Mac only:
    /// one on a host would be naming this Mac's shared memory, which the terminal reads and then deletes.
    public func allowSharedMemoryImages() {
        var on = true
        ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_MEDIUM_SHARED_MEM, &on)
    }

    /// What images may take of memory, all of them together on each screen: Ghostty's own default, which the engine
    /// before this one had. The library's own, 10 MB, is one frame of a browser in a large pane.
    func keepImages() {
        var limit: UInt64 = 320_000_000
        ghostty_terminal_set(raw, GHOSTTY_TERMINAL_OPT_KITTY_IMAGE_STORAGE_LIMIT, &limit)
    }
}
