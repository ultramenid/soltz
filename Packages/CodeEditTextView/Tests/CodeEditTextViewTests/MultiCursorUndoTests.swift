// Soltz: what is typed at several cursors (⌘D's) is undone and redone at all of them at once.
import AppKit
@testable import CodeEditTextView
import Testing

@MainActor @Suite
struct MultiCursorUndoTests {
    func view(_ text: String) -> TextView {
        TextView(string: text, font: .monospacedSystemFont(ofSize: 13, weight: .regular), textColor: .black,
                 lineHeightMultiplier: 1.2, wrapLines: false)
    }

    @Test func oneUndoTakesBackEveryCursorsEdit() throws {
        let text = "let a = one\nlet b = one\nlet c = one\n"
        let view = view(text)
        let ns = text as NSString
        var ranges: [NSRange] = [], from = 0
        while ranges.count < 3 {
            let found = ns.range(of: "one", range: NSRange(location: from, length: ns.length - from))
            ranges.append(found)
            from = NSMaxRange(found)
        }
        view.selectionManager.setSelectedRanges(ranges)
        view.insertText("two")
        // Each cursor after its own word, not moved on by the words replaced before it.
        #expect(view.selectionManager.textSelections.map(\.range.location) == [11, 23, 35])
        view.insertText("!") // a second key at the cursors: a step of its own
        #expect(view.string == "let a = two!\nlet b = two!\nlet c = two!\n")

        let undo = try #require(view._undoManager)
        undo.undo()
        #expect(view.string == "let a = two\nlet b = two\nlet c = two\n")
        undo.undo()
        #expect(view.string == text)
        #expect(view.selectionManager.textSelections.count == 3)

        undo.redo()
        #expect(view.string == "let a = two\nlet b = two\nlet c = two\n")
        // A single cursor's typing after it is its own step again.
        view.selectionManager.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertText("x")
        undo.undo()
        #expect(view.string == "let a = two\nlet b = two\nlet c = two\n")
    }

    @Test func backspaceAtEveryCursorIsOneStep() throws {
        let text = "ab\nab\nab\n"
        let view = view(text)
        view.selectionManager.setSelectedRanges([2, 5, 8].map { NSRange(location: $0, length: 0) })
        view.deleteBackward(nil)
        #expect(view.string == "a\na\na\n")
        try #require(view._undoManager).undo()
        #expect(view.string == text)
    }
}
