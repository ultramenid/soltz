// Soltz: cursors and selections that meet are merged into one, as VS Code's, Zed's and Xcode's are.
import AppKit
@testable import CodeEditTextView
import Testing

@MainActor @Suite
struct MergeCursorsTests {
    func view(_ text: String) -> TextView {
        TextView(string: text, font: .monospacedSystemFont(ofSize: 13, weight: .regular), textColor: .black,
                 lineHeightMultiplier: 1.2, wrapLines: false)
    }

    func ranges(_ view: TextView) -> [NSRange] {
        view.selectionManager.textSelections.map(\.range)
    }

    @Test func cursorsMovedOntoOneOffsetAreOne() {
        let view = view("abc")
        view.selectionManager.setSelectedRanges([0, 1].map { NSRange(location: $0, length: 0) })
        view.selectionManager.moveSelections(direction: .backward, destination: .character)
        #expect(ranges(view) == [NSRange(location: 0, length: 0)])
        view.insertText("x")
        #expect(view.string == "xabc")
    }

    @Test func overlappingExtendedSelectionsAreOne() {
        let view = view("abcdef")
        let manager = view.selectionManager!
        manager.setSelectedRanges([1, 3].map { NSRange(location: $0, length: 0) })
        manager.moveSelections(direction: .forward, destination: .character, modifySelection: true)
        manager.moveSelections(direction: .forward, destination: .character, modifySelection: true)
        // Touching only: still two.
        #expect(ranges(view) == [NSRange(location: 1, length: 2), NSRange(location: 3, length: 2)])
        manager.moveSelections(direction: .forward, destination: .character, modifySelection: true)
        #expect(ranges(view) == [NSRange(location: 1, length: 5)])
        // Still anchored where it began.
        manager.moveSelections(direction: .backward, destination: .character, modifySelection: true)
        #expect(ranges(view) == [NSRange(location: 1, length: 4)])
    }

    @Test func backwardSelectionsKeepTheirEndAnchored() {
        let view = view("abcdef")
        let manager = view.selectionManager!
        manager.setSelectedRanges([3, 5].map { NSRange(location: $0, length: 0) })
        for _ in 0..<3 {
            manager.moveSelections(direction: .backward, destination: .character, modifySelection: true)
        }
        #expect(ranges(view) == [NSRange(location: 0, length: 5)])
        manager.moveSelections(direction: .forward, destination: .character, modifySelection: true)
        #expect(ranges(view) == [NSRange(location: 1, length: 4)])
    }

    @Test func apartStaySeparate() {
        let view = view("abcdef")
        view.selectionManager.setSelectedRanges([0, 3].map { NSRange(location: $0, length: 0) })
        view.selectionManager.moveSelections(direction: .forward, destination: .character)
        #expect(ranges(view) == [NSRange(location: 1, length: 0), NSRange(location: 4, length: 0)])
        view.insertText("x")
        #expect(view.string == "axbcdxef")
    }

    @Test func setSelectedRangesMerges() {
        let view = view("abcdefghij")
        view.selectionManager.setSelectedRanges([
            NSRange(location: 4, length: 3), NSRange(location: 0, length: 3), NSRange(location: 2, length: 3),
            NSRange(location: 9, length: 0), NSRange(location: 7, length: 2), // a cursor on a selection's end
            NSRange(location: 9, length: 1) // touches the one before: kept apart
        ])
        #expect(ranges(view) == [
            NSRange(location: 0, length: 7), NSRange(location: 7, length: 2), NSRange(location: 9, length: 1)
        ])
    }
}
