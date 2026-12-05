// Soltz: copy, cut and paste at several cursors, as VS Code has them.
import AppKit
@testable import CodeEditTextView
import Testing

@MainActor @Suite
struct CopyPasteTests {
    let board = NSPasteboard(name: .init("soltz-test-\(UUID())"))

    func view(_ text: String) -> TextView {
        TextView(string: text, font: .monospacedSystemFont(ofSize: 13, weight: .regular), textColor: .black,
                 lineHeightMultiplier: 1.2, wrapLines: false)
    }

    func cursors(_ view: TextView, _ locations: [Int]) {
        view.selectionManager.setSelectedRanges(locations.map { NSRange(location: $0, length: 0) })
    }

    @Test func cutWithAnEmptyCursorTakesItsLine() {
        let view = view("one\ntwo\nthree")
        cursors(view, [6])
        view.cut(to: board)
        #expect(board.string(forType: .string) == "two\n")
        #expect(view.string == "one\nthree")
    }

    @Test func cutTakesOnlyTheSelectionsNotEmpty() {
        let view = view("abc\ndef\n")
        view.selectionManager.setSelectedRanges([NSRange(location: 1, length: 0), NSRange(location: 4, length: 2)])
        view.cut(to: board)
        #expect(board.string(forType: .string) == "de")
        #expect(view.string == "abc\nf\n")
    }

    @Test func copyOfThreeSelectionsIsOneString() {
        let view = view("a1\nb2\nc3\n")
        view.selectionManager.setSelectedRanges([0, 3, 6].map { NSRange(location: $0, length: 1) })
        view.copy(to: board)
        #expect(board.string(forType: .string) == "a\nb\nc")
        #expect(board.pasteboardItems?.count == 1)
    }

    @Test func threeLinesAtThreeCursorsSpread() throws {
        let text = "x\nx\nx\n"
        let view = view(text)
        cursors(view, [1, 3, 5])
        board.clearContents()
        board.setString("a\nb\nc\n", forType: .string)
        view.paste(from: board)
        #expect(view.string == "xa\nxb\nxc\n")
        #expect(view.selectionManager.textSelections.map(\.range.location) == [2, 5, 8])
        try #require(view._undoManager).undo()
        #expect(view.string == text)
    }

    @Test func oneLineAtThreeCursorsRepeats() {
        let view = view("x\nx\nx\n")
        cursors(view, [1, 3, 5])
        board.clearContents()
        board.setString("ab", forType: .string)
        view.paste(from: board)
        #expect(view.string == "xab\nxab\nxab\n")
    }
}
