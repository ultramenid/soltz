// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import SoltzVT

/// A terminal with cells of 10 by 20 pixels, which `spot` counts in.
private func terminal(columns: UInt16, rows: UInt16, _ written: String) throws -> VTTerminal {
    let terminal = try #require(VTTerminal(columns: columns, rows: rows))
    #expect(terminal.resize(columns: columns, rows: rows, cellWidth: 10, cellHeight: 20))
    terminal.write(Data(written.utf8))
    return terminal
}

/// A point in a cell: near its left edge, where a drag to the right starts, unless `across` says how far over.
private func spot(_ column: Int, _ row: Int, across: Double = 0.2) -> VTPoint {
    VTPoint(x: (Double(column) + across) * 10, y: Double(row) * 20 + 10)
}

/// The rows of a frame as text, and the columns selected in each.
private func drawn(_ frame: VTFrame, dirtyOnly: Bool = false) -> [Int: (text: String, selected: [Int])] {
    var rows: [Int: (text: String, selected: [Int])] = [:]
    frame.eachRow(dirtyOnly: dirtyOnly) { rows[$0] = ($1.map(\.text).joined(), $1.filter(\.selected).map(\.column)) }
    return rows
}

@Test func aDragSelectsFromThePressToThePointer() throws {
    let terminal = try terminal(columns: 20, rows: 4, "hello world\r\nsecond line")
    let gesture = try #require(VTGesture(terminal))
    let frame = try #require(VTFrame())
    _ = frame.update(from: terminal)
    frame.clean()

    gesture.press(at: spot(0, 0))
    #expect(!terminal.hasSelection && terminal.selectedText() == nil)
    gesture.drag(to: spot(4, 0, across: 0.8))
    #expect(terminal.selectedText() == "hello")
    // The library says which rows a selection changed, by itself: a frame owed is enough to draw one.
    #expect(frame.update(from: terminal) != .clean)
    #expect(drawn(frame, dirtyOnly: true)[0]?.selected == [0, 1, 2, 3, 4])
    #expect(drawn(frame)[1]?.selected == [])
    frame.clean()

    // On to the next row: the rest of the first comes with it, and the row ends where its text does.
    gesture.drag(to: spot(5, 1, across: 0.8))
    #expect(terminal.selectedText() == "hello world\nsecond")
    #expect(frame.update(from: terminal) != .clean)
    #expect(drawn(frame, dirtyOnly: true)[1]?.selected == [0, 1, 2, 3, 4, 5])
    frame.clean()
    // And back: the row it left is to be drawn again too, without its selection.
    gesture.drag(to: spot(4, 0, across: 0.8))
    #expect(frame.update(from: terminal) != .clean)
    #expect(drawn(frame, dirtyOnly: true)[1]?.selected == [])
    frame.clean()
    gesture.drag(to: spot(5, 1, across: 0.8))
    _ = frame.update(from: terminal)
    frame.clean()
    #expect(!gesture.release(at: spot(5, 1))) // a drag, not a click

    // The selection is on the text, not on the screen: output that scrolls it up leaves it what it was.
    terminal.write(Data("\r\n\r\n\r\nmore".utf8))
    #expect(terminal.selectedText() == "hello world\nsecond")

    // Shift and a click: a drag from where the last press was.
    gesture.drag(to: spot(1, 1, across: 0.8))
    #expect(terminal.selectedText()?.hasPrefix("hello world\n") == true)

    // A click takes the selection away.
    _ = frame.update(from: terminal)
    frame.clean()
    gesture.press(at: spot(2, 1))
    #expect(gesture.release(at: spot(2, 1)))
    #expect(!terminal.hasSelection)
    #expect(frame.update(from: terminal) != .clean)
}

@Test func aDragToTheLeftSelectsBackwardsAndOneWithOptionABlock() throws {
    let terminal = try terminal(columns: 20, rows: 4, "hello world\r\nsecond line")
    let gesture = try #require(VTGesture(terminal))
    // Pressed past the middle of the "o", dragged back to the start of the "e".
    gesture.press(at: spot(4, 0, across: 0.8))
    gesture.drag(to: spot(1, 0))
    #expect(terminal.selectedText() == "ello")

    gesture.press(at: spot(1, 0))
    gesture.drag(to: spot(3, 1, across: 0.8), rectangle: true)
    #expect(terminal.selectedText() == "ell\neco")
}

@Test func twoClicksTakeTheWordAndThreeTheLine() throws {
    let terminal = try terminal(columns: 20, rows: 4, "hello world\r\nsecond line")
    let gesture = try #require(VTGesture(terminal))
    gesture.press(at: spot(8, 0), clicks: 2)
    #expect(terminal.selectedText() == "world")
    // Held and dragged, a double click goes on by the word.
    gesture.drag(to: spot(1, 1))
    #expect(terminal.selectedText() == "world\nsecond")
    gesture.release(at: spot(1, 1))

    gesture.press(at: spot(8, 0), clicks: 3)
    #expect(terminal.selectedText() == "hello world")
    gesture.press(at: spot(8, 1), clicks: 4) // the system counts on; it stays the line
    #expect(terminal.selectedText() == "second line")
}

@Test func aDragWithNoPressBeforeItLeavesTheSelectionAlone() throws {
    let terminal = try terminal(columns: 20, rows: 4, "hello world")
    let gesture = try #require(VTGesture(terminal))
    terminal.selectAll()
    gesture.drag(to: spot(3, 0))
    #expect(terminal.selectedText() == "hello world")
    terminal.clearSelection()
    #expect(!terminal.hasSelection)
}

@Test func aWrappedLineCopiesAsOneLineWithoutTrailingBlanks() throws {
    // Twenty-five letters on rows of ten, then a line that ends in blanks the program wrote.
    let terminal = try terminal(columns: 10, rows: 5, "abcdefghijklmnopqrstuvwxy\r\nends   \r\nlast")
    terminal.selectAll()
    #expect(terminal.selectedText() == "abcdefghijklmnopqrstuvwxy\nends\nlast")
}

@Test func theViewportGoesUpIntoTheScrollbackAndBack() throws {
    let lines = (1 ... 100).map { "line-\($0)" }
    let terminal = try terminal(columns: 20, rows: 5, lines.joined(separator: "\r\n"))
    let frame = try #require(VTFrame())
    _ = frame.update(from: terminal)
    #expect(terminal.isAtBottom && terminal.scrollbackRows == 95)
    #expect(drawn(frame)[0]?.text == "line-96" && drawn(frame)[4]?.text == "line-100")
    frame.clean()

    terminal.scroll(rows: -3)
    #expect(!terminal.isAtBottom)
    // The library says every row changed, by itself: a frame owed is enough to draw a scroll.
    #expect(frame.update(from: terminal) != .clean)
    #expect(drawn(frame, dirtyOnly: true).count == 5)
    #expect(drawn(frame)[0]?.text == "line-93" && drawn(frame)[4]?.text == "line-97")

    // A selection made up there is of what is seen there.
    terminal.select(nil)
    let gesture = try #require(VTGesture(terminal))
    gesture.press(at: spot(0, 0), clicks: 3)
    #expect(terminal.selectedText() == "line-93")

    terminal.scrollToTop()
    _ = frame.update(from: terminal)
    #expect(drawn(frame)[0]?.text == "line-1")
    terminal.scroll(rows: -50) // it stops at the top
    _ = frame.update(from: terminal)
    #expect(drawn(frame)[0]?.text == "line-1")

    terminal.scrollToBottom()
    _ = frame.update(from: terminal)
    #expect(terminal.isAtBottom && drawn(frame)[4]?.text == "line-100")
}

@Test func aCellSaysTheLinkAProgramPutOnIt() throws {
    let terminal = try terminal(columns: 40, rows: 2, "\u{1b}]8;;https://example.com/a?b=1\u{1b}\\link\u{1b}]8;;\u{1b}\\ plain")
    #expect(terminal.hyperlink(column: 1, row: 0) == "https://example.com/a?b=1")
    #expect(terminal.hyperlink(column: 6, row: 0) == nil)
    #expect(terminal.hyperlink(column: 0, row: 1) == nil)
    #expect(terminal.hyperlink(column: 400, row: 9) == nil) // no such cell
}

@Test func aPointOutsideTheGridIsTheNearestCell() throws {
    let terminal = try terminal(columns: 20, rows: 4, "")
    #expect(terminal.cell(at: VTPoint(x: 35, y: 45)) == (3, 2))
    #expect(terminal.cell(at: VTPoint(x: -8, y: 5000)) == (0, 3))
    #expect(terminal.cell(at: VTPoint(x: 1e12, y: -1)) == (19, 0))
}

@Test func findGoesUpThroughTheHistoryAndSelectsEachMatch() throws {
    // Thirty lines on a screen of four: most of them, and two of the three matches, are in the scrollback.
    let lines = (1 ... 30).map { $0 == 3 || $0 == 17 || $0 == 29 ? "line \($0) Needle" : "line \($0)" }
    let terminal = try terminal(columns: 20, rows: 4, lines.joined(separator: "\r\n"))
    let search = try #require(VTSearch(terminal))

    search.look(for: "needle") // ASCII letters in either case
    #expect(search.place.total == 3 && search.place.current == nil)
    #expect(search.select(older: true) && search.place.current == 1 && terminal.selectedText() == "Needle")
    search.select(older: true)
    #expect(search.place.current == 2 && !terminal.isAtBottom) // brought into view, up in the scrollback
    search.select(older: true)
    search.select(older: true) // round from the oldest to the newest
    #expect(search.place.current == 1)
    search.select(older: false)
    #expect(search.place.current == 3)

    search.look(for: "nowhere")
    #expect(!search.select(older: true) && search.place.total == 0 && !terminal.hasSelection)
}
