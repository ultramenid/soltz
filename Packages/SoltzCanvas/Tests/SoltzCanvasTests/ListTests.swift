// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import SoltzCanvas
import Testing

/// A scroll event as the system makes one: points from a trackpad (precise, with its phases) or lines from a wheel.
private func scrollEvent(_ dy: Int32, precise: Bool = true, phase: Int64 = 0, momentum: Int64 = 0) -> NSEvent {
    let event = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0)!
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
    event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
    return NSEvent(cgEvent: event)!
}

private func click(_ count: Int = 1, flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                       eventNumber: 0, clickCount: count, pressure: 0)!
}

@MainActor
struct ListTests {
    /// A list of `rows` rows of 20 points in a frame 100 points tall: five rows in view.
    func list(rows: Int = 100) -> ListElement {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = rows
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        return list
    }

    func painted(_ list: ListElement) -> [Int] {
        var rows: [Int] = []
        list.paintRow = { index, _, _, _, _ in rows.append(index) }
        var scene = Scene(size: CGSize(width: 200, height: 100))
        list.paint(&scene, PaintContext(cache: CanvasRenderer()!.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua)!))
        return rows
    }

    @Test func onlyTheRowsInViewArePainted() {
        let list = list(rows: 100_000)
        #expect(painted(list) == [0, 1, 2, 3, 4])
        list.scroll(to: 30) // half of row 1 is above the top: rows 1 to 6 show
        #expect(painted(list) == [1, 2, 3, 4, 5, 6])
        #expect(list.rect(ofRow: 1).minY == -10)
    }

    @Test func itScrollsNoFurtherThanItsEnds() {
        let list = list(rows: 10) // 200 points of rows in 100: 100 to scroll
        list.scroll(to: -50)
        #expect(list.offset == 0)
        list.scroll(to: 500)
        #expect(list.offset == 100 && list.maxOffset == 100)
        list.rowCount = 3 // shorter than its frame: nothing to scroll
        #expect(list.offset == 0 && list.maxOffset == 0)
    }

    @Test func aTrackpadScrollsByItsPointsAndAWheelByRows() {
        let list = list()
        let up = scrollEvent(-25, phase: 2) // fingers moving up: the content goes up, the offset down the list
        #expect(up.hasPreciseScrollingDeltas)
        #expect(list.scroll(at: CGPoint(x: 10, y: 10), event: up))
        #expect(list.offset == -up.scrollingDeltaY)
        let before = list.offset
        let wheel = scrollEvent(-1, precise: false)
        #expect(!wheel.hasPreciseScrollingDeltas)
        _ = list.scroll(at: CGPoint(x: 10, y: 10), event: wheel)
        #expect(list.offset == before - wheel.scrollingDeltaY * 20)
    }

    @Test func aScrollOutsideTheListIsNotTaken() {
        let list = list()
        #expect(!list.scroll(at: CGPoint(x: 10, y: 150), event: scrollEvent(-10, phase: 2)))
        #expect(list.offset == 0)
    }

    @Test func pastAnEndTheFingersPullWithResistanceAndAWheelStops() {
        let list = list()
        let down = scrollEvent(30, phase: 2) // at the top already, pulled further down
        _ = list.scroll(at: CGPoint(x: 10, y: 10), event: down)
        #expect(list.offset < 0 && list.offset == -down.scrollingDeltaY / 3)
        let other = self.list()
        _ = other.scroll(at: CGPoint(x: 10, y: 10), event: scrollEvent(3, precise: false))
        #expect(other.offset == 0)
    }

    @Test func momentumThatReachesAnEndStopsThere() {
        let list = list(rows: 10)
        list.scroll(to: 100)
        _ = list.scroll(at: CGPoint(x: 10, y: 10), event: scrollEvent(-40, momentum: 2)) // past the bottom: held near it
        #expect(list.offset > 100 && list.offset <= 100 + 100 / 8)
        let held = list.offset
        _ = list.scroll(at: CGPoint(x: 10, y: 10), event: scrollEvent(-40, momentum: 2))
        #expect(list.offset == held) // past the end, momentum moves it no further
    }

    @Test func liftedPastAnEndWithNoCanvasItIsBackAtTheEnd() {
        let list = list()
        _ = list.scroll(at: CGPoint(x: 10, y: 10), event: scrollEvent(30, phase: 2))
        _ = list.scroll(at: CGPoint(x: 10, y: 10), event: scrollEvent(0, phase: 4)) // the fingers lift
        #expect(list.offset == 0)
    }

    @Test func aClickIsTheRowItWentDownAndCameUpIn() {
        let list = list()
        var clicked: [(Int, Int)] = []
        list.onClick = { clicked.append(($0, $1.clickCount)) }
        list.scroll(to: 20)
        #expect(list.mouseDown(at: CGPoint(x: 10, y: 5), event: click()))
        #expect(list.mouseUp(at: CGPoint(x: 10, y: 15), event: click(2)))
        #expect(clicked.count == 1 && clicked[0] == (1, 2)) // row 1, scrolled to the top; its second click
        _ = list.mouseDown(at: CGPoint(x: 10, y: 5), event: click())
        #expect(!list.mouseUp(at: CGPoint(x: 10, y: 45), event: click())) // came up in another row: no click
        #expect(clicked.count == 1)
    }

    @Test func theHoveredRowFollowsAScrollUnderAPointerStandingStill() {
        let list = list()
        list.hover(at: CGPoint(x: 10, y: 30))
        #expect(list.hovered == 1)
        list.scroll(to: 40)
        #expect(list.hovered == 3)
        list.hover(at: nil)
        #expect(list.hovered == nil)
    }

    @Test func revealScrollsAsLittleAsBringsTheRowIn() {
        let list = list()
        list.reveal(2)
        #expect(list.offset == 0) // in view already
        list.reveal(10) // its bottom at the frame's bottom
        #expect(list.offset == 120)
        list.reveal(4) // its top at the frame's top
        #expect(list.offset == 80)
    }

    @Test func insetsAreRoomAboveTheFirstRowAndBelowTheLast() {
        let list = list(rows: 10)
        list.insets = (4, 4)
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(list.rect(ofRow: 0).minY == 4)
        #expect(list.maxOffset == 108)
        #expect(list.row(at: CGPoint(x: 1, y: 2)) == nil)
        #expect(list.row(at: CGPoint(x: 1, y: 5)) == 0)
    }

    @Test func voiceOverReadsTheRowsInView() {
        let list = list()
        list.accessibilityLabel = { "row \($0)" }
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        let elements = list.accessibilityElements(in: view).compactMap { $0 as? NSAccessibilityElement }
        #expect(elements.compactMap { $0.accessibilityLabel() } == ["row 0", "row 1", "row 2", "row 3", "row 4"])
    }
}

@MainActor
struct CanvasViewTests {
    @Test func aSymbolIsDrawnAtItsCentreInItsColour() throws {
        let renderer = try #require(CanvasRenderer())
        var scene = Scene(size: CGSize(width: 40, height: 40))
        scene.symbol("circle.fill", center: CGPoint(x: 20, y: 20), size: 16, color: CanvasColor(r: 1, g: 1, b: 1), cache: renderer.glyphs, scale: 2)
        #expect(scene.count == 1)
        let image = try #require(renderer.image(scene, size: CGSize(width: 40, height: 40), scale: 2))
        let data = image.dataProvider!.data! as Data
        #expect(data[40 * image.bytesPerRow + 40 * 4 + 3] > 0) // its middle is covered
        #expect(data[2 * image.bytesPerRow + 2 * 4 + 3] == 0) // a corner is not
        var unknown = Scene(size: CGSize(width: 40, height: 40))
        unknown.symbol("no.such.symbol.anywhere", center: .zero, size: 16, color: .clear, cache: renderer.glyphs, scale: 2)
        #expect(unknown.isEmpty)
    }

    @Test func theCanvasPaintsItsRootIntoItsBounds() throws {
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 3
        list.paintRow = { _, rect, _, scene, _ in scene.shape(rect.insetBy(dx: 2, dy: 2), radius: 4, fill: CanvasColor(r: 1, g: 0, b: 0)) }
        view.root = list
        view.layout()
        #expect(list.frame == view.bounds)
        #expect(view.scene(scale: 2).count == 3)
        let image = try #require(view.image(scale: 2))
        #expect(image.width == 400 && image.height == 200)
    }
}

@MainActor
struct SidewaysRowTests {
    func event(dx: Int32 = 0, dy: Int32 = 0, phase: Int64) -> NSEvent {
        let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        return NSEvent(cgEvent: event)!
    }

    /// A row wider than the list scrolls sideways by itself under a sideways gesture over it; a gesture begun down
    /// scrolls the list; one begun sideways stays sideways; its content is painted moved and cut to its box.
    @Test func aWideRowScrollsSidewaysByItselfAndAGestureKeepsItsAxis() {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 30
        list.contentWidthOfRow = { $0 == 1 ? 500 : nil }
        var painted: [Int: CGRect] = [:]
        list.paintRow = { index, rect, _, _, _ in painted[index] = rect }
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        let wide = CGPoint(x: 100, y: 30), plain = CGPoint(x: 100, y: 10)
        _ = list.scroll(at: wide, event: event(dx: -50, phase: 1))
        _ = list.scroll(at: wide, event: event(dx: -40, phase: 2))
        #expect(list.sidewaysOffset(ofRow: 1) == 90 && list.offset == 0)
        _ = list.scroll(at: wide, event: event(dy: -30, phase: 2)) // mostly down, inside the sideways gesture: still its
        #expect(list.offset == 0)
        #expect(list.contentRect(ofRow: 1) == CGRect(x: -90, y: 20, width: 500, height: 20) && list.contentRect(ofRow: 0) == list.rect(ofRow: 0))
        var scene = Scene(size: CGSize(width: 200, height: 100))
        list.paint(&scene, PaintContext(cache: CanvasRenderer()!.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua)!))
        #expect(painted[1] == CGRect(x: -90, y: 20, width: 500, height: 20) && painted[0]?.width == 200)
        _ = list.scroll(at: wide, event: event(dy: -30, phase: 1)) // a new gesture, begun down: the list's
        #expect(list.offset == 30 && list.sidewaysOffset(ofRow: 1) == 90)
        _ = list.scroll(at: plain, event: event(dx: -50, phase: 1)) // sideways over a row that fits: not a row's
        #expect(list.sidewaysOffset(ofRow: 0) == 0)
    }
}

@MainActor
struct CenteringTests {
    /// Rows of their own heights (a Find view's: a header, lines, one that wraps), the picked one centred as a scroll
    /// view's `scrollTo` puts it: fully in view and as near the middle as the ends let it, whether asked before the list
    /// is placed (as the Find view asks it while it is made) or after.
    @Test(arguments: [false, true])
    func thePickedRowIsInViewAndCentredAsTheEndsLetIt(beforePlaced: Bool) {
        let list = ListElement()
        list.heightOfRow = { $0 == 0 ? 30 : $0 == 3 ? 54 : 18 }
        list.rowCount = 120
        list.overscan = 300
        let area = CGRect(x: 0, y: 0, width: 600, height: 540)
        if !beforePlaced { list.place(in: area) }
        list.scroll(toCenter: 7) // near the top: the ends keep it where it is
        if beforePlaced { list.place(in: area) }
        #expect(list.offset == 0)
        #expect(list.frame.contains(list.rect(ofRow: 7)))
        list.scroll(toCenter: 60) // in the middle of the rows: in the middle of the list
        #expect(abs(list.rect(ofRow: 60).midY - list.frame.midY) < 0.5)
    }
}
