// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import SoltzVT

@Test func aTerminalDrawsInTheColoursItWasGiven() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 2))
    let frame = try #require(VTFrame())
    let (ink, paper, mark) = (VTColor(red: 10, green: 20, blue: 30), VTColor(red: 240, green: 230, blue: 220), VTColor(red: 1, green: 2, blue: 3))
    terminal.setForeground(ink)
    terminal.setBackground(paper)
    terminal.setCursorColor(mark)
    // Red alone is the app's: the fifteen after it stay the library's.
    terminal.setPalette([VTColor(red: 0, green: 0, blue: 0), VTColor(red: 200, green: 30, blue: 40)])
    // Red behind a blank, red text, green text, and an underline in red by its place in the palette.
    terminal.write(Data("\u{1b}[41m \u{1b}[0m\u{1b}[31mr\u{1b}[32mg\u{1b}[0m\u{1b}[4:3;58;5;1mu".utf8))

    #expect(frame.update(from: terminal) == .full)
    #expect(frame.foreground == ink && frame.background == paper && frame.cursorColor == mark)
    var cells: [VTCell] = []
    frame.eachRow(dirtyOnly: false) { if $0 == 0 { cells = $1 } }
    let red = VTColor(red: 200, green: 30, blue: 40)
    #expect(cells.map(\.column) == [0, 1, 2, 3])
    #expect(cells[0].background == red && cells[1].foreground == red)
    #expect(cells[2].foreground != nil && cells[2].foreground != red)
    #expect(cells[3].underline == .curly && cells[3].underlineColor == red && cells[3].underlined)

    // Given back: the library's own red, and no cursor colour.
    terminal.setPalette([])
    terminal.setCursorColor(nil)
    #expect(frame.update(from: terminal) != .clean)
    frame.eachRow(dirtyOnly: false) { if $0 == 0 { cells = $1 } }
    #expect(cells[0].background != red && cells[0].background != nil)
    #expect(frame.cursorColor == nil)
}
