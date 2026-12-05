// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI
@testable import SoltzCanvas
import Testing

/// `TextLayout.top(centeredOn:scale:)` against SwiftUI's own drawing of a `Text` centred in a frame.
@MainActor
struct SwiftUIPlacementTests {
    /// The middle of a picture's ink, in points down from its top.
    func inkMiddle(_ image: CGImage, scale: CGFloat) -> CGFloat {
        let (width, height) = (image.width, image.height)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        var sum = 0.0, weight = 0.0
        for y in 0..<height { for x in 0..<width { let a = Double(pixels[(y * width + x) * 4 + 3]); (sum, weight) = (sum + a * Double(y), weight + a) } }
        return CGFloat(sum / max(weight, 1)) / scale
    }

    /// A line of 10 to 14 point system text, and the monospaced and Menlo, is where SwiftUI centres it, to a fraction of
    /// a pixel, in frames of whole and half points (9, and 16 and more, are a pixel off: SwiftUI's line box there is
    /// not the rounded one).
    @Test(arguments: ["10", "11", "11 semibold", "12", "13", "14", "11 monospaced", "12 Menlo"])
    func aLineSitsWhereSwiftUICentresIt(_ name: String) throws {
        let parts = name.split(separator: " "), size = CGFloat(Double(parts[0])!)
        let font = switch parts.dropFirst().first {
        case "semibold": NSFont.systemFont(ofSize: size, weight: .semibold)
        case "monospaced": NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        case "Menlo": NSFont(name: "Menlo", size: size)!
        default: NSFont.systemFont(ofSize: size)
        }
        let renderer = try #require(CanvasRenderer())
        let string = "Hamburgefonstiv"
        let laid = TextLayout(string, font: font, color: .black)
        for height in [22.0, 22.5, 27.0] as [CGFloat] {
            let host = NSHostingView(rootView: SwiftUI.Text(string).font(Font(font)).foregroundStyle(.black).frame(width: 160, height: height))
            let window = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: 160, height: height), styleMask: .borderless, backing: .buffered,
                                  defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let scale = CGFloat(rep.pixelsHigh) / height
            var scene = Scene(size: CGSize(width: 160, height: height))
            scene.text(laid, at: CGPoint(x: 0, y: laid.top(centeredOn: height / 2, scale: scale)), cache: renderer.glyphs, scale: scale)
            let canvas = try #require(renderer.image(scene, size: CGSize(width: 160, height: height), scale: scale))
            let off = inkMiddle(canvas, scale: scale) - inkMiddle(try #require(rep.cgImage), scale: scale)
            #expect(abs(off) < 0.25, "\(font.fontName) \(font.pointSize) in \(height): \(off) points from SwiftUI's")
        }
    }
}
