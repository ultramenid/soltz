// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import SoltzCanvas
import Testing

private func mouse(_ type: NSEvent.EventType, count: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                       eventNumber: 0, clickCount: count, pressure: 1)!
}

private func key(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = [], at time: TimeInterval = 0) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: 0, context: nil,
                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
}

private let down = String(UnicodeScalar(NSDownArrowFunctionKey)!), up = String(UnicodeScalar(NSUpArrowFunctionKey)!)

@MainActor
struct SelectionTests {
    let names = ["alpha", "beta", "bravo", "charlie", "delta", "echo", "foxtrot", "golf"]

    /// Eight rows of 20 points in a frame 100 tall: five in view.
    func list() -> (ListElement, changes: () -> [IndexSet]) {
        let list = ListElement()
        list.selectable = true
        list.rowHeight = 20
        list.rowCount = names.count
        list.typeSelectLabel = { names[$0] }
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        var changes: [IndexSet] = []
        list.onSelectionChange = { changes.append($0) }
        return (list, { changes })
    }

    func click(_ list: ListElement, row: Int, count: Int = 1, flags: NSEvent.ModifierFlags = []) {
        let point = CGPoint(x: 10, y: list.rect(ofRow: row).midY)
        _ = list.mouseDown(at: point, event: mouse(.leftMouseDown, count: count, flags: flags))
        _ = list.mouseUp(at: point, event: mouse(.leftMouseUp, count: count, flags: flags))
    }

    @Test func aClickSelectsTheRowAloneAndTheEmptyPartNone() {
        let (list, changes) = list()
        click(list, row: 2)
        #expect(list.selection == [2])
        click(list, row: 4)
        #expect(list.selection == [4])
        list.scroll(to: 0)
        list.rowCount = 3 // the rest of the frame is empty now
        _ = list.mouseDown(at: CGPoint(x: 10, y: 90), event: mouse(.leftMouseDown))
        #expect(list.selection.isEmpty)
        // Rows gone are taken out without a word, as a table's reload does; the empty part changed nothing more.
        #expect(changes() == [[2], [4]])
    }

    @Test func commandAddsAndTakesAwayShiftExtendsFromTheAnchor() {
        let (list, _) = list()
        click(list, row: 1)
        click(list, row: 3, flags: .command)
        #expect(list.selection == [1, 3])
        click(list, row: 1, flags: .command)
        #expect(list.selection == [3])
        click(list, row: 0, flags: .shift) // from 1, the row last clicked (taken away or not), up to 0
        #expect(list.selection == [0, 1])
        click(list, row: 4, flags: .shift) // the anchor stays where it was
        #expect(list.selection == [1, 2, 3, 4])
    }

    @Test func aSelectedRowKeepsTheSelectionUntilTheMouseComesUpInIt() {
        let (list, _) = list()
        click(list, row: 1)
        click(list, row: 3, flags: .shift)
        let point = CGPoint(x: 10, y: list.rect(ofRow: 2).midY)
        _ = list.mouseDown(at: point, event: mouse(.leftMouseDown))
        #expect(list.selection == [1, 2, 3]) // still all three: a drag would carry them
        _ = list.mouseUp(at: point, event: mouse(.leftMouseUp))
        #expect(list.selection == [2])
    }

    @Test func aDoubleClickOpensTheSelection() {
        let (list, _) = list()
        var opened: [IndexSet] = []
        list.onOpen = { opened.append($0) }
        click(list, row: 2)
        click(list, row: 2, count: 2)
        #expect(opened == [[2]])
    }

    @Test func theArrowsMoveTheSelectionShiftExtendsItAndItStaysInView() {
        let (list, _) = list()
        #expect(list.key(key(down, code: 125)))
        #expect(list.selection == [0]) // none selected: the first
        for _ in 0..<5 { _ = list.key(key(down, code: 125)) }
        #expect(list.selection == [5])
        #expect(list.rect(ofRow: 5).maxY <= list.frame.maxY) // scrolled to it
        _ = list.key(key(up, code: 126, flags: .shift))
        _ = list.key(key(up, code: 126, flags: .shift))
        #expect(list.selection == [3, 4, 5])
        for _ in 0..<10 { _ = list.key(key(down, code: 125)) }
        #expect(list.selection == [7]) // the last: no further
    }

    @Test func commandASelectsAll() {
        let (list, _) = list()
        #expect(list.key(key("a", flags: .command)))
        #expect(list.selection == IndexSet(integersIn: 0..<8))
    }

    @Test func typingANamesFirstLettersGoesToItWithinASecond() {
        let (list, _) = list()
        _ = list.key(key("b", at: 10))
        #expect(list.selection == [1]) // beta
        _ = list.key(key("r", at: 10.3))
        #expect(list.selection == [2]) // br: bravo
        _ = list.key(key("e", at: 12)) // a second later: a new name
        #expect(list.selection == [5]) // echo
    }

    @Test func theHostHasTheKeysFirst() {
        let (list, _) = list()
        list.onKey = { $0.characters == "\r" }
        #expect(list.key(key("\r", code: 36)))
        #expect(list.selection.isEmpty) // the host took it
    }

    @Test func theHostsSelectionIsTakenWithoutAWordAndShown() {
        let (list, changes) = list()
        list.select([6], reveal: true)
        #expect(list.selection == [6] && changes().isEmpty)
        #expect(list.rect(ofRow: 6).maxY <= list.frame.maxY)
        list.rowCount = 4 // the rows it had are gone
        #expect(list.selection.isEmpty)
    }

    @Test func aMenuIsForTheSelectionWhenTheRowIsInItElseForTheRowAndOutlinesThem() {
        let (list, _) = list()
        var asked: [IndexSet] = []
        list.menuForRows = { asked.append($0); return NSMenu() }
        var outlined: [Int] = []
        list.paintRow = { index, _, state, _, _ in if state.menuTarget { outlined.append(index) } }
        click(list, row: 1)
        click(list, row: 2, flags: .shift)
        _ = list.menu(at: CGPoint(x: 10, y: list.rect(ofRow: 2).midY), event: mouse(.rightMouseDown))
        _ = list.menu(at: CGPoint(x: 10, y: list.rect(ofRow: 4).midY), event: mouse(.rightMouseDown))
        _ = list.menu(at: CGPoint(x: 10, y: 99), event: mouse(.rightMouseDown)) // row 4 is the last in view: 99 is in it
        #expect(asked[0] == [1, 2] && asked[1] == [4])
        var scene = Scene(size: CGSize(width: 200, height: 100))
        list.paint(&scene, PaintContext(cache: CanvasRenderer()!.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua)!))
        #expect(outlined == [4])
        list.menuClosed()
        outlined = []
        list.paint(&scene, PaintContext(cache: CanvasRenderer()!.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua)!))
        #expect(outlined.isEmpty)
    }

    @Test func aListThatDoesNotSelectTakesNoKeys() {
        let list = ListElement()
        list.rowCount = 3
        #expect(!list.takesKeys)
        #expect(!list.key(key(down, code: 125)))
    }

    @Test func anImageIsDrawnInItsOwnColoursOnceForItsKey() throws {
        let renderer = try #require(CanvasRenderer())
        var made = 0
        func make() -> NSImage? {
            made += 1
            return NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
                NSColor.systemRed.setFill()
                rect.fill()
                return true
            }
        }
        var scene = Scene(size: CGSize(width: 40, height: 40))
        scene.image("red", in: CGRect(x: 4, y: 4, width: 16, height: 16), cache: renderer.glyphs, scale: 2, make: make)
        scene.image("red", in: CGRect(x: 20, y: 20, width: 16, height: 16), cache: renderer.glyphs, scale: 2, make: make)
        #expect(made == 1)
        let image = try #require(renderer.image(scene, size: CGSize(width: 40, height: 40), scale: 2))
        let data = image.dataProvider!.data! as Data
        let at = 24 * image.bytesPerRow + 24 * 4 // in the first
        #expect(data[at + 2] > 200 && data[at + 1] < 120 && data[at + 3] == 255) // red, opaque
        #expect(data[2 * image.bytesPerRow + 2 * 4 + 3] == 0) // outside both
    }
}
