// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzVT

/// What the pointer keeps between events.
final class PointerState {
    /// A link the user clicked with Command held, when it is one to hand on (`TerminalSurface.opens`).
    var onLink: ((URL) -> Void)?
    /// Made for the terminal with the first event that needs them.
    var gesture: VTGesture?
    var mouse: VTMouse?
    /// The buttons that went down for the program, which had asked for the mouse: what follows a press, its drag and
    /// its release, is the program's too, whatever was asked for or held since.
    var told: Set<VTMouseButton> = []
    /// What a trackpad has scrolled that has not come to a whole row yet, in pixels.
    var scrolled: CGFloat = 0
}

extension TerminalSurface {
    private var gesture: VTGesture? {
        if pointer.gesture == nil { pointer.gesture = VTGesture(shared.terminal) }
        return pointer.gesture
    }

    private var mouse: VTMouse? {
        if pointer.mouse == nil { pointer.mouse = VTMouse(shared.terminal) }
        return pointer.mouse
    }

    /// Where the pointer is as the terminal counts: in pixels, from the top left.
    private func point(_ event: NSEvent) -> VTPoint {
        let at = convert(event.locationInWindow, from: nil)
        return VTPoint(x: at.x * scale, y: (isFlipped ? at.y : bounds.height - at.y) * scale)
    }

    /// Shift gives the mouse back to the user under a program that asked for it, as terminals do.
    private func isUsers(_ event: NSEvent) -> Bool { event.modifierFlags.contains(.shift) }

    // MARK: To the program

    /// Tells the program of a click or a move. False when it did not ask for the mouse: the event is the user's.
    @discardableResult
    private func tell(_ action: VTMouseAction, _ button: VTMouseButton?, _ event: NSEvent) -> Bool {
        let (at, mods, mouse) = (point(event), Self.mods(event.modifierFlags), mouse)
        let (asked, bytes) = withTerminal { terminal -> (Bool, Data?) in
            guard terminal.wantsMouse else { return (false, nil) }
            // What a click does on the program's screen is the program's to show: a selection left there goes.
            if action == .press { terminal.clearSelection() }
            return (true, mouse?.report(action, button, at: at, mods: mods))
        }
        if let bytes { onInput?(bytes) }
        if asked { attend() }
        if asked, action == .press { owe() }
        return asked
    }

    private func down(_ button: VTMouseButton, _ event: NSEvent) -> Bool {
        pointer.told.remove(button)
        guard !isUsers(event), tell(.press, button, event) else { return false }
        pointer.told.insert(button)
        return true
    }

    @discardableResult
    private func dragged(_ button: VTMouseButton, _ event: NSEvent) -> Bool {
        guard pointer.told.contains(button) else { return false }
        tell(.motion, button, event)
        return true
    }

    private func up(_ button: VTMouseButton, _ event: NSEvent) -> Bool {
        guard pointer.told.remove(button) != nil else { return false }
        tell(.release, button, event)
        return true
    }

    // MARK: Selection

    override public func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self { window?.makeFirstResponder(self) } // a click is where the keys go
        guard !down(.left, event) else { return }
        let (at, gesture) = (point(event), gesture)
        withTerminal { terminal in
            // Shift and a click carries the selection there is on to the click, as a drag there would.
            if isUsers(event), event.clickCount == 1, terminal.hasSelection {
                gesture?.drag(to: at)
            } else {
                gesture?.press(at: at, clicks: event.clickCount)
            }
        }
        attend()
        owe() // the library says by itself that a selection changed what is on screen (VTSelectionTests)
    }

    override public func mouseDragged(with event: NSEvent) {
        guard !dragged(.left, event) else { return }
        let (at, gesture) = (point(event), gesture)
        withTerminal { _ in gesture?.drag(to: at, rectangle: event.modifierFlags.contains(.option)) }
        attend()
        owe()
    }

    override public func mouseUp(with event: NSEvent) {
        guard !up(.left, event) else { return }
        let (at, gesture) = (point(event), gesture)
        let link = withTerminal { terminal -> String? in
            guard gesture?.release(at: at) == true, event.modifierFlags.contains(.command) else { return nil }
            let cell = terminal.cell(at: at)
            return terminal.hyperlink(column: cell.column, row: cell.row)
        }
        if let url = link.flatMap(Self.opens) { pointer.onLink?(url) }
    }

    /// A link is the host's word, and a click on it must not start what the host chose: only what a browser or a
    /// mail program opens is handed on, never a file or another program's scheme.
    static func opens(_ link: String) -> URL? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto"].contains(scheme) else { return nil }
        return url
    }

    // MARK: The other buttons, for a program alone

    override public func rightMouseDown(with event: NSEvent) {
        if !down(.right, event) { super.rightMouseDown(with: event) }
    }

    override public func rightMouseDragged(with event: NSEvent) { dragged(.right, event) }

    override public func rightMouseUp(with event: NSEvent) {
        if !up(.right, event) { super.rightMouseUp(with: event) }
    }

    // The middle button is number 2; a mouse's further buttons are told to no program.
    override public func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { _ = down(.middle, event) }
    }

    override public func otherMouseDragged(with event: NSEvent) {
        if event.buttonNumber == 2 { dragged(.middle, event) }
    }

    override public func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { _ = up(.middle, event) }
    }

    /// For a program that asked to be told of the pointer with no button held (mode 1003).
    override public func mouseMoved(with event: NSEvent) {
        if !isUsers(event) { tell(.motion, nil, event) }
    }

    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        // One area that follows the view's visible part by itself: without it no move is sent here.
        if trackingAreas.isEmpty {
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
    }

    // MARK: The wheel

    override public func scrollWheel(with event: NSEvent) {
        guard let high = renderer?.cell.height, scale > 0, event.scrollingDeltaY != 0 else { return }
        // shortcut: the wheel turned sideways is told to no program; when one is found that reads it, it is buttons
        // six and seven of the library's, gathered by the cell's width.
        var rows: Int
        if event.hasPreciseScrollingDeltas {
            // A trackpad tells points, which gather until they are a row: the text follows the fingers.
            pointer.scrolled += event.scrollingDeltaY * scale
            rows = Int(pointer.scrolled / high)
            pointer.scrolled -= CGFloat(rows) * high
        } else {
            // A wheel tells notches, and the system makes a slow one a tenth of one: a notch at the least, and three
            // rows a notch, as Ghostty's `mouse-scroll-multiplier` (and so Rex) has it.
            rows = Int((max(1, event.scrollingDeltaY.magnitude) * 3).rounded())
            if event.scrollingDeltaY < 0 { rows = -rows }
        }
        guard rows != 0 else { return }
        brisk()
        let (at, mods, mouse) = (point(event), Self.mods(event.modifierFlags), mouse)
        // The system counts up for towards earlier lines, the terminal down.
        if let bytes = withTerminal({ _ in mouse?.wheel(rows: -rows, at: at, mods: mods) }) {
            if !bytes.isEmpty { onInput?(bytes) }
        } else {
            oweOnce() // the library says by itself that a scroll changed every row (VTSelectionTests)
        }
    }

    // MARK: Edit menu

    @objc public func copy(_: Any?) {
        guard let text = withTerminal({ $0.selectedText() }), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        shine() // nothing else says it was taken
    }

    override public func selectAll(_: Any?) {
        withTerminal { $0.selectAll() }
        attend()
        owe()
    }
}

extension TerminalSurface: NSUserInterfaceValidations {
    /// Copy is offered with a selection only. A menu asks this of its items too, having no `validateMenuItem` to ask.
    public func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        item.action == #selector(copy(_:)) ? withTerminal { $0.hasSelection } : true
    }
}
