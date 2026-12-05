// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import SoltzCanvas
import Testing
import simd

@MainActor
struct FrameTests {
    /// A canvas in a window off screen, a root that paints a square.
    func canvas() throws -> (CanvasView, NSWindow) {
        let window = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: 100, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.contentView = container
        let view = try #require(CanvasView())
        view.frame = container.bounds
        container.addSubview(view)
        let element = RegionsElement()
        element.paint = { rect, _, scene, _ in scene.shape(rect.insetBy(dx: 10, dy: 10), fill: CanvasColor(r: 1, g: 0, b: 0)) }
        view.root = element
        window.orderFrontRegardless() // off every display: never seen, but its drawables are shown and given back
        return (view, window)
    }

    /// The main run loop turned, and the main queue let go of, until the frames owed are drawn: a frame put off waits
    /// on the main queue, which runs only while the test is suspended.
    func turn() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }

    func settle() async throws {
        for _ in 0..<12 {
            turn()
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @Test func aCanvasInAHiddenViewDrawsNothingAndDrawsOnceShownAgain() async throws {
        let (view, window) = try canvas()
        try await settle()
        let drawn = view.framesDrawn
        #expect(drawn > 0)
        view.superview?.isHidden = true
        view.setNeedsFrame()
        try await settle()
        #expect(view.framesDrawn == drawn)
        view.superview?.isHidden = false
        try await settle()
        #expect(view.framesDrawn == drawn + 1)
        window.orderOut(nil)
    }

    @Test func aCanvasNotShownDrawsNothingAndDrawsOnceShownIfAskedMeanwhile() async throws {
        let (view, window) = try canvas()
        try await settle()
        let drawn = view.framesDrawn
        view.isShown = false
        view.setNeedsFrame()
        try await settle()
        #expect(view.framesDrawn == drawn)
        view.isShown = true
        try await settle()
        #expect(view.framesDrawn == drawn + 1)
        view.isShown = false
        view.isShown = true // nothing asked meanwhile: nothing drawn
        try await settle()
        #expect(view.framesDrawn == drawn + 1)
        window.orderOut(nil)
    }

    @Test func aFrameWithinAPauseOfTheLastWaitsForItsTurn() async throws {
        let (view, window) = try canvas()
        try await settle()
        let drawn = view.framesDrawn
        view.setNeedsFrame() // after a pause: at once
        turn()
        #expect(view.framesDrawn == drawn + 1)
        view.setNeedsFrame() // within a 40th of it: at the pacing link's next refresh (here the rescue's: a window off screen has a link that never ticks)
        turn()
        #expect(view.framesDrawn == drawn + 1)
        try await settle()
        #expect(view.framesDrawn == drawn + 2)
        window.orderOut(nil)
    }

    /// Presented with the transaction only where the host moves it in step with views (`displayNow`): a frame asked
    /// for (paced), or one drawn in AppKit's display pass (`inTransaction: false`), is shown as drawn, as one in a
    /// transaction committing already was never shown (the editor's text after the appearance changed).
    @Test func presentedWithTheTransactionItStillDraws() async throws {
        let (view, window) = try canvas()
        view.presentsWithTransaction = true
        try await settle()
        var drawn = view.framesDrawn
        view.setNeedsFrame()
        try await settle()
        #expect(view.framesDrawn == drawn + 1 && view.metalLayer?.presentsWithTransaction == false) // its own: as drawn
        try await settle()
        drawn = view.framesDrawn
        #expect(view.displayNow() && view.metalLayer?.presentsWithTransaction == true) // moved with views: in the transaction
        try await settle()
        #expect(view.displayNow(inTransaction: false) && view.metalLayer?.presentsWithTransaction == false)
        #expect(view.framesDrawn == drawn + 2)
        window.orderOut(nil)
    }

    @Test func outOfSightItLetsGoOfItsPictureAndDrawsItWholeOnceSeen() async throws {
        CanvasView.restAfter = 0.05
        defer { CanvasView.restAfter = 1 }
        let (view, window) = try canvas()
        try await settle()
        let first = try #require(view.metalLayer), picture = view.image()
        let drawn = view.framesDrawn
        // Not shown for longer than the wait: its surface, and the layer's buffers, are gone.
        view.isShown = false
        try await settle()
        #expect(view.metalLayer == nil && view.framesDrawn == drawn)
        view.isShown = true // seen again: a new layer, drawn whole at once
        try await settle()
        let second = try #require(view.metalLayer)
        #expect(second !== first && view.framesDrawn == drawn + 1)
        #expect(second.drawableSize == first.drawableSize && second.presentsWithTransaction == first.presentsWithTransaction)
        let again = view.image()
        #expect(picture != nil && again.map { ($0.dataProvider!.data! as Data) } == picture.map { ($0.dataProvider!.data! as Data) })
        // Hidden in a view it is in: the same.
        view.superview?.isHidden = true
        try await settle()
        #expect(view.metalLayer == nil)
        view.superview?.isHidden = false
        try await settle()
        #expect(view.metalLayer != nil && view.framesDrawn == drawn + 2)
        // Back within the wait: kept.
        let kept = try #require(view.metalLayer)
        view.isShown = false
        view.isShown = true
        try await settle()
        #expect(view.metalLayer === kept)
        // Its surface is at the bottom, under the fields, and never under the pointer.
        #expect(view.subviews.first is CanvasSurface && view.hitTest(CGPoint(x: 50, y: 50)) === view)
        window.orderOut(nil)
    }

    /// Asks `view` for a frame as the run loop is about to sleep, where AppKit's display pass asks (Core Animation's
    /// commit is an observer of that moment), and turns the loop until the frame is painted: how long that took. (Its
    /// drawable may then keep it waiting: an offscreen window gives them back slowly.)
    func askAsTheLoopSleeps(_ view: CanvasView, _ bar: RegionsElement) -> TimeInterval {
        final class Times: @unchecked Sendable { var asked: Date?, painted: Date? }
        let times = Times()
        bar.paint = { _, _, _, _ in if times.asked != nil, times.painted == nil { times.painted = Date() } }
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
            guard times.asked == nil else { return }
            times.asked = Date()
            MainActor.assumeIsolated { view.setNeedsFrame() }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        let start = Date()
        while times.painted == nil, Date().timeIntervalSince(start) < 1.5 {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 1.5))
        }
        return (times.painted ?? Date()).timeIntervalSince(times.asked ?? start)
    }

    @Test func aFrameAskedForAsTheLoopGoesToSleepIsDrawnWithoutAnotherEvent() async throws {
        let (view, window) = try canvas()
        try await settle()
        let bar = try #require(view.root as? RegionsElement)
        let took = askAsTheLoopSleeps(view, bar)
        // Painted at once. (Here the loop was woken within 20 ms without the canvas's wake-up too: this guards the
        // behaviour, it does not prove the wake-up needed.)
        #expect(took < 0.02, "\(took)")
        window.orderOut(nil)
    }

    @Test func aHostWaitsForAFrameToLandWithoutATimer() async throws {
        let (view, window) = try canvas()
        try await settle()
        var ran = 0
        view.whenFrameLands { ran += 1 } // none in flight: at once
        #expect(ran == 1)
        view.displayNow()
        view.displayNow() // two in flight
        view.whenFrameLands { ran += 1 }
        #expect(ran == 1)
        try await settle()
        #expect(ran == 2) // once, as the first landed
        window.orderOut(nil)
    }

    @Test func atRestItDrawsNothingAndNoLinkRuns() async throws {
        let (view, window) = try canvas()
        try await settle()
        view.setNeedsFrame() // a frame owed, drawn
        try await settle()
        let drawn = view.framesDrawn
        #expect(!view.linkRuns)
        for _ in 0..<5 { try await settle() } // many passes of the run loop, nothing asked
        #expect(view.framesDrawn == drawn && !view.linkRuns)
        window.orderOut(nil)
    }

    /// A canvas made 0 tall and then its size again keeps its surface its size: AppKit's autoresizing shares a change out
    /// in proportion to the size before, and left a surface 0 for good (the editor's text, blank on screen).
    @Test func itsSurfaceIsItsSizeAfterItWasNone() async throws {
        let (view, window) = try canvas()
        try await settle()
        view.frame.size = .zero
        view.frame.size = CGSize(width: 100, height: 100)
        view.displayNow()
        #expect(view.subviews.first?.frame == CGRect(x: 0, y: 0, width: 100, height: 100))
        window.orderOut(nil)
    }

    @Test func displayNowDrawsInThisPass() async throws {
        let (view, window) = try canvas()
        try await settle()
        let drawn = view.framesDrawn
        #expect(view.displayNow()) // drawn
        #expect(view.framesDrawn == drawn + 1) // at once, not on the run loop's next pass
        view.displayNow()
        #expect(!view.displayNow() && view.framesDrawn == drawn + 2) // two in flight: not drawn, owed
        view.isShown = false
        #expect(!view.displayNow())
        window.orderOut(nil)
    }

    @Test func aPressOnACanvasNeverMovesTheWindowAndAFieldHasItsPlaceholder() throws {
        let view = try #require(CanvasView())
        #expect(!view.mouseDownCanMoveWindow)
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 40)
        view.edit("", in: CGRect(x: 0, y: 0, width: 200, height: 20), font: .systemFont(ofSize: 13), placeholder: "Name") { _ in }
        #expect((view.subviews.first as? NSTextField)?.placeholderString == "Name")
        view.endEditing(commit: false)
    }
}

private func scrollEvent(dx: Int32 = 0, dy: Int32 = 0, precise: Bool = true, phase: Int64 = 0) -> NSEvent {
    let event = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0)!
    event.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
    event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
    return NSEvent(cgEvent: event)!
}

private func mouse(_ type: NSEvent.EventType) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                       eventNumber: 0, clickCount: 1, pressure: 1)!
}

private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int, a: Int) {
    let data = image.dataProvider!.data! as Data
    let at = y * image.bytesPerRow + x * 4
    return (Int(data[at + 2]), Int(data[at + 1]), Int(data[at]), Int(data[at + 3]))
}

@MainActor
struct MotionTests {
    @Test func aSpringIsCriticallyDampedAndKeepsItsSpeedWhenRetargeted() throws {
        let canvas = try #require(CanvasView())
        let spring = Spring<CGFloat>(0, response: 2 * .pi * 0.07) // a time constant of 0.07 s, as a list springs back
        spring.move(to: 100, in: canvas)
        #expect(spring.isMoving && spring.value == 0)
        spring.step(at: spring.began + 0.07)
        #expect(abs(spring.value - (100 - 100 * 2 * exp(-1))) < 1e-6) // target − distance·(1 + t/τ)·e^(−t/τ)
        spring.move(to: 200, in: canvas) // where it is now, at the time it is now
        let (value, velocity) = (spring.value, spring.velocity)
        spring.step(at: spring.began) // the new motion begins there, as fast: no jump
        #expect(abs(spring.value - value) < 1e-9 && simd_reduce_max(simd_abs(spring.velocity - velocity)) < 1e-9)
        #expect(spring.target == 200 && velocity.x > 0)
    }

    @Test func withoutAResponseOrACanvasASpringIsThereAtOnce() {
        var told: [CGRect] = []
        let spring = Spring<CGRect>(.zero, response: nil)
        spring.onChange = { told.append($0) }
        let target = CGRect(x: 10, y: 20, width: 30, height: 40)
        spring.move(to: target, in: CanvasView())
        #expect(spring.value == target && !spring.isMoving && told == [target])
        let other = Spring<CGFloat>(0)
        other.move(to: 5, in: nil)
        #expect(other.value == 5)
    }

    @Test func aStripScrollsSidewaysAndLeavesAScrollDownToWhatIsUnderIt() {
        let motion = ScrollMotion(axis: .horizontal)
        #expect(motion.scroll(scrollEvent(dx: -30, phase: 2), maxOffset: 200, length: 100, line: 16, canvas: nil))
        #expect(motion.offset == 30)
        #expect(!motion.scroll(scrollEvent(dx: -2, dy: -20, phase: 2), maxOffset: 200, length: 100, line: 16, canvas: nil))
        #expect(motion.offset == 30)
        let wheel = scrollEvent(dy: -1, precise: false) // a wheel turns it as it would a list
        #expect(motion.scroll(wheel, maxOffset: 200, length: 100, line: 16, canvas: nil))
        #expect(motion.offset == 30 - wheel.scrollingDeltaY * 16)
    }

    @Test func contentThatFitsIsNotPulledWhenItDoesNotBounce() {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 3
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.bouncesWhenContentFits = false
        #expect(!list.scroll(at: CGPoint(x: 10, y: 10), event: scrollEvent(dy: 30, phase: 2)))
        #expect(list.offset == 0)
        list.bouncesWhenContentFits = true
        #expect(list.scroll(at: CGPoint(x: 10, y: 10), event: scrollEvent(dy: 30, phase: 2)))
        #expect(list.offset < 0)
    }

    @Test func aWheelStepsRowsOfTheirOwnHeightsByRowHeight() {
        let list = ListElement()
        list.rowHeight = 16
        list.rowCount = 50
        list.heightOfRow = { _ in 40 }
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        let wheel = scrollEvent(dy: -1, precise: false)
        _ = list.scroll(at: CGPoint(x: 10, y: 10), event: wheel)
        #expect(list.offset == -wheel.scrollingDeltaY * 16)
    }
}

@MainActor
struct PaintTests {
    let renderer = CanvasRenderer()!

    @Test func aFadedClipFadesItsContentToItsEdges() throws {
        var scene = Scene(size: CGSize(width: 100, height: 10))
        scene.pushClip(CGRect(x: 0, y: 0, width: 100, height: 10), fade: (leading: 20, trailing: 40))
        scene.pushClip(CGRect(x: 0, y: 0, width: 100, height: 10)) // inside it: faded as it is
        scene.shape(CGRect(x: 0, y: 0, width: 100, height: 10), fill: CanvasColor(r: 1, g: 0, b: 0))
        scene.popClip()
        scene.popClip()
        scene.shape(CGRect(x: 0, y: 0, width: 2, height: 2), fill: CanvasColor(r: 0, g: 0, b: 1)) // after: not faded
        let image = try #require(renderer.image(scene, size: CGSize(width: 100, height: 10), scale: 1))
        #expect(abs(pixel(image, 10, 5).a - 134) <= 2) // half way in: 10.5 of 20
        #expect(pixel(image, 0, 5).a < 10)
        #expect(pixel(image, 50, 5).a == 255)
        #expect(abs(pixel(image, 80, 5).a - 124) <= 2) // 19.5 of 40 from the right edge
        #expect(pixel(image, 99, 5).a < 10)
        #expect(pixel(image, 0, 0) == (0, 0, 255, 255))
    }

    @Test func aTemplateImageIsDrawnAsItsShapeInItsTint() throws {
        func make() -> NSImage? {
            let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: 5, height: 10)).fill() // its left half
                return true
            }
            image.isTemplate = true
            return image
        }
        var scene = Scene(size: CGSize(width: 10, height: 10))
        scene.image("half", in: CGRect(x: 0, y: 0, width: 10, height: 10), tint: CanvasColor(r: 0, g: 1, b: 0), cache: renderer.glyphs,
                    scale: 1, make: make)
        #expect(scene.instances[0].params.z == Instance.Kind.mask.rawValue)
        let image = try #require(renderer.image(scene, size: CGSize(width: 10, height: 10), scale: 1))
        #expect(pixel(image, 2, 5) == (0, 255, 0, 255))
        #expect(pixel(image, 8, 5).a == 0)
    }
}

@MainActor
struct RegionsElementTests {
    /// A bar 200 by 30 with a close button at its right end.
    func bar(closed: @escaping () -> Void = {}) -> RegionsElement {
        let bar = RegionsElement()
        bar.regions = {
            [RowRegion(id: "close", rect: CGRect(x: 170, y: 0, width: 30, height: 30), toolTip: "Close", accessibilityLabel: "Close",
                       press: { _ in closed() }, menu: { let menu = NSMenu(); menu.addItem(withTitle: "Close Others", action: nil, keyEquivalent: ""); return menu })]
        }
        bar.place(in: CGRect(x: 0, y: 0, width: 200, height: 30))
        return bar
    }

    func state(_ bar: RegionsElement) -> RowState? {
        var state: RowState?
        bar.paint = { _, painted, _, _ in state = painted }
        var scene = Scene(size: CGSize(width: 200, height: 30))
        bar.paint(&scene, PaintContext(cache: CanvasRenderer()!.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua)!))
        return state
    }

    @Test func aRegionIsPressedHoveredAndHasItsTooltipAndMenu() throws {
        var closes = 0, clicks = 0
        let bar = bar { closes += 1 }
        bar.onClick = { _, _ in clicks += 1 }
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 30)
        view.root = bar
        view.layout()
        bar.hover(at: CGPoint(x: 180, y: 10))
        #expect(state(bar)?.hoveredRegion == "close" && state(bar)?.hovered == true && view.toolTip == "Close")
        #expect(bar.mouseDown(at: CGPoint(x: 180, y: 10), event: mouse(.leftMouseDown)))
        #expect(state(bar)?.pressedRegion == "close")
        #expect(bar.mouseUp(at: CGPoint(x: 180, y: 10), event: mouse(.leftMouseUp)))
        #expect(closes == 1 && clicks == 0)
        _ = bar.mouseDown(at: CGPoint(x: 50, y: 10), event: mouse(.leftMouseDown))
        _ = bar.mouseUp(at: CGPoint(x: 50, y: 10), event: mouse(.leftMouseUp))
        #expect(closes == 1 && clicks == 1)
        bar.hover(at: CGPoint(x: 50, y: 10))
        #expect(state(bar)?.hoveredRegion == nil && view.toolTip == nil)
        #expect(bar.menu(at: CGPoint(x: 180, y: 10), event: mouse(.rightMouseDown))?.items.first?.title == "Close Others")
        #expect(bar.menu(at: CGPoint(x: 50, y: 10), event: mouse(.rightMouseDown)) == nil)
    }

    @Test func whatLiesOutsideTheRegionsDragsAfterThreePoints() {
        let bar = bar()
        var asked: [CGPoint] = []
        bar.drag = { asked.append($0); return nil }
        _ = bar.mouseDown(at: CGPoint(x: 50, y: 10), event: mouse(.leftMouseDown))
        _ = bar.mouseDragged(at: CGPoint(x: 52, y: 10), event: mouse(.leftMouseDragged))
        #expect(asked.isEmpty)
        _ = bar.mouseDragged(at: CGPoint(x: 54, y: 10), event: mouse(.leftMouseDragged))
        #expect(asked == [CGPoint(x: 50, y: 10)])
        _ = bar.mouseUp(at: CGPoint(x: 54, y: 10), event: mouse(.leftMouseUp))
        _ = bar.mouseDown(at: CGPoint(x: 180, y: 10), event: mouse(.leftMouseDown)) // a region's press: never a drag
        _ = bar.mouseDragged(at: CGPoint(x: 100, y: 10), event: mouse(.leftMouseDragged))
        #expect(asked.count == 1)
    }

    @Test func voiceOverReadsAndPressesTheRegionsAndShowsTheirMenus() {
        var closes = 0
        let bar = bar { closes += 1 }
        let elements = bar.accessibilityElements(in: NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 30)))
            .compactMap { $0 as? CanvasAccessibilityElement }
        #expect(elements.map { $0.accessibilityLabel() } == ["Close"])
        #expect(elements[0].accessibilityPerformPress() && closes == 1)
        #expect(elements[0].isAccessibilitySelectorAllowed(#selector(NSAccessibilityElement.accessibilityPerformShowMenu)))
    }
}

@MainActor
struct ListAdditionsTests {
    @Test func aNewWidthMeasuresTheRowsAgainKeepingTheRowAtTheTop() {
        var width: CGFloat = 200, asked = 0
        let list = ListElement()
        list.rowCount = 100
        list.heightOfRow = { _ in asked += 1; return 4000 / width } // text that wraps: narrower is taller
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.scroll(to: 210) // rows of 20: row 10, 10 into it
        #expect(asked == 100)
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 120)) // taller, as wide: not measured again
        #expect(asked == 100)
        width = 100
        list.place(in: CGRect(x: 0, y: 0, width: 100, height: 120))
        #expect(asked == 200)
        #expect(list.rect(ofRow: 10).minY == -10 && list.rect(ofRow: 10).height == 40)
    }

    @Test func theHostIsToldOfTheOffsetTheAnchorGaveBeforeTheFrameIsPainted() throws {
        var heights = [CGFloat](repeating: 20, count: 100)
        let list = ListElement()
        list.rowCount = 100
        list.heightOfRow = { heights[$0] }
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        view.root = list
        view.layout()
        var offsets: [CGFloat] = []
        list.onScroll = { offsets.append($0) }
        list.scroll(to: 210)
        list.reveal(0)
        list.scroll(toCenter: 50)
        #expect(offsets == [210, 0, 960])
        heights[0] = 120
        list.invalidateHeights()
        #expect(view.needsLayout)
        _ = view.scene(scale: 2) // what a frame does first: its layout
        view.layoutSubtreeIfNeeded()
        #expect(offsets.last == 1060)
    }

    @Test func aRowsRegionsAreVoiceOversThoughTheRowIsNotAndItsMenuIsShownFromIt() {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 2
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.regions = { _, rect in [RowRegion(id: "plus", rect: CGRect(x: rect.maxX - 20, y: rect.minY, width: 20, height: 20),
                                               accessibilityLabel: "New", menu: { let menu = NSMenu(); menu.addItem(withTitle: "Terminal", action: nil, keyEquivalent: ""); return menu })] }
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(list.accessibilityElements(in: view).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() } == ["New", "New"])
        #expect(list.menu(at: CGPoint(x: 190, y: 30), event: mouse(.rightMouseDown))?.items.first?.title == "Terminal")
        list.accessibilityLabel = { "row \($0)" }
        list.accessibilitySelected = { $0 == 1 }
        let rows = list.accessibilityElements(in: view).compactMap { $0 as? CanvasAccessibilityElement }.filter { $0.accessibilityLabel()?.hasPrefix("row") == true }
        #expect(rows.map { $0.isAccessibilitySelected() } == [false, true])
        #expect(rows[0].isAccessibilitySelectorAllowed(#selector(NSAccessibilityElement.accessibilityPerformShowMenu)))
    }
}

@MainActor
struct UnselectableListTests {
    /// Eight rows of 20 points that drag out but do not select.
    func list() -> ListElement {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 8
        list.dragItems = { rows in rows.map { NSString(string: "\($0)") } }
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        return list
    }

    @Test func aListThatDoesNotSelectNeverChangesItsSelection() throws {
        let list = list()
        let view = try #require(CanvasView()) // a drag is begun only in a canvas
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        view.root = list
        view.layout()
        var changes: [IndexSet] = []
        list.onSelectionChange = { changes.append($0) }
        var dragged: [IndexSet] = []
        list.dragItems = { dragged.append($0); return [] } // asked, nothing carried: no drag session begun
        _ = list.mouseDown(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseDown))
        _ = list.mouseUp(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseUp))
        _ = list.mouseDown(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseDown))
        _ = list.mouseDragged(at: CGPoint(x: 10, y: 50), event: mouse(.leftMouseDragged))
        #expect(dragged == [[1]]) // the row pressed alone
        list.select([1, 3]) // the host's: kept, and not what a drag of one of its rows carries
        _ = list.mouseDown(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseDown))
        _ = list.mouseDragged(at: CGPoint(x: 10, y: 50), event: mouse(.leftMouseDragged))
        #expect(dragged.last == [1])
        let a = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                                 characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
        _ = list.key(a)
        list.accessibilityLabel = { "row \($0)" }
        let element = list.accessibilityElements(in: NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)))
            .compactMap { $0 as? NSAccessibilityElement }[0]
        _ = element.accessibilityPerformPress()
        #expect(changes.isEmpty && list.selection == [1, 3])
    }

    @Test func voiceOversPressIsTheHostsOwnWhenItAsks() {
        let list = list()
        var clicked: [Int] = [], pressed: [Int] = []
        list.onClick = { index, _ in clicked.append(index) }
        list.accessibilityLabel = { "row \($0)" }
        func press(_ row: Int) {
            let elements = list.accessibilityElements(in: NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)))
            _ = (elements[row] as? NSAccessibilityElement)?.accessibilityPerformPress()
        }
        press(2)
        #expect(clicked == [2]) // unasked: a click made up for it, as before
        list.onAccessibilityPress = { pressed.append($0) }
        press(4)
        #expect(pressed == [4] && clicked == [2])
    }
}

@MainActor
struct RegionPressTests {
    @Test func aMenusButtonIsPressedAsTheMouseGoesDownAndNotAgainAsItComesUp() {
        var presses = 0
        let bar = RegionsElement()
        bar.regions = { [RowRegion(id: "menu", rect: CGRect(x: 0, y: 0, width: 30, height: 30), press: { _ in presses += 1 }, pressesOnMouseDown: true)] }
        bar.place(in: CGRect(x: 0, y: 0, width: 200, height: 30))
        #expect(bar.mouseDown(at: CGPoint(x: 10, y: 10), event: mouse(.leftMouseDown)))
        #expect(presses == 1)
        _ = bar.mouseUp(at: CGPoint(x: 10, y: 10), event: mouse(.leftMouseUp))
        #expect(presses == 1)
        // In a list's row too, and the row is not clicked or selected for it.
        let list = ListElement()
        list.selectable = true
        list.rowHeight = 20
        list.rowCount = 4
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.regions = { _, rect in [RowRegion(id: "menu", rect: CGRect(x: rect.minX, y: rect.minY, width: 20, height: 20),
                                               press: { _ in presses += 1 }, pressesOnMouseDown: true)] }
        var clicks = 0
        list.onClick = { _, _ in clicks += 1 }
        _ = list.mouseDown(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseDown))
        _ = list.mouseUp(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseUp))
        #expect(presses == 2 && clicks == 0 && list.selection.isEmpty)
    }

    @Test func anUnavailableRegionTakesItsClickAndDoesNothingAndReadsDimmed() {
        var presses = 0, clicks = 0
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 4
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.onClick = { _, _ in clicks += 1 }
        list.regions = { _, rect in [RowRegion(id: "close", rect: CGRect(x: rect.maxX - 20, y: rect.minY, width: 20, height: 20),
                                               accessibilityLabel: "Close", press: { _ in presses += 1 }, enabled: false)] }
        _ = list.mouseDown(at: CGPoint(x: 190, y: 30), event: mouse(.leftMouseDown))
        _ = list.mouseUp(at: CGPoint(x: 190, y: 30), event: mouse(.leftMouseUp))
        #expect(presses == 0 && clicks == 0)
        let element = list.accessibilityElements(in: NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)))
            .compactMap { $0 as? CanvasAccessibilityElement }[0]
        #expect(!element.isAccessibilityEnabled())
        #expect(!element.accessibilityPerformPress() && presses == 0)
        #expect(!element.isAccessibilitySelectorAllowed(#selector(NSAccessibilityElement.accessibilityPerformPress)))
    }

    @Test func aPressThatScrollsTheListIsRunOnceTheRegionsAreLetGo() {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 40
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.hover(at: CGPoint(x: 10, y: 30))
        list.regions = { _, rect in [RowRegion(id: "go", rect: CGRect(x: rect.minX, y: rect.minY, width: 20, height: 20),
                                               press: { _ in list.scroll(to: 200) })] } // asks where the pointer is again
        _ = list.mouseDown(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseDown))
        _ = list.mouseUp(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseUp))
        #expect(list.offset == 200 && list.hovered == 11)
    }
}

@MainActor
struct SpringByTheClockTests {
    /// A spring moving in a canvas whose link never ticks (no window: a capture's, or a window on no display) is painted
    /// where it is by the clock, not where it began.
    @Test func aFrameShowsASpringWhereTheClockHasItNotWhereItBegan() async throws {
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let element = RegionsElement()
        let spring = Spring<CGFloat>(0, response: 0.3)
        var painted: [CGFloat] = []
        element.paint = { _, _, _, _ in painted.append(spring.value) }
        view.root = element
        spring.move(to: 100, in: view)
        try await Task.sleep(for: .milliseconds(150))
        _ = view.image()
        // Critically damped, half its period in: some 82 of the way (0 had it where it began).
        #expect(painted.last.map { $0 > 60 } == true, "\(painted)") // or there, if other tests held the main thread long
        try await Task.sleep(for: .milliseconds(600))
        _ = view.image()
        #expect(painted.last == 100 && !spring.isMoving) // there, and stopped
    }
}

@MainActor
struct SpringPrecisionTests {
    /// Steps at 120 Hz until it stops: every value, the last the target.
    func run(_ spring: Spring<CGFloat>, to target: CGFloat) throws -> [CGFloat] {
        spring.move(to: target, in: try #require(CanvasView()))
        var values: [CGFloat] = [], t = spring.began
        while spring.advance(to: t), values.count < 1000 {
            values.append(spring.value)
            t += 1.0 / 120
        }
        values.append(spring.value)
        return values
    }

    @Test func aFadeEndsSmoothlyNotWithAJumpAtThreeQuarters() throws {
        let values = try run(Spring<CGFloat>(0), to: 1) // an opacity, 0.3 s
        #expect(values.last == 1)
        // The last step, the snap to the target, is a thousandth or so of the way: not the quarter of it a threshold of
        // 0.25, meant for points, left.
        let steps = zip(values, values.dropFirst()).map { $1 - $0 }
        #expect(steps[steps.count - 1] < 0.0015)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }) // no overshoot on the way
        #expect(Double(values.count) / 120 < 0.6) // and it does end
    }

    @Test func aPointsMotionStillEndsWithinAFractionOfAPoint() throws {
        let values = try run(Spring<CGFloat>(0), to: 300)
        let steps = zip(values, values.dropFirst()).map { $1 - $0 }
        #expect(values.last == 300 && steps[steps.count - 1] < 0.45)
        let fixed = Spring<CGFloat>(0)
        fixed.precision = 5
        let quick = try run(fixed, to: 300)
        #expect(quick.count < values.count) // a coarser precision stops sooner
    }

    @Test func aRowsDragShowsTheHostsPictureForTheRowsDragged() throws {
        let list = ListElement()
        list.selectable = true
        list.rowHeight = 20
        list.rowCount = 5
        list.dragItems = { rows in rows.map { NSString(string: "\($0)") } }
        var asked: [IndexSet] = []
        list.dragImage = { asked.append($0); return NSImage(size: NSSize(width: 40, height: 16)) }
        let view = try #require(CanvasView()) // in no window: the drag itself does not begin
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        view.root = list
        view.layout()
        list.select([1, 2])
        _ = list.mouseDown(at: CGPoint(x: 10, y: 30), event: mouse(.leftMouseDown))
        _ = list.mouseDragged(at: CGPoint(x: 10, y: 40), event: mouse(.leftMouseDragged))
        #expect(asked == [[1, 2]])
    }
}

/// A click that goes down and comes up at `point`.
@MainActor
private func tap(_ element: Element, at point: CGPoint) {
    _ = element.mouseDown(at: point, event: mouse(.leftMouseDown))
    _ = element.mouseUp(at: point, event: mouse(.leftMouseUp))
}

@MainActor
struct HoverTruthTests {
    /// Rows of 20 with a Close at their right end drawn only while the row is hovered, and the row's own menu.
    func list(pressed: @escaping (Int) -> Void) -> ListElement {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 10
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.regions = { index, rect in
            [RowRegion(id: "close", rect: CGRect(x: rect.maxX - 20, y: rect.minY, width: 20, height: 20), accessibilityLabel: "Close",
                       press: { _ in pressed(index) }, menu: { let menu = NSMenu(title: "close"); return menu }, whileHovered: true)]
        }
        list.menuForRows = { _ in NSMenu(title: "row") }
        return list
    }

    @Test func aCloseDrawnOnlyOnHoverIsNotPressedByAClickThatFindsItUnseen() {
        var closed: [Int] = [], clicked: [Int] = []
        let list = list { closed.append($0) }
        list.onClick = { index, _ in clicked.append(index) }
        tap(list, at: CGPoint(x: 190, y: 30)) // no pointer seen before (the window was behind): the row's click
        #expect(closed.isEmpty && clicked == [1])
        #expect(list.hovered == 1) // the hover is the pointer's real one now
        tap(list, at: CGPoint(x: 190, y: 30)) // drawn now: pressed
        #expect(closed == [1] && clicked == [1])
        list.hover(at: nil)
        #expect(list.menu(at: CGPoint(x: 190, y: 50), event: mouse(.rightMouseDown))?.title == "row") // unseen: the row's menu
        #expect(list.menu(at: CGPoint(x: 190, y: 50), event: mouse(.rightMouseDown))?.title == "close")
        // VoiceOver, with no pointer, has it always.
        list.hover(at: nil)
        let labels = list.accessibilityElements(in: NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)))
            .compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        #expect(labels.filter { $0 == "Close" }.count == 5)
    }

    @Test func rowsThatMoveUnderAStillPointerAreHoveredAgainOnceLaidOut() throws {
        var heights = [CGFloat](repeating: 20, count: 10), told: [Int?] = []
        let list = ListElement()
        list.rowCount = 10
        list.heightOfRow = { heights[$0] }
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        view.root = list
        view.layout()
        list.hover(at: CGPoint(x: 10, y: 50)) // row 2
        list.onHover = { told.append($0) }
        #expect(list.hovered == 2)
        heights[0] = 60 // row 0 grows: row 0 is under the pointer now
        list.invalidateHeights(keeping: false)
        #expect(view.needsLayout)
        view.layoutSubtreeIfNeeded()
        #expect(list.hovered == 0 && told == [0])
    }

    @Test func aBarsRegionShownOnItsChipsHoverIsPressedOnlyWhenDrawnAndHoverFollowsALayout() {
        var closed = 0, clicks = 0
        let bar = RegionsElement()
        bar.regions = { [weak bar] in
            guard let frame = bar?.frame else { return [] }
            return [RowRegion(id: "close", rect: CGRect(x: frame.minX + 80, y: 0, width: 20, height: 20), toolTip: "Close", press: { _ in closed += 1 },
                              whileHovered: true, hoverRect: CGRect(x: frame.minX, y: 0, width: 100, height: 20))]
        }
        bar.onClick = { _, _ in clicks += 1 }
        bar.place(in: CGRect(x: 0, y: 0, width: 300, height: 20))
        bar.hover(at: CGPoint(x: 150, y: 10)) // over another chip: the close is not drawn
        tap(bar, at: CGPoint(x: 90, y: 10))
        #expect(closed == 0 && clicks == 1)
        tap(bar, at: CGPoint(x: 90, y: 10)) // its chip hovered by the first click: drawn, pressed
        #expect(closed == 1)
        bar.place(in: CGRect(x: 100, y: 0, width: 300, height: 20)) // the chip moved away from the pointer at 90
        var state: RowState?
        bar.paint = { _, painted, _, _ in state = painted }
        var scene = Scene(size: CGSize(width: 400, height: 20))
        bar.paint(&scene, PaintContext(cache: CanvasRenderer()!.glyphs, scale: 2, appearance: NSAppearance(named: .darkAqua)!))
        #expect(state?.hovered == false && state?.hoveredRegion == nil)
    }

    @Test func aHeadingIsReadAsOne() {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 2
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.accessibilityLabel = { "row \($0)" }
        list.accessibilityRole = { $0 == 0 ? CanvasAccessibilityElement.heading : .button }
        let roles = list.accessibilityElements(in: NSView()).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityRole() }
        #expect(roles.map(\.rawValue) == ["AXHeading", "AXButton"])
        let form = CanvasForm([.init(header: "Appearance", rows: [.init("Theme")])])
        form.place(in: CGRect(x: 0, y: 0, width: 300, height: 100))
        let header = form.accessibilityElements(in: NSView()).first as? NSAccessibilityElement
        #expect(header?.accessibilityRole()?.rawValue == "AXHeading" && header?.accessibilityLabel() == "Appearance")
    }

    @Test func aSpringThatSettlesIsExactlyAtItsTarget() throws {
        let spring = Spring<CGFloat>(0)
        spring.move(to: 1, in: try #require(CanvasView()))
        var t = spring.began
        while spring.advance(to: t) { t += 1.0 / 120 }
        #expect(spring.value == 1 && spring.value == spring.target && !spring.isMoving)
    }

    @Test func aCanvasNoOneSeesIsNotPressedHoveredOrReadByVoiceOver() throws {
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 5
        list.accessibilityLabel = { "row \($0)" }
        list.toolTip = { index, _ in "row \(index)" }
        var clicks = 0
        list.onClick = { _, _ in clicks += 1 }
        view.root = list
        view.layout()
        let at = view.convert(CGPoint(x: 10, y: 30), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                               clickCount: 1, pressure: 1)!
        }
        list.hover(at: CGPoint(x: 10, y: 30))
        #expect(view.toolTip == "row 1" && view.accessibilityChildren()?.isEmpty == false)
        view.isShown = false
        #expect(view.toolTip == nil && list.hovered == nil) // let go of as it went out of sight
        #expect(view.accessibilityChildren()?.isEmpty == true)
        #expect(view.hitTest(CGPoint(x: 10, y: 30)) == nil)
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp))
        view.mouseMoved(with: event(.mouseMoved))
        #expect(clicks == 0 && list.hovered == nil)
        view.isShown = true
        view.mouseDown(with: event(.leftMouseDown))
        view.mouseUp(with: event(.leftMouseUp))
        #expect(clicks == 1)
    }
}


@MainActor
struct AtlasPageTests {
    let font = NSFont.systemFont(ofSize: 13)

    func picture(_ text: String, _ renderer: CanvasRenderer) throws -> (CGImage, Scene) {
        var scene = Scene(size: CGSize(width: 300, height: 30))
        renderer.glyphs.beginFrame()
        scene.text(TextLayout(text, font: font, color: .white), at: CGPoint(x: 2, y: 4), cache: renderer.glyphs, scale: 2)
        return (try #require(renderer.image(scene, size: CGSize(width: 300, height: 30), scale: 2)), scene)
    }

    func bytes(_ image: CGImage) -> Data { image.dataProvider!.data! as Data }

    @Test func glyphsOnLaterPagesAreDrawnAsOnTheFirst() throws {
        let small = try #require(CanvasRenderer(atlasSide: 64)), whole = try #require(CanvasRenderer())
        let (paged, scene) = try picture("abcdefghij", small)
        #expect(small.glyphs.mask.pages.count > 1 && !small.glyphs.overflowed)
        #expect(scene.instances.contains { $0.uv.y >= 64 }) // some on a later page
        let expected = try picture("abcdefghij", whole).0
        #expect(bytes(paged) == bytes(expected)) // drawn the same, texel for texel
    }

    @Test func thePageDrawnFromLongestAgoIsEmptiedForNewGlyphs() throws {
        let small = try #require(CanvasRenderer(atlasSide: 64)), whole = try #require(CanvasRenderer())
        var now: CFTimeInterval = 100
        small.glyphs.mask.now = { now }
        let chunks = ["abcdefghij", "klmnopqrst", "uvwxyzABCD", "EFGHIJKLMN", "OPQRSTUVWX", "YZ01234567", "89!?@#$%&*"]
        var next = 0
        // A second apart, until every page there may be is made.
        while small.glyphs.mask.pages.count < GlyphCache.maskPages, next < chunks.count {
            _ = try picture(chunks[next], small)
            now += 1
            next += 1
        }
        #expect(small.glyphs.mask.pages.count == GlyphCache.maskPages && next < chunks.count - 1)
        let before = small.glyphs.count
        let (later, _) = try picture(chunks[next], small) // no page left to make: the oldest is emptied
        #expect(!small.glyphs.overflowed && small.glyphs.mask.pages.count == GlyphCache.maskPages)
        #expect(small.glyphs.count < before + chunks[next].count) // what was on it forgotten
        let expectedLater = try picture(chunks[next], whole).0
        #expect(bytes(later) == bytes(expectedLater))
        now += 1
        let (again, _) = try picture(chunks[0], small) // the first, forgotten, drawn again on an emptied page
        let expectedAgain = try picture(chunks[0], whole).0
        #expect(!small.glyphs.overflowed && bytes(again) == bytes(expectedAgain))
    }

    @Test func pagesDrawnFromInTheLastTenthAreNotEmptied() throws {
        let small = try #require(CanvasRenderer(atlasSide: 64))
        small.glyphs.mask.now = { 100 } // all within the same tenth of a second
        _ = try picture("abcdefghijklmnopqrstuvwxyzABCDEFGHIJ", small) // more than every page holds
        #expect(small.glyphs.overflowed) // emptied whole before the next frame, as before
        small.glyphs.beginFrame()
        #expect(!small.glyphs.overflowed && small.glyphs.count == 0)
    }

    @Test func aFontIsKnownByItsNameAndSizeNotItsObject() throws {
        let renderer = try #require(CanvasRenderer())
        let one = CTFontCreateWithName("Menlo-Regular" as CFString, 13, nil), other = CTFontCreateWithName("Menlo-Regular" as CFString, 13, nil)
        var scene = Scene(size: CGSize(width: 100, height: 20))
        scene.text(TextLayout(NSAttributedString(string: "abc", attributes: [.font: one])), at: .zero, cache: renderer.glyphs, scale: 2)
        let first = renderer.glyphs.count
        scene.text(TextLayout(NSAttributedString(string: "abc", attributes: [.font: other])), at: .zero, cache: renderer.glyphs, scale: 2)
        #expect(renderer.glyphs.count == first)
        scene.text(TextLayout(NSAttributedString(string: "abc", attributes: [.font: CTFontCreateWithName("Menlo-Regular" as CFString, 14, nil)])),
                   at: .zero, cache: renderer.glyphs, scale: 2)
        #expect(renderer.glyphs.count > first) // another size: other glyphs
    }

    @Test func instanceBuffersAreReusedOnceTheGPUIsDoneWithThem() async throws {
        let renderer = try #require(CanvasRenderer())
        var scene = Scene(size: CGSize(width: 20, height: 20))
        scene.shape(CGRect(x: 0, y: 0, width: 10, height: 10), fill: CanvasColor(r: 1, g: 0, b: 0))
        for _ in 0..<5 {
            _ = renderer.image(scene, size: CGSize(width: 20, height: 20), scale: 1)
            try await Task.sleep(for: .milliseconds(20)) // its buffer handed back on the main queue
        }
        #expect(renderer.buffersMade == 1)
    }
}

@MainActor
struct VoiceOverFocusTests {
    @Test func theHostIsToldWhenVoiceOverComesToItsElement() {
        var told = 0
        let element = CanvasAccessibilityElement(view: NSView(), frame: .zero, role: .button, label: "Tab", press: {})
        element.focused = { told += 1 }
        element.setAccessibilityFocused(true)
        element.setAccessibilityFocused(false)
        #expect(told == 1 && element.isAccessibilitySelectorAllowed(#selector(NSAccessibilityElement.accessibilityPerformPress)))
    }

    @Test func aRowVoiceOverComesToIsBroughtIntoView() {
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 20
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.scroll(to: 10) // row 0 half above the top, row 5 half under the bottom
        list.accessibilityLabel = { "row \($0)" }
        let elements = list.accessibilityElements(in: NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100)))
            .compactMap { $0 as? CanvasAccessibilityElement }
        elements.last?.setAccessibilityFocused(true)
        #expect(list.offset == 20 && list.rect(ofRow: 5).maxY == 100)
        elements.first?.setAccessibilityFocused(true)
        #expect(list.offset == 0)
    }
}


@MainActor
struct EnabledTests {
    @Test func everyElementSaysWhetherItIsEnabled() throws {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 100))
        #expect(CanvasAccessibilityElement(view: view, frame: .zero, role: .button, label: "A", press: {}).isAccessibilityEnabled())
        #expect(!CanvasAccessibilityElement(view: view, frame: .zero, role: .button, label: "A", enabled: false, press: {}).isAccessibilityEnabled())
        // A list's rows and their regions.
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 2
        list.place(in: CGRect(x: 0, y: 0, width: 200, height: 100))
        list.accessibilityLabel = { "row \($0)" }
        list.regions = { _, rect in
            [RowRegion(id: "on", rect: rect.insetBy(dx: 80, dy: 0), accessibilityLabel: "On", press: { _ in }),
             RowRegion(id: "off", rect: rect.insetBy(dx: 90, dy: 0), accessibilityLabel: "Off", press: { _ in }, enabled: false)]
        }
        let elements = list.accessibilityElements(in: view).compactMap { $0 as? NSAccessibilityElement }
        #expect(elements.map { $0.isAccessibilityEnabled() } == [true, true, false, true, true, false])
        // A control, and the same once disabled.
        let toggle = CanvasToggle()
        toggle.place(in: CGRect(x: 0, y: 0, width: 44, height: 20))
        #expect((toggle.accessibilityElements(in: view).first as? NSAccessibilityElement)?.isAccessibilityEnabled() == true)
        toggle.enabled = false
        #expect((toggle.accessibilityElements(in: view).first as? NSAccessibilityElement)?.isAccessibilityEnabled() == false)
    }
}

@MainActor
struct RealPointerTests {
    /// A list of rows of 20 in a window never shown, a Close drawn on a row's hover.
    func setUp(pressed: @escaping (Int) -> Void = { _ in }) throws -> (CanvasView, ListElement, NSWindow) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        window.contentView = view
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 10
        list.regions = { index, rect in
            [RowRegion(id: "close", rect: CGRect(x: rect.maxX - 20, y: rect.minY, width: 20, height: 20), press: { _ in pressed(index) }, whileHovered: true)]
        }
        view.root = list
        view.layout()
        return (view, list, window)
    }

    /// The pointer said to be at `point` in the canvas (nil: away from it), the window key or not.
    func pointer(at point: CGPoint?, key: Bool = true, in view: CanvasView) {
        let inWindow = point.map { view.convert($0, to: nil) } ?? CGPoint(x: -500, y: -500)
        CanvasView.pointerSource = { _ in (inWindow, key) }
    }

    @Test func hoverIsWhereThePointerReallyIsBeforeAFrame() async throws {
        defer { CanvasView.pointerSource = { ($0.mouseLocationOutsideOfEventStream, $0.isKeyWindow) } }
        var closed: [Int] = []
        let (view, list, window) = try setUp { closed.append($0) }
        pointer(at: CGPoint(x: 190, y: 30), in: view)
        let moved = NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(CGPoint(x: 190, y: 30), to: nil), modifierFlags: [],
                                       timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        view.mouseMoved(with: moved) // what the canvas, and the list, last heard
        #expect(list.hovered == 1)
        pointer(at: nil, in: view) // the pointer left with no word reaching the canvas
        view.displayNow()
        #expect(list.hovered == nil)
        tap(list, at: CGPoint(x: 190, y: 30)) // the Close was drawn unhovered: not pressed
        #expect(closed.isEmpty)
        view.mouseExited(with: moved) // and it left, with a word this time
        pointer(at: CGPoint(x: 190, y: 70), in: view) // the window moved under it, the pointer standing still: no word
        view.displayNow()
        #expect(list.hovered == nil) // nothing hovered until it moves, as AppKit's tracking areas
        tap(list, at: CGPoint(x: 190, y: 70))
        #expect(closed.isEmpty)
        let movedAgain = NSEvent.mouseEvent(with: .mouseMoved, location: view.convert(CGPoint(x: 190, y: 70), to: nil), modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!
        view.mouseMoved(with: movedAgain)
        #expect(list.hovered == 3)
        tap(list, at: CGPoint(x: 190, y: 70))
        #expect(closed == [3])
        pointer(at: CGPoint(x: 190, y: 70), key: false, in: view) // the window lost the keys: hover is not tracked there
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(list.hovered == nil)
        pointer(at: CGPoint(x: 190, y: 70), in: view) // the keys back with the pointer still over it: no word of it yet
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        #expect(list.hovered == nil)
        view.mouseEntered(with: movedAgain) // AppKit's entered, as the window comes up under a still pointer: not yet
        #expect(list.hovered == nil)
        view.mouseMoved(with: movedAgain) // the first move
        #expect(list.hovered == 3)
        window.orderOut(nil)
    }
}


@MainActor
struct FrameRateTests {
    @Test func theDisplaysRateWhileDrivenSixtyOtherwiseAndTheCapHolds() {
        let driven = CanvasView.rate(driven: true, displayMost: 120, cap: nil)
        #expect(driven.minimum == 60 && driven.maximum == 120 && driven.preferred == 120)
        let resting = CanvasView.rate(driven: false, displayMost: 120, cap: nil)
        #expect(resting.minimum == 60 && resting.maximum == 60 && resting.preferred == 60)
        let pinned = CanvasView.rate(driven: true, displayMost: 120, cap: 60) // SOLTZ_CANVAS_HZ=60
        #expect(pinned.maximum == 60 && pinned.preferred == 60)
        let sixty = CanvasView.rate(driven: true, displayMost: 60, cap: nil) // a display of 60: no more than it
        #expect(sixty.maximum == 60)
    }

    @Test func aTrackpadAndADragDriveItAWheelAndAHoverDoNot() throws {
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 50
        view.root = list
        view.layout()
        func scroll(precise: Bool, phase: Int64) -> NSEvent {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 1, wheel1: -5, wheel2: 0, wheel3: 0)!
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            return NSEvent(cgEvent: event)!
        }
        #expect(!view.driven)
        view.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                 eventNumber: 0, clickCount: 0, pressure: 0)!)
        view.scrollWheel(with: scroll(precise: false, phase: 0))
        #expect(!view.driven) // a hover, a wheel's lines
        view.scrollWheel(with: scroll(precise: true, phase: 2))
        #expect(view.driven) // the fingers on the trackpad
        Thread.sleep(forTimeInterval: CanvasView.driveHold + 0.02)
        #expect(!view.driven) // and only a while after
        view.mouseDragged(with: NSEvent.mouseEvent(with: .leftMouseDragged, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        #expect(view.driven)
    }
}

/// Asks a canvas for a frame a millisecond after each refresh of the display, as events and the app's other work come
/// in the app's window: just after the canvas's own link has ticked.
@MainActor
private final class Asker: NSObject {
    let view: CanvasView
    var link: CADisplayLink?
    init(_ view: CanvasView) { self.view = view }
    @objc func tick(_: CADisplayLink) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.001) { [view] in
            MainActor.assumeIsolated {
                view.drive()
                view.setNeedsFrame()
            }
        }
    }
}

@MainActor
struct PacingTests {
    /// Under a cap of 60, frames asked for at the display's rate, each just after a refresh, are drawn no more than once a
    /// 60th (when the window server shows them is its own: a window this small and clear it shows unevenly whatever): a link that found nothing owed at its tick, then a frame drawn at once on the next ask, drew
    /// them all, 120 a second.
    @Test func aCapOfSixtyHoldsForAStreamOfFramesAskedAtTheDisplaysRate() async throws {
        guard let screen = NSScreen.main, screen.maximumFramesPerSecond > 60 else { return } // a display of 60: nothing to cap
        let cap = CanvasView.maxRate
        CanvasView.maxRate = 60
        defer { CanvasView.maxRate = cap }
        let origin = screen.visibleFrame.origin
        let window = NSWindow(contentRect: CGRect(origin: origin, size: CGSize(width: 60, height: 60)), styleMask: .borderless, backing: .buffered,
                              defer: false)
        window.alphaValue = 0.01
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 60, height: 60)
        window.contentView = view
        let element = RegionsElement()
        element.paint = { rect, _, scene, _ in scene.shape(rect.insetBy(dx: 10, dy: 10), fill: CanvasColor(r: 1, g: 0, b: 0)) }
        view.root = element
        window.level = .screenSaver // over every other window on this desktop: a covered window has no drawables
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let asker = Asker(view)
        let link = view.displayLink(target: asker, selector: #selector(Asker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        defer { link.invalidate() }
        func turn() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        for _ in 0..<20 { turn(); try await Task.sleep(for: .milliseconds(5)) } // under way
        var drawnAt: [CFTimeInterval] = []
        view.drawnAt = { drawnAt.append($0) }
        let drawn = view.framesDrawn, began = CACurrentMediaTime()
        while CACurrentMediaTime() - began < 1 { turn(); try await Task.sleep(for: .milliseconds(5)) }
        view.onShown = nil
        let frames = view.framesDrawn - drawn
        view.drawnAt = nil
        let gaps = zip(drawnAt.dropFirst(), drawnAt).map { $0 - $1 }
        let soon = gaps.filter { $0 < 0.75 / 60 } // drawn sooner than a 60th after the last, its ticks' wobble aside
        #expect(frames > 10 && frames <= 62, "\(frames) frames drawn in a second") // fewer while other tests hold the main thread
        #expect(soon.isEmpty, "\(soon.count) of \(gaps.count) frames drawn sooner than a 60th after the last: \(soon.map { Int($0 * 1000) }) ms")
    }
}

@MainActor
struct ControlClickTests {
    @Test func aControlClickIsARightClickTheMenuNotAClick() throws {
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 5
        let menu = NSMenu()
        var asked: [IndexSet] = [], clicked: [Int] = [], shown: [NSMenu] = []
        list.menuForRows = { rows in asked.append(rows); return menu }
        list.onClick = { index, _ in clicked.append(index) }
        view.root = list
        view.layout()
        let popUp = CanvasView.popUp
        CanvasView.popUp = { menu, _, _ in shown.append(menu) }
        defer { CanvasView.popUp = popUp }
        func press(_ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(CGPoint(x: 50, y: 30), to: nil), modifierFlags: flags, timestamp: 0,
                               windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: press(.control))
        #expect(shown.count == 1 && shown.first === menu && asked == [IndexSet(integer: 1)])
        #expect(clicked.isEmpty && list.selection.isEmpty) // no click, nothing selected
        view.mouseDown(with: press([.control, .command])) // ⌃⌘: not a right click
        #expect(shown.count == 1)
        list.menuForRows = { _ in nil } // no menu there: a click
        view.mouseDown(with: press(.control))
        #expect(shown.count == 1)
    }
}

@MainActor
struct RegionKeyFocusTests {
    func key(_ code: UInt16, _ characters: String, shift: Bool = false) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    func window(_ view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = view
        return window
    }

    /// A bar's regions with `keyFocus`: Tab goes through them in order, past one disabled and one not a stop, round and
    /// round; the element paints with the focused one's id; Space presses it, and Return where the host has no default.
    @Test func tabGoesThroughABarsRegionsAndSpacePressesTheOneFocused() throws {
        let access = CanvasView.fullKeyboardAccess
        CanvasView.fullKeyboardAccess = { true }
        defer { CanvasView.fullKeyboardAccess = access }
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        let bar = RegionsElement()
        var pressed: [String] = [], painted: [String?] = []
        bar.regions = {
            ["a", "b", "c", "d"].enumerated().map { index, id in
                RowRegion(id: id, rect: CGRect(x: 10 + CGFloat(index) * 30, y: 10, width: 20, height: 20), press: { _ in pressed.append(id) },
                          enabled: id != "b", whileHovered: id == "c", keyFocus: id != "d")
            }
        }
        bar.paint = { _, state, _, _ in painted.append(state.focusedRegion) }
        view.root = bar
        let window = window(view)
        view.layout()
        #expect(view.acceptsFirstResponder && window.makeFirstResponder(view))
        view.keyDown(with: key(48, "\t"))
        #expect(view.focusedRegion?.id == "a")
        _ = view.image()
        #expect(painted.last == "a")
        view.keyDown(with: key(48, "\t"))
        #expect(view.focusedRegion?.id == "c") // b is unavailable, and drawn on hover only is no matter: c is drawn while it has the focus
        view.keyDown(with: key(48, "\t"))
        #expect(view.focusedRegion?.id == "a") // d is no stop: round to the first
        view.keyDown(with: key(48, "\t", shift: true))
        #expect(view.focusedRegion?.id == "c")
        view.keyDown(with: key(49, " "))
        view.keyDown(with: key(36, "\r"))
        #expect(pressed == ["c", "c"])
        view.onDefaultAction = {} // a sheet's default button has Return
        view.keyDown(with: key(36, "\r"))
        #expect(pressed == ["c", "c"])
        CanvasView.fullKeyboardAccess = { false } // off: no stops
        #expect(view.focusedRegion == nil)
    }

    /// A list that selects has the regions of its selected row after it, Tab past the last goes on to the next view (as
    /// a bar with `tabWraps` off does), and ⇧Tab from them is the list again.
    @Test func aBarHandsTabOnAndAListsRegionsAreThoseOfItsSelectedRow() throws {
        let access = CanvasView.fullKeyboardAccess
        CanvasView.fullKeyboardAccess = { true }
        defer { CanvasView.fullKeyboardAccess = access }
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        let field = NSTextField(frame: CGRect(x: 0, y: 150, width: 100, height: 20))
        container.addSubview(view)
        container.addSubview(field)
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 5
        list.selectable = true
        var painted: [Int: String] = [:]
        list.regions = { index, rect in
            [RowRegion(id: "chevron", rect: CGRect(x: rect.minX, y: rect.minY, width: 20, height: 20), press: { _ in }, keyFocus: true),
             RowRegion(id: "plus", rect: CGRect(x: rect.maxX - 20, y: rect.minY, width: 20, height: 20), press: { _ in }, keyFocus: true)]
        }
        list.paintRow = { index, _, state, _, _ in if let id = state.focusedRegion { painted[index] = id } }
        view.root = list
        let window = window(container)
        view.nextKeyView = field
        field.nextKeyView = view
        view.layout()
        list.select(IndexSet(integer: 2))
        #expect(window.makeFirstResponder(view))
        view.keyDown(with: key(48, "\t"))
        #expect(view.focusedRegion.map { [$0.key: $0.id] } == [2: "chevron"]) // the selected row's, not the others'
        _ = view.image()
        #expect(painted == [2: "chevron"])
        view.keyDown(with: key(48, "\t", shift: true))
        #expect(view.focusedRegion == nil && window.firstResponder === view) // the list's rows again
        view.keyDown(with: key(48, "\t"))
        view.keyDown(with: key(48, "\t"))
        #expect(view.focusedRegion?.id == "plus")
        view.keyDown(with: key(48, "\t")) // past the last: on to the next view
        #expect(view.focusedRegion == nil && window.firstResponder !== view)
    }
}

@MainActor
struct OverscanTests {
    /// A scene drawn from an origin above its top: what is at y 10 is 30 down a picture that starts 20 above.
    @Test func aPictureFromAnOriginAboveTheTopHasTheSceneMovedDown() throws {
        let renderer = try #require(CanvasRenderer())
        var scene = Scene(size: CGSize(width: 20, height: 20))
        scene.shape(CGRect(x: 0, y: 10, width: 20, height: 2), fill: CanvasColor(r: 1, g: 0, b: 0))
        let texture = try #require(renderer.device.makeTexture(descriptor: {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: CanvasRenderer.pixelFormat, width: 20, height: 60, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            return descriptor
        }()))
        let buffer = try #require(renderer.queue.makeCommandBuffer())
        renderer.encode(scene, into: texture, size: CGSize(width: 20, height: 60), scale: 1, origin: CGPoint(x: 0, y: -20), on: buffer)
        buffer.commit()
        buffer.waitUntilCompleted()
        var pixels = [UInt8](repeating: 0, count: 20 * 60 * 4)
        texture.getBytes(&pixels, bytesPerRow: 80, from: MTLRegionMake2D(0, 0, 20, 60), mipmapLevel: 0)
        let alpha = { (y: Int) in pixels[y * 80 + 10 * 4 + 3] }
        #expect(alpha(30) == 255 && alpha(31) == 255 && alpha(29) == 0 && alpha(32) == 0 && alpha(10) == 0)
    }

    /// A list with an overscan scrolled a little: its canvas's picture moves and nothing is drawn; past half the
    /// overscan a frame is drawn, the picture back in place; the rows beyond the view are painted.
    @Test func aScrollMovesThePictureAndDrawsOnlyPastHalfTheOverscan() async throws {
        let window = NSWindow(contentRect: CGRect(x: -3000, y: -3000, width: 200, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        window.contentView = view
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 100
        var painted = Set<Int>()
        list.paintRow = { index, _, _, _, _ in painted.insert(index) }
        view.root = list
        list.overscan = 60
        #expect(view.overscan == 60)
        window.level = .screenSaver // over every other window on this desktop: a covered window has no drawables
        window.orderFrontRegardless()
        func turn() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
        func settle() async throws { for _ in 0..<12 { turn(); try await Task.sleep(for: .milliseconds(15)) } }
        try await settle()
        #expect(view.surfaceFrameNow == CGRect(x: 0, y: -60, width: 200, height: 220))
        #expect(painted.isSuperset(of: 0..<8) && !painted.contains(9)) // the rows in view and 60 below (and none above the first)
        let drawn = view.framesDrawn
        func scroll(_ dy: Int32) {
            let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0)!
            event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
            _ = list.scroll(at: CGPoint(x: 50, y: 50), event: NSEvent(cgEvent: event)!)
        }
        scroll(-20) // 20 down: the picture 20 up
        #expect(view.picturesMoved == 1 && view.surfaceFrameNow == CGRect(x: 0, y: -80, width: 200, height: 220))
        try await settle()
        #expect(view.framesDrawn == drawn || view.framesDrawn == drawn + 1) // none for the move (one once the scroll has stopped)
        scroll(-20)
        scroll(-20) // 40: past half of 60
        try await settle()
        #expect(view.framesDrawn > drawn && view.surfaceFrameNow == CGRect(x: 0, y: -60, width: 200, height: 220)) // drawn anew, in place
        window.orderOut(nil)
    }
}

@MainActor @Suite(.serialized)
struct OwedFrameTests {
    func onScreen() throws -> (CanvasView, NSWindow) {
        let screen = try #require(NSScreen.main)
        // Clear of the other tests' windows (at the screen's corner): one under another holds its drawables.
        let origin = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY)
        let window = NSWindow(contentRect: CGRect(origin: origin, size: CGSize(width: 80, height: 80)), styleMask: .borderless,
                              backing: .buffered, defer: false)
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 80, height: 80)
        window.contentView = view
        let element = RegionsElement()
        element.paint = { rect, _, scene, _ in scene.shape(rect.insetBy(dx: 10, dy: 10), fill: CanvasColor(r: 1, g: 0, b: 0)) }
        view.root = element
        window.level = .screenSaver // over every other window on this desktop: a covered window has no drawables
        window.orderFrontRegardless()
        return (view, window)
    }

    func turn() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    func wait(_ ms: Int) async throws { for _ in 0..<(ms / 15) { turn(); try await Task.sleep(for: .milliseconds(5)) } }

    /// A frame owed while the pacing link has stopped ticking (paused, as a covered window's is) is drawn all the same,
    /// within a tenth of a second or so; and later asks are not swallowed by it.
    @Test func aFrameOwedWhileTheLinkIsPausedIsStillDrawn() async throws {
        let (view, window) = try onScreen()
        defer { window.orderOut(nil) }
        try await wait(300)
        view.displayNow()
        view.setNeedsFrame() // within a refresh of the last: owed, for the link
        turn()
        let link = try #require(view.pacingLink)
        link.isPaused = true
        let drawn = view.framesDrawn
        try await wait(300)
        #expect(view.framesDrawn > drawn)
        view.setNeedsFrame() // not swallowed
        try await wait(300)
        #expect(view.framesDrawn >= drawn + 2)
        link.isPaused = false
    }

    /// The appearance changed while the window is off its display (its link not ticking, though it had): drawn.
    @Test func anAppearanceChangeOffTheDisplayIsDrawn() async throws {
        let (view, window) = try onScreen()
        defer { window.orderOut(nil) }
        try await wait(300) // the link has ticked
        view.displayNow()
        window.setFrameOrigin(CGPoint(x: -4000, y: -4000)) // off every display: its link stops
        let drawn = view.framesDrawn
        view.appearance = NSAppearance(named: .aqua)
        view.appearance = NSAppearance(named: .darkAqua)
        try await wait(400)
        #expect(view.framesDrawn > drawn)
    }
}
