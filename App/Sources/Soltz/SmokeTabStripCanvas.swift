// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS
extension Smoke {
    /// The strip of tabs on the canvas (`TabStripCanvas`), used as a user uses it, on tabs of its own (local shells):
    /// its chips are the strip's tabs, a click shows one and lights its pill, the pointer lights a chip, gives its tip
    /// and its Close, which closes it; the menu pins and unpins; a tab dragged as the canvas drags it, dropped by the
    /// system on a chip, takes its place; a drag held over a chip brings it on screen; VoiceOver reads, presses and
    /// closes; tabs past the strip shorten their titles, scroll, fade at the ends, and the tab shown is scrolled to.
    static func canvasTabStrip(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas tab strip"
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) else { return check("\(name): a window", false, "") }
        func canvases(_ view: NSView) -> [CanvasView] { (view as? CanvasView).map { [$0] } ?? view.subviews.flatMap(canvases) }
        func found() -> (CanvasView, TabStripElement)? {
            window.contentView.map(canvases)?.lazy.compactMap { view in (view.root as? TabStripElement).map { (view, $0) } }.first
        }
        func waitStrip(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done() {
                if Date() > deadline { return false }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }
        func tab(of session: TerminalSession) -> String? {
            workspace.layout.splitTabs.first { $0.root.sessionIds.contains(session.id) }?.id
        }
        let made = (0..<3).map { _ in workspace.newLocalTerminal() }
        var ours = made.compactMap(tab(of:))
        defer { for id in workspace.layout.splitTabs.map(\.id) where ours.contains(id) { workspace.closeTab(id) } }
        // Its chips the tabs, and laid out at them: SwiftUI gives the canvas its new width a pass after (from none, after
        // `closeAll`), and a click before that lands outside it.
        func laidOut() -> Bool {
            guard let (canvas, strip) = found(), strip.chips.map(\.id) == workspace.tabs.map(\.id), canvas.bounds.width > 0 else { return false }
            let bounds = canvas.bounds.insetBy(dx: -0.5, dy: -0.5)
            return strip.chips.allSatisfy { chip in strip.rect(of: chip.id).map { bounds.contains($0) } == true }
        }
        guard ours.count == 3, await waitStrip(until: laidOut), let (canvas, strip) = found() else {
            return check("\(name): drawn on a canvas, its chips the strip's tabs", false, "ours \(ours.count), found \(found() != nil)")
        }
        func mid(_ id: String) -> CGPoint { strip.rect(of: id).map { CGPoint(x: $0.midX, y: $0.midY) } ?? .zero }
        func click(_ point: CGPoint) {
            let at = canvas.convert(point, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
        }
        func ink(_ rect: CGRect?) -> Int {
            guard let rect, let image = canvas.image(scale: 2), let data = image.dataProvider?.data as Data? else { return -1 }
            var total = 0
            for y in Int(rect.minY * 2)..<Int(rect.maxY * 2) where y >= 0 && y < image.height {
                for x in Int(rect.minX * 2)..<Int(rect.maxX * 2) where x >= 0 && x < image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) }
            }
            return total
        }

        // Its chips: the strip's tabs in order, the strip's height, side by side; as wide as they are while they fit.
        let rects = workspace.tabs.compactMap { strip.rect(of: $0.id) }
        let laid = rects.count == workspace.tabs.count && rects.allSatisfy { $0.height == Theme.tabPill }
            && zip(rects, rects.dropFirst()).allSatisfy { $0.maxX <= $1.minX } && canvas.bounds.width <= strip.contentWidth + 0.5

        // A click shows a tab, and its pill is drawn under it.
        let (a, b, c) = (ours[0], ours[1], ours[2])
        let plain = ink(strip.rect(of: a))
        click(mid(a))
        let shown = await waitStrip { workspace.layout.activeSplitTabId == a && strip.shown == a }
        let lit = ink(strip.rect(of: a))
        let pilled = shown && lit > plain

        // The pointer lights a chip, gives its tip and its Close; Close closes it.
        let calm = ink(strip.rect(of: b))
        strip.hover(at: mid(b))
        let hoverInk = ink(strip.rect(of: b))
        let tip = canvas.toolTip ?? ""
        let hovered = strip.hovered == b && hoverInk > calm && tip.contains(" — ")
        if let slot = strip.slot(of: b) { click(CGPoint(x: slot.midX, y: slot.midY)) }
        let closed = await waitStrip { !workspace.layout.splitTabs.contains { $0.id == b } && !strip.chips.contains { $0.id == b } }
        strip.hover(at: nil)
        ours.removeAll { $0 == b }
        // Without the pointer over it a chip's slot is no Close: a click there shows the tab.
        if let slot = strip.slot(of: c) { click(CGPoint(x: slot.midX, y: slot.midY)) }
        let slotShows = await waitStrip { workspace.layout.activeSplitTabId == c } && workspace.layout.splitTabs.contains { $0.id == c }

        // The menu pins a tab (first in the strip, no Close) and unpins it.
        let titles = strip.menu(for: c)?.items.map(\.title) ?? []
        func run(_ title: String, on id: String) {
            guard let item = strip.menu(for: id)?.items.first(where: { $0.title == title }), let action = item.target as? MenuAction else { return }
            action.run()
        }
        run("Pin Tab", on: c)
        let pinned = await waitStrip { workspace.tabs.first?.id == c && strip.chips.first?.pinned == true }
        run("Unpin Tab", on: c)
        let unpinned = await waitStrip { strip.chips.first(where: { $0.id == c })?.pinned == false }

        // A tab dragged as the canvas drags it, dropped by the system on a chip, goes before it.
        let item = TabStripElement.pasteboardItem(for: c)
        let carries = item.data(forType: Dragged.pasteboardType).flatMap { try? JSONDecoder().decode(Dragged.self, from: $0) }
        let payload = carries?.kind == .tab && carries?.id == c
        let taken = await SystemDrop.send(at: canvas.convert(mid(a), to: nil), in: window) { _ in [TabStripElement.pasteboardItem(for: c)] }
        let moved = await waitStrip {
            let ids = workspace.tabs.map(\.id)
            return ids.firstIndex(of: c).map { $0 + 1 } == ids.firstIndex(of: a) && strip.chips.map(\.id) == ids
        }

        // A drag held over a chip marks it and brings its tab on screen; leaving takes the mark away.
        workspace.activate(a)
        _ = await waitStrip { strip.shown == a }
        let held = FakeDrag(Dragged(kind: .tab, id: c), at: canvas.convert(mid(c), to: nil))
        let entered = strip.drop(.entered, held, at: mid(c))
        _ = strip.drop(.updated, held, at: mid(c))
        let marked = !entered.isEmpty && workspace.dropTarget == Workspace.key(c)
        let sprung = await waitStrip(2) { workspace.layout.activeSplitTabId == c }
        _ = strip.drop(.exited, held, at: mid(c))
        let unmarked = workspace.dropTarget == nil

        // VoiceOver: a button a chip, "Tab N, title", the tab shown selected; a press shows one, its action closes.
        let read = canvas.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement } ?? []
        let labels = read.compactMap { $0.accessibilityLabel() }
        let selected = read.filter { $0.isAccessibilitySelected() }.compactMap { $0.accessibilityLabel() }
        let number = (workspace.tabs.firstIndex { $0.id == a } ?? 0) + 1
        let pressA = read.first { $0.accessibilityLabel()?.hasPrefix("Tab \(number),") == true }
        _ = pressA?.accessibilityPerformPress()
        let pressed = await waitStrip { workspace.layout.activeSplitTabId == a }
        let actions = pressA?.accessibilityCustomActions()?.map(\.name) ?? []
        let voiced = labels.count == strip.chips.count
            && labels.allSatisfy { $0.hasPrefix("Tab ") } && selected.count == 1 && pressed && actions == ["Close Tab"]

        // Past the strip: titles shortened, scrolled, faded at the end tabs are hidden past; the tab shown scrolled to.
        for _ in 0..<40 where !strip.compact || strip.maxOffset <= 0 { // as many as the window takes: it may be the screen's width
            let session = workspace.newLocalTerminal()
            if let id = tab(of: session) { ours.append(id) }
            _ = await waitStrip(1) { strip.chips.count == workspace.tabs.count }
        }
        let crowded = await waitStrip { strip.compact && strip.maxOffset > 0 }
        workspace.activate(workspace.tabs[0].id)
        let atStart = await waitStrip { strip.scroller.offset == 0 && strip.fading.leading == 0 && strip.fading.trailing == Theme.tabFade }
        workspace.activate(workspace.tabs[workspace.tabs.count - 1].id)
        let atEnd = await waitStrip { abs(strip.scroller.offset - strip.maxOffset) < 0.5 && strip.fading.leading == Theme.tabFade && strip.fading.trailing == 0 }
        // A trackpad's sideways scroll, told its window and its place there as the window server tells them
        // (Snapshot's `scrolling`): an event made here is for no window and nowhere in one.
        var scrolled = false
        typealias Place = @convention(c) (CGEvent, CGPoint) -> Void
        let place = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map { unsafeBitCast($0, to: Place.self) }
        let visible = strip.chips.compactMap { strip.rect(of: $0.id) }.first { canvas.bounds.contains(CGPoint(x: $0.midX, y: $0.midY)) }
        if let visible, let place, let frame = window.contentView?.superview,
           let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: 40, wheel3: 0) {
            let at = canvas.convert(CGPoint(x: visible.midX, y: visible.midY), to: nil)
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            if let field = CGEventField(rawValue: 51) { cg.setIntegerValueField(field, value: Int64(window.windowNumber)) }
            place(cg, CGPoint(x: at.x, y: frame.bounds.height - at.y))
            if let event = NSEvent(cgEvent: cg) {
                let before = strip.scroller.offset
                canvas.scrollWheel(with: event)
                scrolled = strip.scroller.offset < before
            }
        }
        // VoiceOver's Close Tab closes its tab.
        let last = workspace.tabs[workspace.tabs.count - 1].id
        let closeAction = canvas.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement }
            .first { $0.accessibilityLabel()?.hasPrefix("Tab \(workspace.tabs.count),") == true }?.accessibilityCustomActions()?.first
        _ = closeAction?.handler?()
        let voiceClosed = await waitStrip { !strip.chips.contains { $0.id == last } }
        // Back down, full titles return where they fit (four tabs at most, as the chips' strip had it).
        for id in ours where ![a, c].contains(id) { workspace.closeTab(id) }
        ours = ours.filter { [a, c].contains($0) }
        let fits = await waitStrip { strip.chips.count == workspace.tabs.count && !strip.scroller.springing }
        let fullFits = TabStripElement.contentWidth(strip.chips, shown: strip.shown, compact: false) <= (strip.room ?? canvas.bounds.width) + 1
        let uncompacted = await waitStrip { strip.compact == !(workspace.tabs.count <= 4 && fullFits) }

        check("\(name): chips the strip's tabs, side by side; a click shows one on its pill; the pointer lights one, tips it, and its Close closes it, and without the pointer the slot shows the tab; the menu pins and unpins; a tab dragged as the canvas drags it, dropped by the system on a chip, goes before it; held over a chip, a drag marks it and brings it on screen; VoiceOver reads every tab, presses, closes; crowded, titles shorten, it scrolls, fades at the hidden end and follows the tab shown; back down, full titles return",
              laid && pilled && hovered && closed && slotShows && titles.contains("Pin Tab") && titles.contains("Close Tab") && pinned && unpinned
                && payload && taken && moved && marked && sprung && unmarked && voiced && crowded && atStart && atEnd && scrolled && voiceClosed && fits && uncompacted,
              "laid \(laid), pill \(pilled) (ink \(plain)→\(lit)), hover \(hovered) (ink \(calm)→\(hoverInk), tip “\(tip)”), closed \(closed), slot shows \(slotShows), menu \(titles), pinned \(pinned)/\(unpinned), payload \(payload), drop \(taken)/\(moved), spring \(marked)/\(sprung)/\(unmarked), voice \(voiced) (\(labels.prefix(4)), selected \(selected), actions \(actions)), crowded \(crowded) (compact \(strip.compact), max \(strip.maxOffset)), start \(atStart), end \(atEnd) (fades \(strip.fading)), scrolled \(scrolled), voice closed \(voiceClosed), back down \(fits)/\(uncompacted) (compact \(strip.compact), tabs \(workspace.tabs.count), full fits \(fullFits))")
    }
}

/// A drag of the app's own as AppKit hands it to a view: what the strip reads of one (its pasteboard, its sequence
/// number, what its source allows), so a drag can be held over a chip without the pointer.
@MainActor
private final class FakeDrag: NSObject, @preconcurrency NSDraggingInfo {
    private static var sequence = 9000
    let draggingPasteboard = NSPasteboard(name: NSPasteboard.Name("app.soltz.smoke.strip.\(UUID().uuidString)"))
    let draggingSequenceNumber: Int
    let draggingLocation: NSPoint
    init(_ drag: Dragged, at point: NSPoint) {
        Self.sequence += 1
        (draggingSequenceNumber, draggingLocation) = (Self.sequence, point)
        super.init()
        draggingPasteboard.clearContents()
        if let data = try? JSONEncoder().encode(drag) { draggingPasteboard.setData(data, forType: Dragged.pasteboardType) }
    }
    var draggingDestinationWindow: NSWindow? { nil }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic] }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingSource: Any? { nil }
    func slideDraggedImage(to _: NSPoint) {}
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(options _: NSDraggingItemEnumerationOptions = [], for _: NSView?, classes _: [AnyClass],
                                searchOptions _: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
#endif
