// SPDX-License-Identifier: AGPL-3.0-only
import AppKit

/// Where a drag over the canvas is: come into an element, moved over it, gone from it (out of it, out of the view,
/// cancelled, or ended after its drop), or let go there.
public enum DropPhase: Sendable {
    case entered, updated, exited, performed
}

/// A part of the canvas: placed in a frame, painted into the scene, given the mouse where it is under it and the keys
/// when it takes them. Its children are over it and each other in order: the last is the topmost.
@MainActor
open class Element {
    public internal(set) var frame: CGRect = .zero
    public var children: [Element] = [] {
        didSet {
            for child in children { child.canvas = canvas }
            canvas?.needsLayout = true
        }
    }
    /// The canvas it is drawn in: where it asks for frames, animates, shows a tooltip, edits and begins drags.
    public internal(set) weak var canvas: CanvasView? {
        didSet { for child in children { child.canvas = canvas } }
    }
    /// The child a drag is over: told it has gone when the drag goes to another or leaves.
    private weak var dropChild: Element?
    /// The child the mouse went down in: it has the drag and the mouse coming up, wherever the pointer is by then, as a
    /// control tracks its press.
    private weak var mouseChild: Element?

    public init(children: [Element] = []) {
        self.children = children
    }

    /// Whether it, or an element in it, is typed into: the canvas then takes the keys.
    open var takesKeys: Bool { children.contains(where: \.takesKeys) }

    /// Its own regions Tab stops at (`RowRegion.keyFocus`), each with its row (0 for a bar), in order: its children's
    /// are theirs.
    open func focusRegions() -> [(key: Int, region: RowRegion)] { [] }

    /// The id of its region of row `key` with the keyboard's focus now.
    public func focusedRegion(key: Int) -> String? {
        guard let stop = canvas?.focusedRegion, stop.element === self, stop.key == key else { return nil }
        return stop.id
    }

    /// A frame is drawn once this pass of the run loop is over.
    public func setNeedsFrame() { canvas?.setNeedsFrame() }

    /// Placed in `rect`; it places its children there. An element that lays its children out otherwise says so here.
    open func place(in rect: CGRect) {
        frame = rect
        for child in children { child.place(in: rect) }
    }

    open func paint(_ scene: inout Scene, _ context: PaintContext) {
        for child in children { child.paint(&scene, context) }
    }

    /// The topmost child under `point`.
    func child(at point: CGPoint) -> Element? {
        children.last { $0.frame.contains(point) }
    }

    // MARK: The mouse: to the topmost child under it, then to the element itself. True when taken.

    open func mouseDown(at point: CGPoint, event: NSEvent) -> Bool {
        mouseChild = child(at: point)
        return mouseChild?.mouseDown(at: point, event: event) ?? false
    }

    open func mouseUp(at point: CGPoint, event: NSEvent) -> Bool {
        defer { mouseChild = nil }
        return (mouseChild ?? child(at: point))?.mouseUp(at: point, event: event) ?? false
    }

    open func mouseDragged(at point: CGPoint, event: NSEvent) -> Bool {
        (mouseChild ?? child(at: point))?.mouseDragged(at: point, event: event) ?? false
    }
    open func scroll(at point: CGPoint, event: NSEvent) -> Bool { child(at: point)?.scroll(at: point, event: event) ?? false }
    open func menu(at point: CGPoint, event: NSEvent) -> NSMenu? { child(at: point)?.menu(at: point, event: event) }
    open func key(_ event: NSEvent) -> Bool { children.contains { $0.takesKeys && $0.key(event) } }
    /// The context menu given closed.
    open func menuClosed() { for child in children { child.menuClosed() } }

    /// The pointer is at `point`, or has left the canvas (nil): every child is told, so the one it left lets go of
    /// its hover.
    open func hover(at point: CGPoint?) {
        for child in children { child.hover(at: point) }
    }

    // MARK: Dropping in

    /// Something dragged over the canvas (`CanvasView.acceptsDrops`): the operation it would be here, and on
    /// `.performed`, none if it was not taken. To the topmost child under the point; the child it left is told `.exited`,
    /// and the one it came to `.entered`.
    open func drop(_ phase: DropPhase, _ info: any NSDraggingInfo, at point: CGPoint) -> NSDragOperation {
        let under = phase == .exited ? nil : child(at: point)
        if let left = dropChild, left !== under { _ = left.drop(.exited, info, at: point) }
        let came = under != nil && under !== dropChild
        dropChild = under
        guard let under else { return [] }
        return under.drop(came && phase == .updated ? .entered : phase, info, at: point)
    }

    // MARK: Accessibility

    /// The elements VoiceOver reads in it, in the order they are read.
    open func accessibilityElements(in view: NSView) -> [Any] {
        children.flatMap { $0.accessibilityElements(in: view) }
    }
}

/// An element VoiceOver reads and presses, standing for a part of the canvas: an element's own, for what it draws.
@MainActor
public final class CanvasAccessibilityElement: NSAccessibilityElement {
    private nonisolated let press: (@MainActor @Sendable () -> Void)?
    private nonisolated let showMenu: (@MainActor @Sendable () -> Bool)?
    private nonisolated let increment: (@MainActor @Sendable () -> Void)?, decrement: (@MainActor @Sendable () -> Void)?
    /// VoiceOver came to it (AppKit sets it focused): what it stands for is brought into view (a chip scrolled out of a
    /// strip, a row half out of a list). macOS 26's scroll-to-visible action has no method in AppKit's accessibility
    /// protocol, and the old way of naming actions an element of the protocol does not answer (it raises): not offered.
    public nonisolated(unsafe) var focused: (@MainActor @Sendable () -> Void)?

    /// `frame` is in `parent`'s space as AppKit has it (`inParent`); `value` a string, or a number for a switch or a
    /// slider; `selected` nil says nothing of a selection; not `enabled`, it reads as unavailable and nothing it does
    /// works; `showMenu` opens its menu, and says whether there was one; `increment` and `decrement` step a slider or a
    /// stepper.
    public init(view: NSView, parent: Any? = nil, frame: CGRect, role: NSAccessibility.Role, subrole: NSAccessibility.Subrole? = nil,
                label: String, value: Any? = nil, selected: Bool? = nil, enabled: Bool = true, actions: [NSAccessibilityCustomAction] = [],
                press: (@MainActor @Sendable () -> Void)?, showMenu: (@MainActor @Sendable () -> Bool)? = nil,
                increment: (@MainActor @Sendable () -> Void)? = nil, decrement: (@MainActor @Sendable () -> Void)? = nil) {
        (self.press, self.showMenu) = enabled ? (press, showMenu) : (nil, nil)
        (self.increment, self.decrement) = enabled ? (increment, decrement) : (nil, nil)
        super.init()
        setAccessibilityParent(parent ?? view)
        setAccessibilityRole(role)
        if let subrole { setAccessibilitySubrole(subrole) }
        setAccessibilityLabel(label)
        setAccessibilityFrameInParentSpace(frame)
        if let value { setAccessibilityValue(value) }
        if let selected { setAccessibilitySelected(selected) }
        setAccessibilityEnabled(enabled) // an element unsaid reads as dimmed
        if !actions.isEmpty { setAccessibilityCustomActions(actions) }
    }

    /// A heading (SwiftUI's `.isHeader`): listed in VoiceOver's Headings rotor. AppKit's `NSAccessibilityHeadingRole`
    /// (macOS 26), which the SDK gives Swift no name for. A row's or a region's `accessibilityRole` takes it.
    public static let heading = NSAccessibility.Role(rawValue: "AXHeading")

    /// `rect`, in the canvas's coordinates (flipped), as VoiceOver's frame in `view`'s parent's space.
    public static func inParent(_ rect: CGRect, of view: NSView) -> CGRect {
        view.isFlipped ? CGRect(x: rect.minX, y: view.bounds.height - rect.maxY, width: rect.width, height: rect.height) : rect
    }

    /// The click a press of VoiceOver's stands for.
    public static func click() -> NSEvent? {
        NSEvent.mouseEvent(with: .leftMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 0)
    }

    override public func accessibilityPerformPress() -> Bool {
        guard let press else { return false }
        MainActor.assumeIsolated { press() } // AppKit asks on the main thread
        return true
    }

    override public func accessibilityPerformShowMenu() -> Bool {
        guard let showMenu else { return false }
        return MainActor.assumeIsolated { showMenu() }
    }

    override public func setAccessibilityFocused(_ focused: Bool) {
        super.setAccessibilityFocused(focused)
        if focused, let tell = self.focused { MainActor.assumeIsolated { tell() } }
    }

    override public func accessibilityPerformIncrement() -> Bool {
        guard let increment else { return false }
        MainActor.assumeIsolated { increment() }
        return true
    }

    override public func accessibilityPerformDecrement() -> Bool {
        guard let decrement else { return false }
        MainActor.assumeIsolated { decrement() }
        return true
    }

    override public func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(accessibilityPerformIncrement) { return increment != nil }
        if selector == #selector(accessibilityPerformDecrement) { return decrement != nil }
        if selector == #selector(accessibilityPerformShowMenu) { return showMenu != nil }
        if selector == #selector(accessibilityPerformPress) { return press != nil }
        return super.isAccessibilitySelectorAllowed(selector)
    }
}
