// SPDX-License-Identifier: AGPL-3.0-only
import AppKit

/// A part of a row or a bar with a press of its own (a chevron, a "+", a close button), its own menu, tooltip, pointer
/// and VoiceOver element. A press in one is the region's: the row is not selected, clicked or dragged for it.
public struct RowRegion {
    /// Unique within its row.
    public var id: String
    /// Where it is, in the canvas's coordinates (inside its row's rectangle, in a list).
    public var rect: CGRect
    public var toolTip: String?
    /// What VoiceOver says for it; nil, it is no element of its own.
    public var accessibilityLabel: String?
    public var accessibilityRole: NSAccessibility.Role
    /// The pointer over it, `pointingHand` and the like; nil leaves it as it is.
    public var cursor: NSCursor?
    /// A click on it: the mouse went down and came up in it. Nil, a click there is the row's, or the bar's.
    public var press: (@MainActor (NSEvent) -> Void)?
    /// Its context menu: a right click's, or a control click's, and VoiceOver's Show Menu.
    public var menu: (@MainActor () -> NSMenu?)?
    /// Pressed as the mouse goes down, not as it comes up: a button that opens a menu, as SwiftUI's `Menu` and a pop-up
    /// button open theirs.
    public var pressesOnMouseDown: Bool
    /// Off, it is unavailable: a click on it is still its own, and does nothing; VoiceOver reads it dimmed.
    public var enabled: Bool
    /// Drawn only while the pointer is over its row (or `hoverRect`, or a bar's element): it is there to press, show a
    /// tooltip or a pointer only while it is drawn. A click that brings the window forward, or rows gliding under a
    /// pointer standing still, never press it unseen. VoiceOver, which has no pointer, lists it always.
    public var whileHovered: Bool
    /// Where the pointer must be for a `whileHovered` region to show (a tab's chip); nil, its row, or the bar's element.
    public var hoverRect: CGRect?
    /// Tab stops at it with Full Keyboard Access on, as at a button: its ring drawn round `rect` (rounded by
    /// `focusRadius`, 4 if nil), Space presses it (or opens its menu, with no press), and Return does where the host
    /// has no default action. A `whileHovered` one is drawn while it has the focus (`RowState.focusedRegion`).
    public var keyFocus: Bool
    public var focusRadius: CGFloat?

    public init(id: String, rect: CGRect, toolTip: String? = nil, accessibilityLabel: String? = nil,
                accessibilityRole: NSAccessibility.Role = .button, cursor: NSCursor? = nil,
                press: (@MainActor (NSEvent) -> Void)? = nil, menu: (@MainActor () -> NSMenu?)? = nil,
                pressesOnMouseDown: Bool = false, enabled: Bool = true, whileHovered: Bool = false, hoverRect: CGRect? = nil,
                keyFocus: Bool = false, focusRadius: CGFloat? = nil) {
        (self.id, self.rect, self.toolTip, self.accessibilityLabel) = (id, rect, toolTip, accessibilityLabel)
        (self.accessibilityRole, self.cursor, self.press, self.menu) = (accessibilityRole, cursor, press, menu)
        (self.pressesOnMouseDown, self.enabled, self.whileHovered, self.hoverRect) = (pressesOnMouseDown, enabled, whileHovered, hoverRect)
        (self.keyFocus, self.focusRadius) = (keyFocus, focusRadius)
    }

    /// Whether it is drawn, the pointer at `pointer` and its row (or bar) at `area`.
    func shown(pointer: CGPoint?, area: CGRect) -> Bool {
        !whileHovered || pointer.map((hoverRect ?? area).contains) == true
    }
}

/// Which region the pointer is over and which is pressed, for a list's rows and a bar's parts alike: `key` is the row,
/// 0 for a bar.
@MainActor
struct RegionTracking {
    private(set) var hovered: (key: Int, id: String)?
    private(set) var pressed: (key: Int, id: String, inside: Bool)?
    private var cursorShown: NSCursor?

    /// The region at `point` that is drawn with the pointer at `seen` (its row or bar at `area`): the last given where they
    /// overlap.
    static func region(in regions: [RowRegion], at point: CGPoint, seen: CGPoint?, area: CGRect) -> RowRegion? {
        regions.last { $0.rect.contains(point) && $0.shown(pointer: seen, area: area) }
    }

    func hovered(_ key: Int) -> String? { hovered?.key == key ? hovered?.id : nil }
    func pressed(_ key: Int) -> String? { pressed.flatMap { $0.key == key && $0.inside ? $0.id : nil } }

    /// The pointer is over `region` of `key`, or none: true when that changed. Its pointer is set as it comes and goes.
    mutating func hover(_ region: RowRegion?, key: Int?) -> Bool {
        let now = region.map { (key: key ?? 0, id: $0.id) }
        let changed = now?.key != hovered?.key || now?.id != hovered?.id
        hovered = now
        if region?.cursor !== cursorShown {
            (region?.cursor ?? .arrow).set()
            cursorShown = region?.cursor
        }
        return changed
    }

    /// The mouse went down in `region` of `key`: whether the region takes it (it has a press), and its press to run now
    /// when it presses as the mouse goes down. Run by the caller once this is over: a press that scrolls a list asks
    /// where the pointer is again.
    mutating func down(_ region: RowRegion?, key: Int) -> (taken: Bool, press: (@MainActor (NSEvent) -> Void)?) {
        guard let region, region.press != nil else { return (false, nil) }
        guard region.enabled else { return (true, nil) } // an unavailable button: the click is its, and does nothing
        if region.pressesOnMouseDown { return (true, region.press) }
        pressed = (key, region.id, true)
        return (true, nil)
    }

    /// Dragged while pressed, now over `region` of the pressed key: true when its pressed look changed.
    mutating func dragged(_ region: RowRegion?) -> Bool {
        guard let press = pressed else { return false }
        let inside = region?.id == press.id
        pressed?.inside = inside
        return inside != press.inside
    }

    /// The mouse came up over `region` of the pressed key: its press, if it is the one pressed, for the caller to run.
    mutating func up(_ region: RowRegion?) -> (@MainActor (NSEvent) -> Void)? {
        guard let press = pressed else { return nil }
        pressed = nil
        guard let region, region.id == press.id, region.enabled else { return nil }
        return region.press
    }

    /// The regions with a label, as VoiceOver elements of `view`, each cut to `clip`.
    static func accessibilityElements(_ regions: [RowRegion], in view: NSView, clip: CGRect) -> [Any] {
        regions.compactMap { region -> Any? in
            guard let label = region.accessibilityLabel else { return nil }
            var press: (@MainActor @Sendable () -> Void)?
            if let action = region.press { press = { if let event = CanvasAccessibilityElement.click() { action(event) } } }
            var showMenu: (@MainActor @Sendable () -> Bool)?
            if let menu = region.menu {
                showMenu = { [weak view] in
                    guard let view, let menu = menu() else { return false }
                    return menu.popUp(positioning: nil, at: CGPoint(x: region.rect.minX, y: region.rect.maxY), in: view)
                }
            }
            return CanvasAccessibilityElement(view: view, frame: CanvasAccessibilityElement.inParent(region.rect.intersection(clip), of: view),
                                              role: region.accessibilityRole, label: label, enabled: region.enabled, press: press,
                                              showMenu: showMenu)
        }
    }
}

/// Parts of a surface that is not a list (a bar, a header, a strip of tabs), each a region with its own press, menu,
/// tooltip, pointer and VoiceOver element, painted by `paint` with the one hovered and the one pressed. What lies
/// outside them drags out as `drag` says, once the pointer has gone 3 points.
@MainActor
public final class RegionsElement: Element {
    /// Its regions now, in the canvas's coordinates: asked as the pointer moves, at a click and by VoiceOver.
    public var regions: () -> [RowRegion] = { [] }
    /// Paints it in `rect`: `state.hovered` while the pointer is over it, and the region hovered and pressed.
    public var paint: (_ rect: CGRect, _ state: RowState, _ scene: inout Scene, _ context: PaintContext) -> Void = { _, _, _, _ in }
    /// What a drag begun at `point`, outside every region, carries out: the items, the picture dragged and where it is
    /// in the canvas, and what the drag may do. Nil, nothing is dragged.
    public var drag: ((_ point: CGPoint) -> CanvasDrag?)?
    /// A click outside every region with a press: the mouse went down and came up in it.
    public var onClick: ((_ point: CGPoint, _ event: NSEvent) -> Void)?
    private var tracking = RegionTracking()
    private var pointer: CGPoint?
    private var downAt: CGPoint?
    private var tipShown = false

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        let state = RowState(hovered: pointer.map(frame.contains) ?? false, focused: context.focused,
                             hoveredRegion: tracking.hovered(0), pressedRegion: tracking.pressed(0), focusedRegion: focusedRegion(key: 0))
        paint(frame, state, &scene, context)
        super.paint(&scene, context)
    }

    /// The region at `point` drawn with the pointer at `seen` (where it is now, unless said).
    private func region(at point: CGPoint, seen: CGPoint?? = nil) -> RowRegion? {
        frame.contains(point) ? RegionTracking.region(in: regions(), at: point, seen: seen ?? point, area: frame) : nil
    }

    /// Its regions moved under a pointer standing still: the hover, the tooltip and the pointer are found again.
    public func rehover() { hover(at: pointer) }

    public override func place(in rect: CGRect) {
        super.place(in: rect)
        if pointer != nil { rehover() }
    }

    public override func hover(at point: CGPoint?) {
        let was = pointer.map(frame.contains) ?? false
        pointer = point
        let region = point.flatMap { region(at: $0) }
        if tracking.hover(region, key: region == nil ? nil : 0) || was != (point.map(frame.contains) ?? false) { setNeedsFrame() }
        let tip = region?.toolTip
        if let canvas, tip != nil || tipShown, canvas.toolTip != tip { canvas.toolTip = tip } // another element's left alone
        tipShown = tip != nil
        super.hover(at: point)
    }

    public override func mouseDown(at point: CGPoint, event: NSEvent) -> Bool {
        guard frame.contains(point) else { return false }
        // Judged by what was drawn (the pointer where it was before), then the hover as it is at the click.
        let seen = pointer
        hover(at: point)
        let down = tracking.down(region(at: point, seen: seen), key: 0)
        if down.taken {
            setNeedsFrame()
            down.press?(event)
            return true
        }
        downAt = point
        return drag != nil || onClick != nil
    }

    public override func mouseDragged(at point: CGPoint, event: NSEvent) -> Bool {
        if tracking.pressed != nil {
            if tracking.dragged(region(at: point)) { setNeedsFrame() }
            return true
        }
        guard let downAt, let drag, hypot(point.x - downAt.x, point.y - downAt.y) > 3 else { return downAt != nil }
        self.downAt = nil
        if let what = drag(downAt), !what.items.isEmpty, let canvas {
            canvas.beginDrag(what.items, from: [what.frame], images: [what.image], operation: what.operation, event: event)
        }
        return true
    }

    public override func mouseUp(at point: CGPoint, event: NSEvent) -> Bool {
        if tracking.pressed != nil {
            let press = tracking.up(region(at: point))
            setNeedsFrame()
            press?(event)
            return true
        }
        guard let downAt else { return false }
        self.downAt = nil
        if frame.contains(point) { onClick?(downAt, event) }
        return true
    }

    public override func menu(at point: CGPoint, event: NSEvent) -> NSMenu? {
        let seen = pointer
        hover(at: point)
        return region(at: point, seen: seen)?.menu?() ?? super.menu(at: point, event: event)
    }

    public override func accessibilityElements(in view: NSView) -> [Any] {
        RegionTracking.accessibilityElements(regions(), in: view, clip: frame) + super.accessibilityElements(in: view)
    }

    public override func focusRegions() -> [(key: Int, region: RowRegion)] {
        regions().filter(\.keyFocus).map { (0, $0) }
    }
}

/// What a drag out of the canvas carries: the items, the picture that is dragged and where it starts in the canvas, and
/// what it may do where it is dropped.
public struct CanvasDrag {
    public var items: [any NSPasteboardWriting]
    public var image: NSImage?
    public var frame: CGRect
    public var operation: NSDragOperation

    public init(items: [any NSPasteboardWriting], image: NSImage? = nil, frame: CGRect, operation: NSDragOperation = .copy) {
        (self.items, self.image, self.frame, self.operation) = (items, image, frame, operation)
    }
}
