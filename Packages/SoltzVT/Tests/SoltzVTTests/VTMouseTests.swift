// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import SoltzVT

/// A terminal with cells of 10 by 20 pixels, and what tells its program of the mouse.
private func mouse(_ written: String, rows: UInt16 = 5) throws -> (VTTerminal, VTMouse) {
    let terminal = try #require(VTTerminal(columns: 20, rows: rows))
    #expect(terminal.resize(columns: 20, rows: rows, cellWidth: 10, cellHeight: 20))
    terminal.write(Data(written.utf8))
    return (terminal, try #require(VTMouse(terminal)))
}

/// The middle of a cell.
private func spot(_ column: Int, _ row: Int) -> VTPoint { VTPoint(x: Double(column) * 10 + 5, y: Double(row) * 20 + 10) }

private func text(_ bytes: Data?) -> String? { bytes.map { String(decoding: $0, as: UTF8.self) } }

@Test func aProgramThatDidNotAskIsToldNothingOfTheMouse() throws {
    let (terminal, mouse) = try mouse("")
    #expect(!terminal.wantsMouse)
    #expect(mouse.report(.press, .left, at: spot(3, 1)) == nil)
}

@Test func aClickIsToldInTheFormatTheProgramChose() throws {
    let (terminal, mouse) = try mouse("\u{1b}[?1000h\u{1b}[?1006h")
    #expect(terminal.wantsMouse)
    #expect(text(mouse.report(.press, .left, at: spot(3, 1))) == "\u{1b}[<0;4;2M")
    #expect(text(mouse.report(.release, .left, at: spot(3, 1))) == "\u{1b}[<0;4;2m")
    #expect(text(mouse.report(.press, .right, at: spot(0, 0), mods: .control)) == "\u{1b}[<18;1;1M")
    // Mode 1000 is clicks alone.
    #expect(mouse.report(.motion, .left, at: spot(5, 1)) == nil)
    // A press on what the surface has past the last whole cell is that cell's.
    #expect(text(mouse.report(.press, .left, at: VTPoint(x: 204, y: 103))) == "\u{1b}[<0;20;5M")

    // With no format asked for it is X10's: three bytes, each 32 and the number.
    terminal.write(Data("\u{1b}[?1006l".utf8))
    #expect(mouse.report(.press, .left, at: spot(3, 1)) == Data([0x1b, 0x5b, 0x4d, 32, 36, 34]))

    // By the pixel, where the program asked for that.
    terminal.write(Data("\u{1b}[?1016h".utf8))
    #expect(text(mouse.report(.press, .left, at: VTPoint(x: 35, y: 27))) == "\u{1b}[<0;35;27M")

    terminal.write(Data("\u{1b}[?1000l".utf8))
    #expect(!terminal.wantsMouse && mouse.report(.press, .left, at: spot(3, 1)) == nil)
}

@Test func aDragIsToldOnceACell() throws {
    let (_, mouse) = try mouse("\u{1b}[?1002h\u{1b}[?1006h")
    #expect(text(mouse.report(.press, .left, at: spot(3, 1))) == "\u{1b}[<0;4;2M")
    #expect(text(mouse.report(.motion, .left, at: spot(4, 1))) == "\u{1b}[<32;5;2M")
    #expect(mouse.report(.motion, .left, at: VTPoint(x: 47, y: 30)) == nil) // the same cell
    #expect(mouse.report(.motion, nil, at: spot(6, 1)) == nil) // no button held: mode 1003 alone tells that
}

@Test func theWheelIsTheUsersUntilAProgramTakesIt() throws {
    let lines = (1 ... 30).map { "line-\($0)" }.joined(separator: "\r\n")
    let (terminal, mouse) = try mouse(lines)

    // A shell: the scrollback.
    #expect(mouse.wheel(rows: -2, at: spot(3, 1)) == nil)
    #expect(!terminal.isAtBottom)
    #expect(mouse.wheel(rows: 2, at: spot(3, 1)) == nil)
    #expect(terminal.isAtBottom)

    // A pager, in the alternate screen: arrow keys, in the form its cursor-key mode says.
    terminal.write(Data("\u{1b}[?1049h".utf8))
    #expect(text(mouse.wheel(rows: -2, at: spot(3, 1))) == "\u{1b}[A\u{1b}[A")
    terminal.write(Data("\u{1b}[?1h".utf8))
    #expect(text(mouse.wheel(rows: 1, at: spot(3, 1))) == "\u{1b}OB")
    // One that turned alternate scroll off gets nothing, and there is no scrollback to move through.
    terminal.write(Data("\u{1b}[?1007l".utf8))
    #expect(mouse.wheel(rows: -1, at: spot(3, 1)) == nil)
    #expect(terminal.isAtBottom)

    // A program that asked for the mouse: a report a row, and the viewport stays.
    terminal.write(Data("\u{1b}[?1049l\u{1b}[?1000h\u{1b}[?1006h".utf8))
    #expect(text(mouse.wheel(rows: -2, at: spot(3, 1))) == "\u{1b}[<64;4;2M\u{1b}[<64;4;2M")
    #expect(text(mouse.wheel(rows: 1, at: spot(3, 1))) == "\u{1b}[<65;4;2M")
    #expect(terminal.isAtBottom)
}
