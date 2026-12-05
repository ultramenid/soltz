// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// A popup's card on the canvas (popups-plan.md), inside the sheet as before (`SheetCards` draws the glass under it):
/// its title at the top left, a grouped form, and at the bottom its actions as Pills (`PillControl`, the main one last
/// and prominent) with a note at their left (why the main action is off, or a step of a connection) and a spinner.
/// The system's own text fields lie over the form's rows (`CanvasForm.Row.field`), and the first takes the keys as the
/// card opens. Measured from `new-host.png`, `new-group.png`, `settings.png`.
@MainActor
final class CardRoot: Element {
    /// The title 22 in and 20 down, 17 bold (`Theme.title`); the form 20 in from the sides; the Pills 26 tall, 8 apart,
    /// 16 from the right and the bottom (`SheetActions`).
    static let titleX: CGFloat = 22, titleTop: CGFloat = 20, formInset: CGFloat = 20
    static let pillHeight = Theme.buttonHeight, pillGap: CGFloat = 8, edge: CGFloat = 16
    static let titleFont = NSFont.systemFont(ofSize: 17, weight: .bold)
    static let cancelFont = NSFont.systemFont(ofSize: 11, weight: .medium), actionFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let noteFont = NSFont.systemFont(ofSize: 10)

    /// Text in a sheet's own clear window is not on the vibrant glass: drawn as the form's (`ControlLook`'s, measured
    /// in the sheets' captures: the title 229 on the dark card, 45 on the light).
    static func ink(secondary: Bool, dark: Bool) -> Float { secondary ? (dark ? 1.05 : 0.83) : (dark ? 1 : 0.94) }

    let header = RegionsElement()
    let form: CanvasForm
    var title: String? { didSet { if title != oldValue { laidTitle = nil; setNeedsFrame() } } }
    /// Down from the card's top to the form's: 60 under a title (its 20, its line, 20), else what the card says.
    var formTop: CGFloat = 60
    /// From the form's bottom to the Pills'.
    var actionsGap: CGFloat = 20
    /// At the Pills' left, secondary, two lines at most.
    var note: String? { didSet { if note != oldValue { canvas?.needsLayout = true; setNeedsFrame() } } }
    /// A spinner at the left of the note (a connection under way); nil, none.
    var spinner: NSProgressIndicator?
    private(set) var actions: [PillControl] = []
    private var laidTitle: TextLayout?
    /// The form scrolling between the title and the Pills, for a card taller than its window (the full host editor);
    /// nil, the form is placed whole.
    let scroller: FormScroller?

    init(form: CanvasForm, scrolls: Bool = false) {
        self.form = form
        scroller = scrolls ? FormScroller(form) : nil
        super.init(children: [header, scroller ?? form])
        header.regions = { [weak self] in self?.titleRegions() ?? [] }
        header.paint = { [weak self] rect, _, scene, paint in self?.paintHeader(rect, &scene, paint) }
    }

    /// Its Pills, left to right: the last is the main action.
    func setActions(_ actions: [PillControl]) {
        self.actions = actions
        children = [header, scroller ?? form] + actions
        canvas?.needsLayout = true
    }

    /// The card's height `width` wide: the sheet is sized by it.
    func height(forWidth width: CGFloat) -> CGFloat {
        formTop + form.height(forWidth: width - 2 * Self.formInset) + (scroller?.bottom ?? 0) + actionsGap + Self.pillHeight + Self.edge
    }

    private var titleLayout: TextLayout? {
        guard let title else { return nil }
        let width = frame.width > 0 ? frame.width - 2 * Self.titleX : nil // a long one ends in "…" at the card's edge
        if let laidTitle, laidTitleWidth == width { return laidTitle }
        let made = TextLayout(title, font: Self.titleFont, width: width, maxLines: 1)
        (laidTitle, laidTitleWidth) = (made, width)
        return made
    }
    private var laidTitleWidth: CGFloat?

    private func titleRegions() -> [RowRegion] {
        guard let title, let layout = titleLayout else { return [] }
        return [RowRegion(id: "title", rect: CGRect(x: frame.minX + Self.titleX, y: frame.minY + Self.titleTop, width: layout.size.width,
                                                     height: layout.size.height),
                          accessibilityLabel: title, accessibilityRole: CanvasAccessibilityElement.heading)]
    }

    private func noteLayout(width: CGFloat) -> TextLayout? {
        note.map { TextLayout($0, font: Self.noteFont, color: .secondaryLabelColor, width: max(width, 1), maxLines: 2) }
    }

    private var noteRoom: CGRect {
        let left = frame.minX + Self.edge + (spinner == nil ? 0 : 16 + 8)
        let right = (actions.first?.frame.minX ?? frame.maxX - Self.edge) - 8
        return CGRect(x: left, y: frame.maxY - Self.edge - Self.pillHeight, width: max(right - left, 1), height: Self.pillHeight)
    }

    private func paintHeader(_ rect: CGRect, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        if let layout = titleLayout {
            scene.text(layout, at: CGPoint(x: rect.minX + Self.titleX, y: rect.minY + Self.titleTop), cache: paint.cache, scale: paint.scale,
                       appearance: paint.appearance, opacity: Self.ink(secondary: false, dark: paint.isDark))
        }
        let room = noteRoom
        if let layout = noteLayout(width: room.width) {
            let top = ((room.midY - layout.size.height / 2) * paint.scale).rounded() / paint.scale
            scene.text(layout, at: CGPoint(x: room.minX, y: top), cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                       opacity: Self.ink(secondary: true, dark: paint.isDark))
        }
    }

    override func place(in rect: CGRect) {
        super.place(in: rect) // its frame; the header over all of it
        let top = rect.maxY - Self.edge - Self.pillHeight
        if let scroller { // the whole width, from under the title to above the Pills, the form inset in it as before
            let from = rect.minY + formTop - scroller.top
            scroller.inset = Self.formInset
            scroller.place(in: CGRect(x: rect.minX, y: from, width: rect.width, height: max(top - actionsGap - from, 0)))
        } else {
            form.place(in: CGRect(x: rect.minX + Self.formInset, y: rect.minY + formTop, width: rect.width - 2 * Self.formInset,
                                  height: max(rect.height - formTop, 0)))
        }
        var right = rect.maxX - Self.edge
        for pill in actions.reversed() {
            let width = pill.size.width
            pill.place(in: CGRect(x: right - width, y: top, width: width, height: Self.pillHeight))
            right -= width + Self.pillGap
        }
        if let spinner, let canvas {
            let frame = CGRect(x: rect.minX + Self.edge, y: top + (Self.pillHeight - 16) / 2, width: 16, height: 16)
            spinner.frame = canvas.convert(frame, to: spinner.superview)
        }
    }

    /// The title, then the form (its headers, rows, fields, footers), the note, then the actions.
    override func accessibilityElements(in view: NSView) -> [Any] {
        var elements = header.accessibilityElements(in: view) + form.accessibilityElements(in: view)
        if let note {
            elements.append(CanvasAccessibilityElement(view: view, frame: CanvasAccessibilityElement.inParent(noteRoom, of: view),
                                                       role: .staticText, label: note, press: nil))
        }
        return elements + actions.flatMap { $0.accessibilityElements(in: view) }
    }
}

/// A card's canvas: its first field takes the keys as it opens, as a sheet's `@FocusState` gave them.
final class CardView: CanvasView {
    /// The field that takes the keys as the card opens; nil, none (the canvas's controls then wait for Tab).
    weak var firstField: NSView?
    /// The keys went to another field or control (Tab, a click): a card whose form scrolls brings it into sight. Told by
    /// the canvas's keys, a card field's cell as it begins editing (`LowCell`), and the host's own views (Notes); the
    /// window's `firstResponder` is not observable (KVO told nothing).
    var onFocusMoved: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        super.keyDown(with: event)
        onFocusMoved?() // Tab from control to control: the window's first responder stays the canvas
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        window.initialFirstResponder = firstField // what AppKit gives the keys to as the sheet turns key, if it does
        DispatchQueue.main.async { [weak self] in
            guard let self, let field = firstField, let window = self.window, (field as? NSControl)?.currentEditor() == nil else { return }
            window.makeFirstResponder(field)
        }
    }
}

/// A text field over a card's row, as the grouped Form's: no border or background, its text at the right, 11 points;
/// its cell has the row's label for VoiceOver (the field itself is not an element of its own).
@MainActor
func cardField(_ label: String, prompt: String, secure: Bool = false, delegate: NSTextFieldDelegate?) -> NSTextField {
    let field = secure ? NSSecureTextField(string: "") : NSTextField(string: "")
    field.cell = secure ? LowSecureCell(textCell: "") : LowCell(textCell: "")
    (field.isEditable, field.isSelectable) = (true, true)
    field.placeholderString = prompt
    field.font = ControlLook.font
    field.alignment = .right
    (field.isBordered, field.drawsBackground, field.focusRingType) = (false, false, .none)
    field.lineBreakMode = .byTruncatingHead
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.delegate = delegate
    field.cell?.setAccessibilityLabel(label)
    return field
}

/// SwiftUI's form field drew its text, and its prompt, a point lower than an AppKit field does while it is not being
/// typed in (new-host.png: Host, Port, Username, Password's prompt); typed in, the two are level (the Label field,
/// new-group.png). So only the cell's own drawing goes down: the field editor stays where it is.
/// Each tells its card it has the keys as its editing begins (Tab, a click, the card opening).
private final class LowCell: NSTextFieldCell {
    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        super.drawInterior(withFrame: frame.offsetBy(dx: 0, dy: view.isFlipped ? 1 : -1), in: view)
    }

    override func select(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: rect, in: view, editor: editor, delegate: delegate, start: start, length: length)
        tellCard(of: view)
    }
}

private final class LowSecureCell: NSSecureTextFieldCell {
    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        super.drawInterior(withFrame: frame.offsetBy(dx: 0, dy: view.isFlipped ? 1 : -1), in: view)
    }

    override func select(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
        super.select(withFrame: rect, in: view, editor: editor, delegate: delegate, start: start, length: length)
        tellCard(of: view)
    }
}

/// The card `view` is over is told the keys moved, once AppKit has given them (its first responder is the field's editor).
@MainActor
func tellCard(of view: NSView) {
    var card: NSView? = view
    while let at = card, !(at is CardView) { card = at.superview }
    guard let card = card as? CardView else { return }
    DispatchQueue.main.async { card.onFocusMoved?() }
}

/// Room at the end of a form's row, where SwiftUI left some after a control: no Tab stop, nothing for VoiceOver.
final class CanvasGap: CanvasControl {
    private let room: CGFloat
    init(width: CGFloat) {
        room = width
        super.init()
        spacingBefore = 0
    }
    override var intrinsicSize: CGSize { CGSize(width: room, height: 0) }
    override var acceptsFocus: Bool { false }
}

/// A form that scrolls (`CardRoot.scroller`): as SwiftUI's grouped `Form` in a card taller than its window, its sections
/// `inset` from the sides with `top` over the first and `bottom` under the last, cut to what is in sight, with a
/// trackpad's momentum and rubber band (`ScrollMotion`) and a knob for a second after a scroll. The fields over its rows
/// are in `fields`, a view cut to the same rectangle; what else the card lays over a row it places in `placed`.
@MainActor
final class FormScroller: Element {
    let form: CanvasForm
    var top: CGFloat = 20, bottom: CGFloat = 20, inset: CGFloat = 20
    let fields = ClippingView()
    var placed: (() -> Void)?
    private let motion = ScrollMotion(axis: .vertical)
    private var shownAt: CFTimeInterval = -10
    /// The height and the farthest scroll of the last placing.
    private var laidOut: (height: CGFloat, most: CGFloat)?

    init(_ form: CanvasForm) {
        self.form = form
        super.init(children: [form])
        motion.bouncesWhenContentFits = false
        motion.onStep = { [weak self] in self?.moved() }
    }

    var offset: CGFloat { motion.offset }
    private var formHeight: CGFloat { form.height(forWidth: max(frame.width - 2 * inset, 1)) }
    var maxOffset: CGFloat { max(0, top + formHeight + bottom - frame.height) }

    override func place(in rect: CGRect) {
        // The fields' view first: the form places its fields in it, from where it is.
        if let canvas, fields.superview != nil { fields.frame = canvas.convert(rect, to: fields.superview) }
        super.place(in: rect) // its frame (the form's is set again below)
        // Back within the ends only when the rows changed under it at the same height: SwiftUI lays the card out at
        // other heights on the way (all of it in sight), and a clamp there undid a scroll to Notes once back at its own.
        let now = (height: rect.height, most: maxOffset)
        if let was = laidOut, was.height == now.height, was.most != now.most, !motion.springing {
            motion.offset = min(max(motion.offset, 0), now.most)
        }
        laidOut = now
        form.place(in: CGRect(x: rect.minX + inset, y: rect.minY + top - motion.offset, width: rect.width - 2 * inset, height: formHeight))
        placed?()
    }

    private func moved() {
        canvas?.needsLayout = true
        setNeedsFrame()
    }

    override func paint(_ scene: inout SoltzCanvas.Scene, _ context: PaintContext) {
        scene.pushClip(frame)
        super.paint(&scene, context)
        if maxOffset > 0, NSScroller.preferredScrollerStyle == .legacy || CACurrentMediaTime() - shownAt < 1 { // ListElement's knob
            let track = frame.insetBy(dx: 0, dy: 2), length = max(track.height * frame.height / (frame.height + maxOffset), 24)
            let place = min(max(motion.offset / maxOffset, 0), 1)
            scene.shape(CGRect(x: frame.maxX - 9, y: track.minY + (track.height - length) * place, width: 7, height: length), radius: 3.5,
                        fill: context.isDark ? CanvasColor(r: 1, g: 1, b: 1, a: 0.45) : CanvasColor(r: 0, g: 0, b: 0, a: 0.4))
        }
        scene.popClip()
    }

    override func scroll(at point: CGPoint, event: NSEvent) -> Bool {
        guard frame.contains(point) else { return false }
        let before = motion.offset
        guard motion.scroll(event, maxOffset: maxOffset, length: frame.height, line: 24, canvas: canvas) else { return false }
        if motion.offset != before {
            shownAt = CACurrentMediaTime()
            let shown = shownAt
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { [weak self] in if self?.shownAt == shown { self?.setNeedsFrame() } }
        }
        moved()
        return true
    }

    /// What is out of sight is not hovered.
    override func hover(at point: CGPoint?) {
        super.hover(at: point.flatMap { frame.contains($0) ? $0 : nil })
    }

    /// `rect` (the canvas's) brought into sight, as a scroll view scrolls to a field Tab came to.
    func reveal(_ rect: CGRect) {
        var to = motion.offset
        if rect.minY < frame.minY + 8 { to -= frame.minY + 8 - rect.minY } else if rect.maxY > frame.maxY - 8 { to += rect.maxY - frame.maxY + 8 }
        to = min(max(to, 0), maxOffset)
        guard to != motion.offset else { return }
        motion.offset = to
        moved()
    }
}

/// A view that cuts what is in it to its bounds: the fields of a form that scrolls.
final class ClippingView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    /// Only its fields are clicked: the canvas under it has the rest.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
