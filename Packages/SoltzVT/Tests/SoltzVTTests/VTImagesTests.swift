// SPDX-License-Identifier: AGPL-3.0-only
import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SoltzVT

/// A program's image, sent in its output and placed at the cursor (the kitty graphics protocol, `a=T`).
private func image(id: Int, rgba: [UInt8], width: Int, height: Int, extra: String = "") -> String {
    "\u{1b}_Ga=T,f=32,i=\(id),s=\(width),v=\(height)\(extra);\(Data(rgba).base64EncodedString())\u{1b}\\"
}

@Test func anImageAProgramPlacesIsListedWhereItIsWithItsPixels() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 6))
    #expect(terminal.resize(columns: 20, rows: 6, cellWidth: 10, cellHeight: 20))
    let frame = try #require(VTFrame())
    _ = frame.update(from: terminal)
    #expect(frame.images.isEmpty)
    frame.clean()

    // Two by two: red, green, blue, half see-through white. Placed two cells in, on the second line, four cells by two.
    let pixels: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 128]
    terminal.write(Data("\r\n  ".utf8) + Data(image(id: 7, rgba: pixels, width: 2, height: 2, extra: ",c=4,r=2").utf8))
    _ = frame.update(from: terminal)
    #expect(frame.imagesChanged)
    let placed = try #require(frame.images.first)
    #expect(frame.images.count == 1 && placed.id == 7 && (placed.column, placed.row) == (2, 1))
    #expect((placed.width, placed.height) == (40, 40) && (placed.sourceWidth, placed.sourceHeight) == (2, 2))
    #expect(terminal.withImagePixels(id: 7) { width, height, rgba in (width, height, Array(rgba)) }.map { $0 == 2 && $1 == 2 && $2 == pixels } == true)
    frame.clean()

    // Text alone leaves the list as it was: nothing to read again.
    terminal.write(Data("text".utf8))
    _ = frame.update(from: terminal)
    #expect(!frame.imagesChanged)

    // Three bytes a pixel are handed over as four.
    terminal.write(Data("\u{1b}_Ga=T,f=24,i=8,s=1,v=1;\(Data([1, 2, 3]).base64EncodedString())\u{1b}\\".utf8))
    #expect(terminal.withImagePixels(id: 8) { Array($2) } == [1, 2, 3, 255])
    // Deleted (`a=d`), it is off the list.
    terminal.write(Data("\u{1b}_Ga=d,d=A\u{1b}\\".utf8))
    _ = frame.update(from: terminal)
    #expect(frame.imagesChanged && frame.images.isEmpty)
}

/// A PNG, as `kitten icat` sends one: decoded by the system, its pixels handed over straight (not premultiplied).
@Test func aPNGIsDecodedToItsOwnColours() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 6))
    #expect(terminal.resize(columns: 20, rows: 6, cellWidth: 10, cellHeight: 20))
    // Two pixels: red, and green at half strength.
    var made: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 128]
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let provider = try #require(CGDataProvider(data: Data(made) as CFData))
    let image = try #require(CGImage(width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8, space: space,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                                     decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    let png = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    terminal.write(Data("\u{1b}_Ga=T,f=100,i=3;\((png as Data).base64EncodedString())\u{1b}\\".utf8))
    let decoded = try #require(terminal.withImagePixels(id: 3) { ($0, $1, Array($2)) })
    #expect(decoded.0 == 2 && decoded.1 == 1)
    made = decoded.2
    #expect(Array(made[0 ..< 4]) == [255, 0, 0, 255] && made[7] == 128 && abs(Int(made[5]) - 255) <= 2 && made[4] == 0)
    // Not a PNG at all: refused, nothing stored.
    terminal.write(Data("\u{1b}_Ga=T,f=100,i=4;\(Data("not a png".utf8).base64EncodedString())\u{1b}\\".utf8))
    #expect(terminal.withImagePixels(id: 4) { _, _, _ in true } == nil)
}

/// A kitty animation: its frames are shown in turn as time passes, and the tick says when the next is due.
@Test func anAnimationPlaysItsFramesInTurn() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 6))
    #expect(terminal.resize(columns: 20, rows: 6, cellWidth: 10, cellHeight: 20))
    let red = Data([255, 0, 0, 255]).base64EncodedString(), blue = Data([0, 0, 255, 255]).base64EncodedString()
    #expect(terminal.playImages(now: 1) == nil) // nothing to play
    terminal.write(Data("\u{1b}_Ga=T,f=32,i=5,s=1,v=1;\(red)\u{1b}\\".utf8))            // frame 1
    terminal.write(Data("\u{1b}_Ga=f,f=32,i=5,s=1,v=1,z=100;\(blue)\u{1b}\\".utf8))     // frame 2, shown 100 ms
    terminal.write(Data("\u{1b}_Ga=a,i=5,r=1,z=100\u{1b}\\\u{1b}_Ga=a,i=5,s=3\u{1b}\\".utf8)) // frame 1 100 ms; play, looping
    let first = terminal.playImages(now: 10)
    #expect(first != nil)
    let shown = terminal.withImagePixels(id: 5) { Array($2) }
    let later = terminal.playImages(now: (first ?? 10) + 0.001)
    let next = terminal.withImagePixels(id: 5) { Array($2) }
    #expect(later != nil && shown != next && [shown, next].contains([0, 0, 255, 255]) && [shown, next].contains([255, 0, 0, 255]))
}
