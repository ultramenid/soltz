// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import SoltzCanvas
import Testing

private func mouse(_ type: NSEvent.EventType) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                       eventNumber: 0, clickCount: 1, pressure: 1)!
}

/// A drag as AppKit hands one to a destination: where it is, in the window.
@MainActor
private final class Dragging: NSObject, @MainActor NSDraggingInfo {
    var draggingLocation: NSPoint
    init(at point: NSPoint) { draggingLocation = point }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { .copy }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { .general }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to _: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options _: NSDraggingItemEnumerationOptions, for _: NSView?, classes _: [AnyClass],
                                searchOptions _: [NSPasteboard.ReadingOptionKey: Any],
                                using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}

@MainActor
struct HeightsTests {
    /// Rows of 10, 20 and 30 points in turn, in a frame 100 tall: their tops are 0, 10, 30, 60, 70, 90, 120, 130, 150, 180.
    func list(rows: Int = 10, asked: (() -> Void)? = nil) -> ListElement {
        let list = ListElement()
        list.rowCount = rows
        list.heightOfRow = { asked?(); return 10 + CGFloat($0 % 3) * 10 }
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        return list
    }

    @Test func eachRowIsWhereTheHeightsAboveItPutIt() {
        let list = list()
        #expect(list.rect(ofRow: 2) == CGRect(x: 0, y: 30, width: 200, height: 30))
        #expect(list.contentHeight == 190)
        #expect(list.row(at: CGPoint(x: 1, y: 0)) == 0)
        #expect(list.row(at: CGPoint(x: 1, y: 29.9)) == 1)
        #expect(list.row(at: CGPoint(x: 1, y: 30)) == 2)
        #expect(list.visibleRows == 0..<6) // row 6's top is at 120
        list.scroll(to: 60) // row 3's top at the view's
        #expect(list.visibleRows == 3..<9) // row 8's top is at 150, under the bottom edge at 160; row 9's at 180
        list.scroll(to: 65)
        #expect(list.visibleRows == 3..<9)
        #expect(list.rect(ofRow: 3).minY == -5)
        #expect(list.row(at: CGPoint(x: 1, y: 99.9)) == 8) // 164.9: in row 8, 150 to 180
        list.scroll(to: 90) // the end: 190 - 100
        #expect(list.offset == 90 && list.visibleRows == 5..<10)
        #expect(list.row(at: CGPoint(x: 1, y: 99.9)) == 9)
    }

    @Test func insetsAreAboveAndBelowTheRows() {
        let list = list()
        list.insets = (4, 6)
        #expect(list.rect(ofRow: 0).minY == 4)
        #expect(list.contentHeight == 200)
        #expect(list.row(at: CGPoint(x: 1, y: 2)) == nil)
        list.scroll(to: 100)
        #expect(list.row(at: CGPoint(x: 1, y: 95)) == nil) // 195: under the last row, in the bottom inset
    }

    @Test func anEmptyListHasNoRowsAnywhere() {
        let list = list(rows: 0)
        list.insets = (4, 4)
        #expect(list.visibleRows.isEmpty && list.contentHeight == 8)
        #expect(list.row(at: CGPoint(x: 1, y: 5)) == nil)
        #expect(list.rect(ofRow: 0).height == 0)
    }

    @Test func theHeightsAreAskedOnceAfterAnInvalidationNotPerFrameOrScroll() {
        var asked = 0
        let list = list(rows: 100_000) { asked += 1 }
        var scene = Scene(size: CGSize(width: 200, height: 100))
        let context = PaintContext(cache: CanvasRenderer()!.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua)!)
        list.paint(&scene, context)
        list.scroll(to: 500_000)
        list.paint(&scene, context)
        _ = list.row(at: CGPoint(x: 1, y: 50))
        #expect(asked == 100_000)
        list.invalidateHeights()
        #expect(asked == 100_000) // not until it is next asked
        list.paint(&scene, context)
        #expect(asked == 200_000)
    }

    @Test func theRowAtTheTopStaysWhereItIsWhenRowsAboveItGrow() {
        var heights = [CGFloat](repeating: 20, count: 120)
        let list = ListElement()
        list.rowCount = 100
        list.heightOfRow = { heights[$0] }
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.scroll(to: 210) // row 10, 10 points into it
        #expect(list.rect(ofRow: 10).minY == -10)
        for index in 0..<5 { heights[index] = 40 }
        list.invalidateHeights()
        #expect(list.rect(ofRow: 10).minY == -10)
        #expect(list.offset == 310)
        for index in 0..<5 { heights[index] = 20 }
        list.invalidateHeights(keeping: false) // the offset kept, not the row
        #expect(list.offset == 310 && list.rect(ofRow: 15).minY == -10)
        list.rowCount = 120 // rows after it: it stays
        #expect(list.offset == 310)
    }

    @Test func rowsOfOneHeightGivenHeightsKeepTheirTopRow() {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 100
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.scroll(to: 50) // row 2, 10 points into it
        list.heightOfRow = { _ in 30 }
        #expect(list.offset == 70 && list.rect(ofRow: 2).minY == -10)
    }

    @Test func scrollToCenterPutsTheRowsMiddleInTheViewsAsNearAsTheEndsLet() {
        let list = list(rows: 30)
        list.scroll(toCenter: 6) // 120 to 130: its middle 125 at 50
        #expect(list.offset == 75)
        #expect(list.rect(ofRow: 6).midY == list.frame.midY)
        list.scroll(toCenter: 0)
        #expect(list.offset == 0)
    }

    @Test func theHostIsToldOfTheRowsInViewAndTheOffsetOnceEach() throws {
        let list = list(rows: 30)
        var rows: [Range<Int>] = [], offsets: [CGFloat] = []
        list.onVisibleRowsChange = { rows.append($0) }
        list.onScroll = { offsets.append($0) }
        list.place(in: list.frame)
        list.scroll(to: 60)
        list.scroll(to: 65) // the same rows
        #expect(rows == [0..<6, 3..<9])
        #expect(offsets == [0, 60, 65])
        // Rows changed: the canvas lays the list out again, which tells.
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        view.root = list
        view.layout()
        view.needsLayout = false
        list.rowCount = 2
        #expect(view.needsLayout)
        view.layout()
        #expect(rows.last == 0..<2)
    }

    @Test func rowsOfOneHeightAreAsTheyWere() {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 10
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.scroll(to: 30)
        list.rowHeight = 10 // the offset stays, as it did
        #expect(list.offset == 30 && list.maxOffset == 0)
        list.rowHeight = 20
        list.scroll(to: 30)
        list.rowCount = 12
        #expect(list.offset == 30 && list.visibleRows == 1..<7)
    }
}

@MainActor
struct RegionTests {
    /// Eight rows of 20 points, selectable, each with a "+" at its right end 20 points wide.
    func list(pressed: @escaping (Int) -> Void = { _ in }) -> ListElement {
        let list = ListElement()
        list.selectable = true
        list.rowHeight = 20
        list.rowCount = 8
        list.regions = { index, rect in
            [RowRegion(id: "plus", rect: CGRect(x: rect.maxX - 20, y: rect.minY, width: 20, height: rect.height), toolTip: "New",
                       accessibilityLabel: "New Tab", press: { _ in pressed(index) }),
             RowRegion(id: "label", rect: CGRect(x: rect.minX, y: rect.minY, width: 40, height: rect.height), toolTip: "Name")]
        }
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        return list
    }

    func states(_ list: ListElement) -> [Int: RowState] {
        var states: [Int: RowState] = [:]
        list.paintRow = { index, _, state, _, _ in states[index] = state }
        var scene = Scene(size: CGSize(width: 200, height: 100))
        list.paint(&scene, PaintContext(cache: CanvasRenderer()!.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua)!))
        return states
    }

    @Test func aPressInARegionIsItsAloneNotTheRows() {
        var pressed: [Int] = [], clicked: [Int] = []
        let list = list { pressed.append($0) }
        list.onClick = { index, _ in clicked.append(index) }
        let plus = CGPoint(x: 190, y: 30)
        #expect(list.mouseDown(at: plus, event: mouse(.leftMouseDown)))
        #expect(states(list)[1]?.pressedRegion == "plus")
        #expect(list.mouseUp(at: plus, event: mouse(.leftMouseUp)))
        #expect(pressed == [1] && clicked.isEmpty && list.selection.isEmpty)
        #expect(states(list)[1]?.pressedRegion == nil)
        // Dragged out of it before it comes up: no press, and no row dragged or chosen.
        _ = list.mouseDown(at: plus, event: mouse(.leftMouseDown))
        #expect(list.mouseDragged(at: CGPoint(x: 100, y: 30), event: mouse(.leftMouseDragged)))
        #expect(states(list)[1]?.pressedRegion == nil)
        _ = list.mouseUp(at: CGPoint(x: 100, y: 30), event: mouse(.leftMouseUp))
        #expect(pressed == [1] && clicked.isEmpty && list.selection.isEmpty)
        // A region without a press is the row's.
        _ = list.mouseDown(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseDown))
        _ = list.mouseUp(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseUp))
        #expect(clicked == [1] && list.selection == [1])
    }

    @Test func theRegionUnderThePointerIsPaintedHoveredAndGivesItsTooltip() throws {
        let list = list()
        list.toolTip = { index, _ in "row \(index)" }
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        view.root = list
        view.layout()
        list.hover(at: CGPoint(x: 190, y: 30))
        #expect(states(list)[1]?.hoveredRegion == "plus" && states(list)[1]?.hovered == true)
        #expect(states(list)[2]?.hoveredRegion == nil)
        #expect(view.toolTip == "New")
        list.hover(at: CGPoint(x: 100, y: 30)) // the row, in no region: the list's tooltip
        #expect(states(list)[1]?.hoveredRegion == nil && view.toolTip == "row 1")
        list.hover(at: CGPoint(x: 190, y: 30))
        list.scroll(to: 20) // row 2 under the pointer now
        #expect(states(list)[2]?.hoveredRegion == "plus" && states(list)[1]?.hoveredRegion == nil)
    }

    @Test func voiceOverReadsEachRegionWithALabelAfterItsRowAndPressesIt() {
        var pressed: [Int] = []
        let list = list { pressed.append($0) }
        list.accessibilityLabel = { "row \($0)" }
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let elements = list.accessibilityElements(in: view).compactMap { $0 as? NSAccessibilityElement }
        #expect(elements.prefix(4).compactMap { $0.accessibilityLabel() } == ["row 0", "New Tab", "row 1", "New Tab"])
        #expect(elements[1].accessibilityRole() == .button)
        #expect(elements[3].accessibilityFrameInParentSpace() == CGRect(x: 180, y: 20, width: 20, height: 20)) // row 1's right end
        #expect(elements[3].accessibilityPerformPress())
        #expect(pressed == [1] && list.selection.isEmpty)
    }

    @Test func aRowsValueActionsRoleAndSelectedStateAreVoiceOvers() {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 3
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        var renamed: [Int] = []
        list.accessibilityLabel = { "row \($0)" }
        list.accessibilityValue = { $0 == 1 ? "Expanded" : nil }
        list.accessibilityRole = { $0 == 0 ? .staticText : .button }
        list.accessibilityActions = { index in [(name: "Rename", run: { renamed.append(index) })] }
        list.select([2]) // the host's selection, in a list that does not select
        let elements = list.accessibilityElements(in: NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)))
            .compactMap { $0 as? NSAccessibilityElement }
        #expect(elements.map { $0.accessibilityRole() } == [.staticText, .button, .button])
        #expect(elements[1].accessibilityValue() as? String == "Expanded" && elements[0].accessibilityValue() == nil)
        #expect(elements[2].isAccessibilitySelected() && !elements[1].isAccessibilitySelected())
        let action = elements[1].accessibilityCustomActions()?.first
        #expect(action?.name == "Rename")
        #expect(action?.handler?() == true)
        #expect(renamed == [1])
    }
}

@MainActor
struct DropTests {
    @Test func aDragIsToldToTheListWithTheRowUnderIt() {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 3
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        var told: [(DropPhase, Int?)] = []
        list.onDrop = { phase, _, row, _ in
            told.append((phase, row))
            return row == nil ? [] : .copy
        }
        let info = Dragging(at: .zero)
        #expect(list.drop(.entered, info, at: CGPoint(x: 10, y: 30)) == .copy)
        #expect(list.drop(.updated, info, at: CGPoint(x: 10, y: 80)) == []) // past the rows
        #expect(list.drop(.exited, info, at: CGPoint(x: 10, y: 30)) == [])
        #expect(told.map(\.0) == [.entered, .updated, .exited] && told.map(\.1) == [1, nil, nil])
    }

    @Test func theCanvasTellsTheElementUnderTheDragAndTheOneItLeft() throws {
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let left = ListElement(), right = ListElement()
        var told: [(String, DropPhase, Int?)] = []
        for (name, list) in [("left", left), ("right", right)] {
            list.rowHeight = 20
            list.rowCount = 5
            list.onDrop = { phase, _, row, _ in
                told.append((name, phase, row))
                return .copy
            }
        }
        view.root = Element(children: [left, right])
        view.layout()
        left.place(in: CGRect(x: 0, y: 0, width: 100, height: 100))
        right.place(in: CGRect(x: 100, y: 0, width: 100, height: 100))
        func at(_ x: CGFloat, _ y: CGFloat) -> Dragging { Dragging(at: view.convert(CGPoint(x: x, y: y), to: nil)) }
        #expect(view.draggingEntered(at(10, 30)) == .copy)
        _ = view.draggingUpdated(at(150, 50))
        view.draggingExited(at(150, 50))
        view.draggingEnded(at(150, 50)) // gone already: not told again
        #expect(told.map(\.0) == ["left", "left", "right", "right"])
        #expect(told.map(\.1) == [.entered, .exited, .entered, .exited])
        #expect(told.map(\.2) == [1, nil, 2, nil])
        told = []
        _ = view.draggingEntered(at(150, 10))
        #expect(view.performDragOperation(at(150, 10)))
        view.draggingEnded(at(150, 10)) // ended after the drop: told it is gone
        #expect(told.map(\.1) == [.entered, .performed, .exited] && told.allSatisfy { $0.0 == "right" })
        #expect(!view.wantsPeriodicDraggingUpdates())
    }
}
