// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import SoltzVT

@Test func whatAProgramWritesIsOnTheScreenWithoutItsEscapeSequences() throws {
    let terminal = try #require(VTTerminal(columns: 40, rows: 5))
    terminal.write(Data("deploy $ \u{1b}[1;32muptime\u{1b}[0m\r\n10:44 up 41 days\r\n".utf8))
    #expect(terminal.text() == "deploy $ uptime\n10:44 up 41 days")
}

@Test func aNarrowerTerminalWrapsWhatItHad() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 5))
    terminal.write(Data("abcdefghijklmnopqrst".utf8))
    #expect(terminal.resize(columns: 10, rows: 5, cellWidth: 8, cellHeight: 16))
    // A soft wrap is one line still: the text reads the same, on two rows of the screen.
    #expect(terminal.text() == "abcdefghijklmnopqrst")
}

@Test func moreThanTheScreenHoldsScrollsOffTheTop() throws {
    let terminal = try #require(VTTerminal(columns: 10, rows: 2))
    terminal.write(Data("one\r\ntwo\r\nthree".utf8))
    #expect(terminal.text()?.hasSuffix("two\nthree") == true)
}

@Test func aFrameSaysWhatToDrawAndOnlyWhatChanged() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    let frame = try #require(VTFrame())
    terminal.write(Data("plain \u{1b}[1;4;38;2;255;128;0mhot\u{1b}[0m\r\n\u{1b}[41m \u{1b}[0m".utf8))

    #expect(frame.update(from: terminal) == .full)
    #expect(frame.columns == 20 && frame.rows == 4)
    #expect(frame.cursor == VTCursor(column: 1, row: 1, style: .block))
    var drawn: [Int: [VTCell]] = [:]
    frame.eachRow(dirtyOnly: false) { drawn[$0] = $1 }
    #expect(drawn.count == 4)
    #expect(drawn[0]?.map(\.text).joined() == "plainhot") // the blank between them has nothing to draw
    let hot = try #require(drawn[0]?.first { $0.text == "h" })
    #expect(hot.column == 6 && hot.bold && hot.underlined && !hot.italic)
    #expect(hot.foreground == VTColor(red: 255, green: 128, blue: 0))
    let red = try #require(drawn[1]?.first)
    #expect(red.text.isEmpty && red.background != nil)
    #expect(drawn[2]?.isEmpty == true)

    // Drawn: nothing to draw until something changes, and then the changed lines alone: the one written, and the
    // one the cursor left.
    frame.clean()
    #expect(frame.update(from: terminal) == .clean)
    terminal.write(Data("\u{1b}[4;1Hlast".utf8))
    #expect(frame.update(from: terminal) == .partial)
    var changed: [Int] = []
    frame.eachRow(dirtyOnly: true) { y, _ in changed.append(y) }
    #expect(changed == [1, 3])
}

@Test func aProgramThatAsksWhereTheCursorIsGetsItsAnswer() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    var answers: [String] = []
    terminal.onReply = { answers.append(String(decoding: $0, as: UTF8.self)) }
    terminal.write(Data("ab\r\ncd\u{1b}[6n".utf8))
    #expect(answers == ["\u{1b}[2;3R"])
}

@Test func aNewTerminalIsSetAsTheShippedEngineIs() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 3))
    let frame = try #require(VTFrame())
    // A flag is two code points and one grapheme: one cell's.
    terminal.write(Data("\u{1F1EE}\u{1F1E9}".utf8))
    _ = frame.update(from: terminal)
    #expect(frame.cursorBlinks)
    var texts: [String] = []
    frame.eachRow(dirtyOnly: false) { _, cells in texts += cells.map(\.text) }
    #expect(texts == ["\u{1F1EE}\u{1F1E9}"])
    // A program has the cursor steady, and a reset gives the blink back.
    terminal.write(Data("\u{1b}[2 q".utf8))
    _ = frame.update(from: terminal)
    #expect(!frame.cursorBlinks)
    terminal.write(Data("\u{1b}c".utf8))
    _ = frame.update(from: terminal)
    #expect(frame.cursorBlinks)
}
