// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CoreGraphics
import Foundation
import SoltzVT
import Testing
@testable import SoltzRender

/// The colour of one pixel of a picture the renderer made: blue, green, red, alpha, as it wrote them.
func pixel(_ image: CGImage, x: Int, y: Int) -> [UInt8] {
    let data = image.dataProvider!.data! as Data
    let at = y * image.bytesPerRow + x * 4
    return Array(data[at ..< at + 4])
}

@MainActor @Test func aFrameIsDrawnWhereItsCellsAreAndNowhereElse() throws {
    let terminal = try #require(VTTerminal(columns: 10, rows: 3))
    let frame = try #require(VTFrame())
    let renderer = try #require(TerminalRenderer(pointSize: 13, scale: 2))
    // An M at the top left, a red cell under it, and nothing on the third line.
    terminal.write(Data("M\r\n\u{1b}[48;2;255;0;0m \u{1b}[0m".utf8))
    renderer.prepare(frame, dirty: frame.update(from: terminal))

    let (wide, high) = (Int(renderer.cell.width), Int(renderer.cell.height))
    let image = try #require(renderer.image(width: wide * 10, height: high * 3))
    let ink = (0 ..< wide).flatMap { x in (0 ..< high).map { y in pixel(image, x: x, y: y)[3] } }
    #expect(ink.contains { $0 > 200 }, "the M has no ink")
    #expect(ink.contains { $0 == 0 }, "the M's cell is filled")
    #expect(pixel(image, x: wide / 2, y: high + high / 2) == [0, 0, 255, 255]) // the red cell, solid
    #expect(pixel(image, x: wide / 2, y: high * 2 + high / 2) == [0, 0, 0, 0]) // an empty line is clear: glass shows
    #expect(pixel(image, x: wide * 5, y: high / 2) == [0, 0, 0, 0])
}

private final class Heard: @unchecked Sendable { var free: Bool?; var bytes = Data() }

@MainActor @Test func anAnswerLeavesWithTheTerminalFree() throws {
    let surface = try #require(TerminalSurface())
    let (heard, shared) = (Heard(), surface.shared)
    // Whoever sends an answer on may wait, or come back for the terminal: held meanwhile, it would stop the thread that draws.
    surface.onInput = { bytes in
        heard.bytes.append(bytes)
        heard.free = shared.lock.try()
        if heard.free == true { shared.lock.unlock() }
    }
    surface.feed(Data("\u{1b}[c".utf8)) // what are you? (DA1)
    #expect(String(decoding: heard.bytes, as: UTF8.self) == "\u{1b}[?62;22;52c")
    #expect(heard.free == true)
}

@MainActor @Test func aFirstSizeOfTheGridItWasMadeWithStillTellsTheTerminalItsCells() throws {
    let probe = try #require(TerminalSurface())
    probe.setFrameSize(NSSize(width: 100, height: 100))
    let (cell, scale) = (try #require(probe.renderer?.cell), probe.scale)
    let surface = try #require(TerminalSurface())
    let heard = Heard()
    surface.onResize = { _, _, _, _ in heard.bytes.append(1) }
    surface.setFrameSize(NSSize(width: (cell.width * 80 + 1) / scale, height: (cell.height * 24 + 1) / scale))
    #expect(surface.columns == 80 && surface.rows == 24 && heard.bytes.count == 1)
    // The pointer is found by the cell's size: unknown, every point was the last cell.
    let at = surface.withTerminal { $0.cell(at: VTPoint(x: cell.width * 5.5, y: cell.height * 2.5)) }
    #expect(at == (5, 2))
}

@MainActor @Test func aPaneIsDrawnAsOftenAsTheUserIsAtIt() {
    let least = { (now: TimeInterval, attended: TimeInterval?) in
        TerminalSurface.least(now: now, brisk: 0, attended: attended, display: 120)
    }
    #expect(least(10, 9.5) == 1.0 / 120) // typed in half a second ago, with the keys: at ProMotion's rate
    #expect(TerminalSurface.least(now: 10, brisk: 0, attended: 9.5, display: 60) == 1.0 / 60) // on a display of 60 Hz
    #expect(least(10, 8) == 1.0 / 20) // typed in, but two seconds ago: a program printing on its own
    #expect(least(10, nil) == 1.0 / 20) // without the keys
    #expect(TerminalSurface.least(now: 10, brisk: 10.2, attended: nil, display: 120) == 1.0 / 120) // scrolling
}

@MainActor @Test func aFrameWaitsForOneInFlightToLandNotForItsDrawable() {
    #expect(TerminalSurface.due(after: 10, inFlight: []) == 10)
    #expect(TerminalSurface.due(after: 10, inFlight: [9.99]) == 10) // one on its way: a band's buffer is free
    #expect(TerminalSurface.due(after: 10, inFlight: [9.98, 9.99]) == 9.98 + 0.1) // two: when one lands, or the oldest is given up on
    #expect(TerminalSurface.due(after: 10.2, inFlight: [9.98, 9.99]) == 10.2) // not before its own time
}
