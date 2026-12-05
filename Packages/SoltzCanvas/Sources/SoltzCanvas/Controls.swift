// SPDX-License-Identifier: AGPL-3.0-only
import AppKit

/// The form controls' look on the glass, as the system draws them at `.controlSize(.small)` in the cards, measured
/// (`controls-measured.md`): fills are an alpha of white in the dark appearance and of black in the light.
@MainActor
public enum ControlLook {
    /// A grouped form's section, and the line between its rows.
    /// Dark: 47 and 57 on the card's 41.5 (new-host-key.png at x 500, the old card), where 0.035 and 0.06 were 49 and 61.
    static let sectionFill = (dark: Float(0.026), light: Float(0.026)), separator = (dark: Float(0.048), light: Float(0.06))
    /// The bezel of a segmented control, a pop-up's chevron box, a stepper and a bordered button.
    static let bezel = (dark: Float(0.08), light: Float(0.08))
    /// A switch's track when off, a slider's unfilled track, a checkbox's box when off.
    static let track = (dark: Float(0.10), light: Float(0.10))
    /// A slider's tick marks; a stepper's chevrons, and the line between them; a segmented control's dividers.
    /// Tick dots 2 points round as NSSlider's, of its ink (some 1250 each at 2×): 1.5 points at 0.28 had 900.
    static let tick = (dark: Float(0.22), light: Float(0.20)), stepperInk = (dark: Float(0.85), light: Float(0.79))
    static let stepperDivider = (dark: Float(0.20), light: Float(0.20)), divider = (dark: Float(0.30), light: Float(0.20))
    /// What a press darkens (the system's ≈ α 0.05–0.1; not in the captures).
    static let pressed = (dark: Float(0.08), light: Float(0.06))
    /// A disabled control is drawn at this much of itself.
    static let disabledOpacity: Float = 0.5
    /// The focus ring under Full Keyboard Access: the accent, half strong, 3 points outside the control's shape.
    static let focusOpacity: Float = 0.5, focusWidth: CGFloat = 3
    /// Text on the glass, against its colour: a row's label as labelColor is, a footer's secondaryLabelColor a little
    /// stronger. Light fitted to the ink of the old cards' text summed (New Group's and Rename Group's label 0.929 of
    /// the old at 0.94, New Group's footer 0.805 at 0.83, in new-group-light.png and rename-group-light.png), not to a
    /// stroke's darkest pixel, which had made them lighter (44 and 132 on 225 in Settings).
    static func ink(_ context: PaintContext, secondary: Bool) -> Float {
        secondary ? (context.isDark ? 1.05 : 1.03) : (context.isDark ? 1 : 1.01)
    }

    /// The text of the cards' controls: 11 points (`Theme.body`).
    public static let font = NSFont.systemFont(ofSize: 11)
    /// How long a switch's knob takes to slide: the app's one motion, which the app sets from `Theme.motion` at launch
    /// (nil in test runs: no motion). None under Reduce Motion whatever it is.
    public static var motion: Double? = 0.3
    static var response: Double? { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : motion }

    static func fill(_ alpha: (dark: Float, light: Float), _ context: PaintContext) -> CanvasColor {
        context.isDark ? CanvasColor(r: 1, g: 1, b: 1, a: alpha.dark) : CanvasColor(r: 0, g: 0, b: 0, a: alpha.light)
    }

    static func pressedFill(_ context: PaintContext) -> CanvasColor {
        context.isDark ? CanvasColor(r: 1, g: 1, b: 1, a: pressed.dark) : CanvasColor(r: 0, g: 0, b: 0, a: pressed.light)
    }

    private static var texts: [String: TextLayout] = [:]

    /// `string` laid out once in `font` and `color`, kept for the next frame.
    static func text(_ string: String, font: NSFont = font, color: NSColor = .labelColor, width: CGFloat? = nil) -> TextLayout {
        let key = "\(string)\u{0}\(font.fontName)\u{0}\(font.pointSize)\u{0}\(color)\u{0}\(width ?? -1)"
        if let have = texts[key] { return have }
        if texts.count > 1000 { texts.removeAll(keepingCapacity: true) }
        let made = TextLayout(string, font: font, color: color, width: width, maxLines: width == nil ? 1 : 0)
        texts[key] = made
        return made
    }
}

/// A control drawn on the canvas, as a form has them: pressed by a click that comes up in it, by Space while it has the
/// keyboard's focus, and by VoiceOver. It follows its press wherever the pointer goes until the mouse comes up, as an
/// AppKit control tracks; disabled, it takes its clicks and does nothing, drawn at half its strength. The focus ring is
/// drawn round it while the canvas has the keys and Tab brought them to it (`CanvasView.keyStops`).
@MainActor
open class CanvasControl: Element {
    /// What VoiceOver calls it: its row's label in a form, unless it has one of its own.
    public var label = ""
    /// What VoiceOver says of it after its value: a two-line row's second line.
    public var help: String?
    /// Its tooltip (SwiftUI's `.help`): the canvas's while the pointer is over it, and let go of as it leaves (never
    /// another element's).
    public var toolTip: String?
    private var tipShown = false
    public var enabled = true {
        didSet { if enabled != oldValue { setNeedsFrame() } }
    }
    /// Its width when the host gives it one; nil, its own (AppKit's intrinsic size). A form stretches some: the hosts
    /// give them as measured (Settings' Theme segmented 177, New host's 141, its sliders 198, Line Height's track 165.5).
    public var width: CGFloat?
    /// The gap before it, from what is at its left in a form's row; nil, the row's `spacing`. The captures' gaps are
    /// uneven: pop-up to stepper 10 (after the pop-up's own 3.5), stepper to "11 pt" 4.5; "1×" to a track 4, the track
    /// to "2×" 4.5, "2×" to the value 12.
    public var spacingBefore: CGFloat?
    /// Its label (and help) came from its form's row, which gives a new one when the row's changes.
    var labelFromRow = false, helpFromRow = false
    public private(set) var hovered = false
    public internal(set) var pressed = false
    private var tracking = false

    public override init(children: [Element] = []) {
        super.init(children: children)
    }

    /// Its own size.
    open var intrinsicSize: CGSize { .zero }
    /// Its size as laid out: `width` if given.
    public var size: CGSize { CGSize(width: width ?? intrinsicSize.width, height: intrinsicSize.height) }
    /// Whether Tab stops at it, with Full Keyboard Access on.
    open var acceptsFocus: Bool { enabled }
    /// It has the keyboard's focus, and its ring is drawn.
    public var isFocused: Bool { canvas?.focusedControl === self }
    /// What it draws at: half when disabled.
    public var strength: Float { enabled ? 1 : ControlLook.disabledOpacity }

    // MARK: The mouse

    public override func mouseDown(at point: CGPoint, event: NSEvent) -> Bool {
        guard frame.contains(point) else { return false }
        guard enabled else { return true } // its click, and nothing done
        (tracking, pressed) = (true, true)
        setNeedsFrame()
        began(at: point, event: event)
        return true
    }

    public override func mouseDragged(at point: CGPoint, event: NSEvent) -> Bool {
        guard tracking else { return false }
        let inside = frame.contains(point)
        if inside != pressed {
            pressed = inside
            setNeedsFrame()
        }
        moved(to: point, event: event)
        return true
    }

    public override func mouseUp(at point: CGPoint, event: NSEvent) -> Bool {
        guard tracking else { return false }
        (tracking, pressed) = (false, false)
        setNeedsFrame()
        ended(at: point, inside: frame.contains(point), event: event)
        return true
    }

    /// The press is over without the mouse coming up to it: a menu it opened took the mouse.
    public func endTracking() {
        (tracking, pressed) = (false, false)
        setNeedsFrame()
    }

    public override func hover(at point: CGPoint?) {
        let now = point.map(frame.contains) ?? false
        if now != hovered {
            hovered = now
            setNeedsFrame()
            if let canvas, now, let toolTip {
                canvas.toolTip = toolTip
                tipShown = true
            } else if let canvas, tipShown {
                if canvas.toolTip == toolTip { canvas.toolTip = nil }
                tipShown = false
            }
        }
        super.hover(at: point)
    }

    /// The mouse went down in it.
    open func began(at point: CGPoint, event: NSEvent) {}
    /// It was dragged, in it or out of it.
    open func moved(to point: CGPoint, event: NSEvent) {}
    /// The mouse came up: in it, a click, which activates it.
    open func ended(at point: CGPoint, inside: Bool, event: NSEvent) {
        if inside { activate() }
    }

    /// Pressed: a click, Space, or VoiceOver.
    open func activate() {}

    /// A key while it has the focus: true when it took it. Space presses it.
    open override func key(_ event: NSEvent) -> Bool {
        guard enabled else { return false }
        if event.charactersIgnoringModifiers == " " {
            activate()
            return true
        }
        return false
    }

    /// Its focus ring round `shape`, rounded by `radius`, while it has the focus.
    public func paintFocus(_ shape: CGRect, radius: CGFloat, _ scene: inout Scene, _ context: PaintContext) {
        guard isFocused else { return }
        let width = ControlLook.focusWidth
        scene.shape(shape.insetBy(dx: -width, dy: -width), radius: radius + width,
                    border: context.color(.controlAccentColor).opacity(ControlLook.focusOpacity), width: width)
    }

    /// Text centred on `centerY`, its left edge at `x`, on a whole point as a form's label sits on its control.
    func paintText(_ text: TextLayout, x: CGFloat, centerY: CGFloat, opacity: Float, _ scene: inout Scene, _ context: PaintContext) {
        let top = (centerY - text.size.height / 2).rounded(.down)
        scene.text(text, at: CGPoint(x: (x * context.scale).rounded() / context.scale, y: top), cache: context.cache, scale: context.scale,
                   appearance: context.appearance, opacity: opacity)
    }

    // MARK: Accessibility: one element kept, so VoiceOver keeps its place, its frame, title and value read anew each time

    /// Its VoiceOver element, made: nil, none. Called again only when its enabled state (what it may do) has changed.
    open func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? { nil }
    /// What VoiceOver calls it: `label` (a title of its own when it has none).
    open var accessibilityTitle: String { label }
    /// Its value for VoiceOver now: a number for a switch or a slider, the chosen title of a pop-up.
    open var accessibilityValueNow: Any? { nil }
    /// What, changed, needs a new element (a segmented control's number of segments).
    open var accessibilityShape: Int { 0 }

    private var element: CanvasAccessibilityElement?
    private weak var elementView: NSView?
    private var elementMadeFor: (enabled: Bool, shape: Int) = (true, 0)

    /// Its element, made once and brought up to date: the one VoiceOver has its place on.
    public func keptAccessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        if element == nil || elementView !== view || elementMadeFor != (enabled, accessibilityShape) {
            element = accessibilityElement(in: view)
            (elementView, elementMadeFor) = (view, (enabled, accessibilityShape))
        } else if let element {
            refresh(element, in: view)
        }
        guard let element else { return nil }
        element.setAccessibilityFocused(isFocused)
        element.setAccessibilityHelp(help)
        return element
    }

    /// `element` brought up to date: where it is, what it is called, its value.
    open func refresh(_ element: CanvasAccessibilityElement, in view: NSView) {
        element.setAccessibilityFrameInParentSpace(accessibilityFrame(in: view))
        element.setAccessibilityLabel(accessibilityTitle)
        if let value = accessibilityValueNow { element.setAccessibilityValue(value) }
    }

    /// Its element as it is now, if one was made.
    var madeAccessibilityElement: CanvasAccessibilityElement? { element }

    /// Its value changed: its element has the new one, and VoiceOver is told.
    open func valueChanged() {
        setNeedsFrame()
        guard let element, let view = elementView else { return }
        refresh(element, in: view)
        NSAccessibility.post(element: element, notification: .valueChanged)
    }

    public override func accessibilityElements(in view: NSView) -> [Any] {
        keptAccessibilityElement(in: view).map { [$0] } ?? []
    }

    /// Its frame for VoiceOver.
    public func accessibilityFrame(in view: NSView) -> CGRect { CanvasAccessibilityElement.inParent(frame, of: view) }
}

/// Words on the canvas: a value beside a control ("11 pt", "1×"), its label's grey or the label's own colour.
@MainActor
public final class CanvasLabel: CanvasControl {
    public var text: String { didSet { if text != oldValue { valueChanged() } } }
    public var secondary: Bool
    /// Figures all as wide, so a value that changes does not move what is beside it.
    public var monospacedDigits = false
    /// Its size in points: 11, the cards' text; 10 as a slider's end labels ("1×", "2×") are.
    public var fontSize: CGFloat = 11

    public init(_ text: String, secondary: Bool = false, fontSize: CGFloat = 11) {
        (self.text, self.secondary, self.fontSize) = (text, secondary, fontSize)
        super.init()
    }

    private var laid: TextLayout {
        let font = monospacedDigits ? NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular) : NSFont.systemFont(ofSize: fontSize)
        return ControlLook.text(text, font: font, color: secondary ? .secondaryLabelColor : .labelColor)
    }

    public override var intrinsicSize: CGSize { CGSize(width: laid.size.width, height: laid.size.height) }
    public override var acceptsFocus: Bool { false }

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        paintText(laid, x: frame.maxX - laid.size.width, centerY: frame.midY,
                  opacity: ControlLook.ink(context, secondary: secondary) * strength, &scene, context)
    }

    public override var accessibilityTitle: String { text }

    public override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .staticText, label: text, press: nil)
    }
}

/// A switch (a `Toggle` in a grouped form): a track 44 by 20, the accent when on, its white knob sliding to the side.
@MainActor
public final class CanvasToggle: CanvasControl {
    public var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            knob.response = ControlLook.response
            knob.move(to: isOn ? 1 : 0, in: canvas)
            valueChanged()
        }
    }
    /// The user turned it on or off.
    public var onChange: ((Bool) -> Void)?
    /// Where the knob is, 0 at the left (off) to 1 at the right (on).
    private let knob: Spring<CGFloat>

    public init(isOn: Bool = false) {
        self.isOn = isOn
        knob = Spring(isOn ? 1 : 0)
        super.init()
        knob.onChange = { [weak self] _ in self?.setNeedsFrame() }
    }

    public override var intrinsicSize: CGSize { CGSize(width: 44, height: 20) }

    public override func activate() {
        isOn.toggle()
        onChange?(isOn)
    }

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        let track = CGRect(x: frame.minX, y: frame.midY - 10, width: 44, height: 20), on = Float(knob.value)
        scene.shape(track, radius: 10, fill: ControlLook.fill(ControlLook.track, context).opacity(strength))
        if on > 0 { scene.shape(track, radius: 10, fill: context.color(.controlAccentColor).opacity(on * strength)) }
        if pressed { scene.shape(track, radius: 10, fill: ControlLook.pressedFill(context)) }
        // The knob, 2.5 in from the track's ends and top, over its soft shadow.
        let knobRect = CGRect(x: track.minX + 2.5 + knob.value * (44 - 5 - 25), y: track.minY + 2.5, width: 25, height: 15)
        scene.shape(knobRect.insetBy(dx: -1.5, dy: -1.5).offsetBy(dx: 0, dy: 0.5), radius: 9, fill: CanvasColor(r: 0, g: 0, b: 0, a: 0.06 * strength))
        scene.shape(knobRect.offsetBy(dx: 0, dy: 0.5), radius: 7.5, fill: CanvasColor(r: 0, g: 0, b: 0, a: 0.08 * strength))
        scene.shape(knobRect, radius: 7.5, fill: CanvasColor(r: 1, g: 1, b: 1, a: strength))
        paintFocus(track, radius: 10, &scene, context)
    }

    public override var accessibilityValueNow: Any? { NSNumber(value: isOn ? 1 : 0) }

    public override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .checkBox, subrole: .switch, label: accessibilityTitle,
                                   value: accessibilityValueNow, enabled: enabled, press: { [weak self] in self?.activate() })
    }
}

/// A checkbox (a `Toggle` outside a form): a box 14 square, the accent with a white tick when on, its title beside it.
/// A click on the title checks it too.
@MainActor
public final class CanvasCheckbox: CanvasControl {
    public var title: String { didSet { valueChanged() } }
    public var isOn: Bool { didSet { if isOn != oldValue { valueChanged() } } }
    /// Neither on nor off, as AppKit's mixed state: the items it stands for disagree (a dash in the accent). A click
    /// turns it on.
    public var mixed = false { didSet { if mixed != oldValue { valueChanged() } } }
    public var onChange: ((Bool) -> Void)?

    /// Small, as the cards' (a sheet with `.glassSheet()`); regular as a plain sheet's (the copy conflict's Apply to All):
    /// its box 2 points taller and its title 13 points (copy-conflict.png: box ink 12 tall for 10, title 13 for 11).
    public var controlSize: NSControl.ControlSize = .small { didSet { valueChanged() } }

    public init(_ title: String, isOn: Bool = false, controlSize: NSControl.ControlSize = .small) {
        (self.title, self.isOn, self.controlSize) = (title, isOn, controlSize)
        super.init()
    }

    private var regular: Bool { controlSize == .regular || controlSize == .large }
    private var side: CGFloat { regular ? 16 : 14 }
    private var gap: CGFloat { regular ? 6 : 5 }
    private var laid: TextLayout { ControlLook.text(title, font: regular ? .systemFont(ofSize: 13) : ControlLook.font) }
    public override var intrinsicSize: CGSize {
        CGSize(width: title.isEmpty ? side : side + gap + laid.size.width, height: max(side, laid.size.height))
    }

    public override func activate() {
        if mixed { (mixed, isOn) = (false, true) } else { isOn.toggle() }
        onChange?(isOn)
    }

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        let radius = side / 4, filled = isOn || mixed
        let box = CGRect(x: frame.minX, y: (frame.midY - side / 2).rounded(.down), width: side, height: side)
        scene.shape(box, radius: radius, fill: (filled ? context.color(.controlAccentColor) : ControlLook.fill(ControlLook.track, context)).opacity(strength))
        if pressed { scene.shape(box, radius: radius, fill: ControlLook.pressedFill(context)) }
        if mixed {
            scene.symbol("minus", center: CGPoint(x: box.midX, y: box.midY), size: regular ? 10.5 : 9, weight: .bold,
                         color: CanvasColor(r: 1, g: 1, b: 1, a: strength), cache: context.cache, scale: context.scale)
        } else if isOn {
            scene.symbol("checkmark", center: CGPoint(x: box.midX, y: box.midY), size: regular ? 10.5 : 9, weight: .bold,
                         color: CanvasColor(r: 1, g: 1, b: 1, a: strength), cache: context.cache, scale: context.scale)
        }
        if !title.isEmpty {
            paintText(laid, x: box.maxX + gap, centerY: box.midY, opacity: ControlLook.ink(context, secondary: false) * strength, &scene, context)
        }
        paintFocus(box, radius: radius, &scene, context)
    }

    public override var accessibilityTitle: String { label.isEmpty ? title : label }
    public override var accessibilityValueNow: Any? { NSNumber(value: mixed ? 2 : isOn ? 1 : 0) }

    public override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .checkBox, label: accessibilityTitle,
                                   value: accessibilityValueNow, enabled: enabled, press: { [weak self] in self?.activate() })
    }
}

/// A segmented control (`.pickerStyle(.segmented)`): 20 tall, segments of one width, the chosen one the accent with its
/// label white; the host gives it the width a form stretches it to (Settings' Theme 177, New host's 141). With the
/// focus, as AppKit's: the arrows move a focus among the segments (its ring round that one) and Space chooses it.
/// VoiceOver reads a group of radio buttons.
@MainActor
public final class CanvasSegmented: CanvasControl {
    public var segments: [String] { didSet { valueChanged() } }
    public var selectedIndex: Int {
        didSet {
            guard selectedIndex != oldValue else { return }
            focusedSegment = selectedIndex
            valueChanged()
        }
    }
    public var onChange: ((Int) -> Void)?
    private var pressedSegment: Int?
    /// The segment the keyboard's focus is on, within the control's.
    public private(set) var focusedSegment: Int?

    public init(_ segments: [String], selectedIndex: Int = 0) {
        (self.segments, self.selectedIndex) = (segments, selectedIndex)
        super.init()
    }

    public override var intrinsicSize: CGSize {
        // As SwiftUI sizes one: each segment the widest title and 20, up to the half point (Settings' System/Light/Dark
        // 3 × 59, New Host's Password/Key 2 × 70.5; Private Key's 79 is half a point over SwiftUI's 78.75).
        let widest = segments.map { ControlLook.text($0).advance }.max() ?? 0
        return CGSize(width: CGFloat(segments.count) * TextLayout.pixel(widest + 20, scale: 2), height: 20)
    }

    /// Segment `index`'s rectangle.
    public func rect(ofSegment index: Int) -> CGRect {
        let each = frame.width / CGFloat(max(segments.count, 1))
        return CGRect(x: frame.minX + CGFloat(index) * each, y: frame.midY - 10, width: each, height: 20)
    }

    private func segment(at point: CGPoint) -> Int? {
        segments.indices.first { rect(ofSegment: $0).contains(point) }
    }

    private func choose(_ index: Int) {
        guard segments.indices.contains(index), index != selectedIndex else { return }
        selectedIndex = index
        onChange?(index)
    }

    public override func began(at point: CGPoint, event: NSEvent) { pressedSegment = segment(at: point) }

    public override func ended(at point: CGPoint, inside: Bool, event: NSEvent) {
        defer { pressedSegment = nil }
        if let pressedSegment, segment(at: point) == pressedSegment { choose(pressedSegment) }
    }

    /// Space: the segment with the focus chosen.
    public override func activate() { choose(focusedSegment ?? selectedIndex) }

    public override func key(_ event: NSEvent) -> Bool {
        guard enabled, !segments.isEmpty else { return false }
        let at = focusedSegment ?? selectedIndex
        switch event.specialKey {
        case .leftArrow?: focusedSegment = max(at - 1, 0)
        case .rightArrow?: focusedSegment = min(at + 1, segments.count - 1)
        default: return super.key(event)
        }
        setNeedsFrame()
        return true
    }

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        let track = CGRect(x: frame.minX, y: frame.midY - 10, width: frame.width, height: 20)
        scene.shape(track, radius: 6, fill: ControlLook.fill(ControlLook.bezel, context).opacity(strength))
        for index in segments.indices {
            let rect = rect(ofSegment: index), chosen = index == selectedIndex
            if chosen { scene.shape(rect, radius: 6, fill: context.color(.controlAccentColor).opacity(strength)) }
            if pressed, pressedSegment == index { scene.shape(rect, radius: 6, fill: ControlLook.pressedFill(context)) }
            // A divider between two unchosen segments.
            if index > 0, !chosen, index - 1 != selectedIndex {
                scene.shape(CGRect(x: rect.minX - 0.5, y: rect.midY - 6, width: 1, height: 12),
                            fill: ControlLook.fill(ControlLook.divider, context).opacity(strength))
            }
            let text = ControlLook.text(segments[index], color: chosen ? .white : .labelColor)
            paintText(text, x: rect.midX - text.size.width / 2, centerY: rect.midY,
                      opacity: (chosen ? 1 : ControlLook.ink(context, secondary: false)) * strength, &scene, context)
        }
        let ringed = segments.indices.contains(focusedSegment ?? selectedIndex) ? rect(ofSegment: focusedSegment ?? selectedIndex) : track
        paintFocus(ringed, radius: 6, &scene, context)
    }

    public override var accessibilityShape: Int { segments.count }

    public override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        let group = CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .radioGroup, label: accessibilityTitle,
                                               enabled: enabled, press: nil)
        group.setAccessibilityChildren(segments.indices.map { index in
            CanvasAccessibilityElement(view: view, parent: group, frame: .zero, role: .radioButton, label: segments[index], enabled: enabled,
                                       press: { [weak self] in self?.choose(index) })
        })
        refresh(group, in: view)
        return group
    }

    /// The group, and each segment: its frame in the group's, its title, whether it is the one chosen.
    public override func refresh(_ element: CanvasAccessibilityElement, in view: NSView) {
        super.refresh(element, in: view)
        let group = accessibilityFrame(in: view)
        for (index, radio) in (element.accessibilityChildren() as? [CanvasAccessibilityElement] ?? []).enumerated() where segments.indices.contains(index) {
            radio.setAccessibilityFrameInParentSpace(CanvasAccessibilityElement.inParent(rect(ofSegment: index), of: view)
                .offsetBy(dx: -group.minX, dy: -group.minY))
            radio.setAccessibilityLabel(segments[index])
            radio.setAccessibilityValue(NSNumber(value: index == selectedIndex ? 1 : 0))
            radio.setAccessibilitySelected(index == selectedIndex)
        }
    }
}

/// A pop-up button (a menu `Picker` in a grouped form): the chosen title, then a box 16 by 20 with the up and down
/// chevrons. It opens the system's menu as the mouse goes down, the chosen item over it and ticked.
@MainActor
public final class CanvasPopUp: CanvasControl {
    public enum Item: Equatable, Sendable {
        case title(String), separator, header(String)
    }

    public var items: [Item] { didSet { valueChanged() } }
    /// The index in `items` of the chosen title.
    public var selectedIndex: Int { didSet { if selectedIndex != oldValue { valueChanged() } } }
    public var onChange: ((Int) -> Void)?
    private let target = MenuTarget()

    public init(_ items: [Item], selectedIndex: Int = 0) {
        (self.items, self.selectedIndex) = (items, selectedIndex)
        super.init()
        target.chose = { [weak self] index in self?.choose(index) }
    }

    /// The chosen item's title.
    public var title: String {
        guard items.indices.contains(selectedIndex), case .title(let title) = items[selectedIndex] else { return "" }
        return title
    }

    /// The box is 3.5 in from the control's right edge, as a pop-up button's frame has it.
    static let gap: CGFloat = 10.5, box = CGSize(width: 16, height: 20), margin: CGFloat = 3.5
    /// How far the hover's bezel reaches left of the title: 10.5 (host-editor-key.png: its left edge 11 points before the
    /// title's first ink; its fill the bezel's, 63 on the section's 47).
    static let hoverLead: CGFloat = 10.5

    public override var intrinsicSize: CGSize {
        CGSize(width: (ControlLook.text(title).size.width + Self.gap + Self.box.width + Self.margin).rounded(.up), height: 20)
    }

    private func choose(_ index: Int) {
        guard index != selectedIndex else { return }
        selectedIndex = index
        onChange?(index)
    }

    /// The menu it opens: its titles (the chosen one ticked), separators and headers. Public for a check that chooses
    /// as a user does, without the menu's tracking loop (`performActionForItem(at:)`).
    public func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.font = .menuFont(ofSize: 11) // a small control's menu
        for (index, item) in items.enumerated() {
            switch item {
            case .title(let title):
                let one = NSMenuItem(title: title, action: #selector(MenuTarget.choose(_:)), keyEquivalent: "")
                (one.target, one.tag, one.state) = (target, index, index == selectedIndex ? .on : .off)
                menu.addItem(one)
            case .separator: menu.addItem(.separator())
            case .header(let title): menu.addItem(.sectionHeader(title: title))
            }
        }
        return menu
    }

    /// Where its title is drawn: what the chosen item is put over.
    var titleOrigin: CGPoint {
        CGPoint(x: frame.minX, y: (frame.midY - ControlLook.text(title).size.height / 2).rounded(.down))
    }

    /// Opens its menu, the chosen item over the title, as a pop-up button opens its own.
    public func openMenu() {
        guard let canvas else { return }
        let menu = makeMenu()
        menu.popUp(positioning: menu.items.first { $0.tag == selectedIndex && $0.action != nil }, at: titleOrigin, in: canvas)
    }

    public override func began(at point: CGPoint, event: NSEvent) {
        openMenu() // as the mouse goes down; the menu took the mouse until it closed
        endTracking()
    }

    public override func activate() { openMenu() }

    public override func key(_ event: NSEvent) -> Bool {
        guard enabled else { return false }
        if event.specialKey == .downArrow || event.specialKey == .upArrow {
            openMenu()
            return true
        }
        return super.key(event)
    }

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        let box = CGRect(x: frame.maxX - Self.margin - Self.box.width, y: frame.midY - 10, width: Self.box.width, height: Self.box.height)
        if hovered, enabled { // under the pointer, the whole bezel round its title and its box, as macOS 27's pop-up draws it
            scene.shape(CGRect(x: frame.minX - Self.hoverLead, y: box.minY, width: box.maxX - frame.minX + Self.hoverLead, height: box.height),
                        radius: 5, fill: ControlLook.fill(ControlLook.bezel, context))
        }
        paintText(ControlLook.text(title), x: frame.minX, centerY: frame.midY, opacity: ControlLook.ink(context, secondary: false) * strength,
                  &scene, context)
        scene.shape(box, radius: 5, fill: ControlLook.fill(ControlLook.bezel, context).opacity(strength))
        if pressed { scene.shape(box, radius: 5, fill: ControlLook.pressedFill(context)) }
        // 8.5: at 8 it was 6 wide for the old 6.5, and 0.85 of its ink.
        scene.symbol("chevron.up.chevron.down", center: CGPoint(x: box.midX, y: box.midY), size: 8.5, weight: .semibold,
                     color: context.color(.labelColor).opacity(strength), cache: context.cache, scale: context.scale)
        paintFocus(box, radius: 5, &scene, context)
    }

    public override var accessibilityValueNow: Any? { title }

    public override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .popUpButton, label: accessibilityTitle, value: title,
                                   enabled: enabled, press: { [weak self] in self?.openMenu() })
    }
}

/// A pull-down button (`Menu("Add Jump Host")`): bordered, 20 tall, its title then a chevron down; opens the host's menu
/// under it.
@MainActor
public final class CanvasPullDown: CanvasControl {
    public var title: String { didSet { setNeedsFrame() } }
    public var menu: () -> NSMenu?

    public init(_ title: String, menu: @escaping () -> NSMenu?) {
        (self.title, self.menu) = (title, menu)
        super.init()
    }

    public override var intrinsicSize: CGSize { CGSize(width: (8 + ControlLook.text(title).size.width + 5 + 8 + 7).rounded(.up), height: 20) }

    public func openMenu() {
        guard let canvas, let menu = menu() else { return }
        menu.popUp(positioning: nil, at: CGPoint(x: frame.minX, y: frame.maxY + 2), in: canvas)
    }

    public override func began(at point: CGPoint, event: NSEvent) {
        openMenu()
        endTracking()
    }

    public override func activate() { openMenu() }

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        let bezel = CGRect(x: frame.minX, y: frame.midY - 10, width: frame.width, height: 20)
        scene.shape(bezel, radius: 5, fill: ControlLook.fill(ControlLook.bezel, context).opacity(strength))
        if pressed { scene.shape(bezel, radius: 5, fill: ControlLook.pressedFill(context)) }
        paintText(ControlLook.text(title), x: bezel.minX + 8, centerY: bezel.midY, opacity: ControlLook.ink(context, secondary: false) * strength,
                  &scene, context)
        scene.symbol("chevron.down", center: CGPoint(x: bezel.maxX - 11, y: bezel.midY), size: 8, weight: .semibold,
                     color: context.color(.labelColor).opacity(strength), cache: context.cache, scale: context.scale)
        paintFocus(bezel, radius: 5, &scene, context)
    }

    public override var accessibilityTitle: String { label.isEmpty ? title : label }

    public override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .menuButton, label: accessibilityTitle,
                                   enabled: enabled, press: { [weak self] in self?.openMenu() })
    }
}

/// A stepper: 17 by 20, its top half adds a step and its bottom half takes one away; held, it steps again after half a
/// second and then every twentieth, as the system's does. The up and down arrows step it while it has the focus.
@MainActor
public final class CanvasStepper: CanvasControl {
    public var value: Double { didSet { if value != oldValue { valueChanged() } } }
    public var minValue: Double, maxValue: Double, step: Double
    public var onChange: ((Double) -> Void)?
    private var pressedUp: Bool?
    private var repeats = 0

    public init(value: Double, in range: ClosedRange<Double>, step: Double = 1) {
        (self.value, minValue, maxValue, self.step) = (value, range.lowerBound, range.upperBound, step)
        super.init()
    }

    public override var intrinsicSize: CGSize { CGSize(width: 17, height: 20) }
    public override var accessibilityValueNow: Any? { NSNumber(value: value) }

    /// One step up (or down), within its range: told only when it changed.
    public func stepBy(_ up: Bool) {
        let next = min(max(value + (up ? step : -step), minValue), maxValue)
        guard next != value else { return }
        value = next
        onChange?(next)
    }

    private var box: CGRect { CGRect(x: frame.minX, y: frame.midY - 10, width: 17, height: 20) }

    public override func began(at point: CGPoint, event: NSEvent) {
        let up = point.y < box.midY
        pressedUp = up
        stepBy(up)
        repeats += 1
        again(up, generation: repeats, after: 0.5)
    }

    /// Held: a step again after `delay`, then every twentieth of a second, while the same press lasts in that half.
    private func again(_ up: Bool, generation: Int, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.repeats == generation, self.pressedUp == up, self.pressed else { return }
                self.stepBy(up)
                self.again(up, generation: generation, after: 0.05)
            }
        }
    }

    public override func ended(at point: CGPoint, inside: Bool, event: NSEvent) {
        pressedUp = nil
        repeats += 1 // stops the repeat
    }

    public override func activate() { stepBy(true) }

    public override func key(_ event: NSEvent) -> Bool {
        guard enabled else { return false }
        switch event.specialKey {
        case .upArrow?: stepBy(true); return true
        case .downArrow?: stepBy(false); return true
        default: return super.key(event)
        }
    }

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        let box = box
        scene.shape(box, radius: 5, fill: ControlLook.fill(ControlLook.bezel, context).opacity(strength))
        if pressed, let pressedUp {
            let half = CGRect(x: box.minX, y: pressedUp ? box.minY : box.midY, width: box.width, height: box.height / 2)
            scene.pushClip(half)
            scene.shape(box, radius: 5, fill: ControlLook.pressedFill(context))
            scene.popClip()
        }
        // As NSStepper's small one in Settings (settings.png): a divider 11 wide, its arrows 9 × 5.5 and 85% white in
        // dark, 5 above and below the middle (they were 5.5 × 3, of 0.58, and 0.63 of its ink).
        scene.shape(CGRect(x: box.minX + 3, y: box.midY - 0.5, width: box.width - 6, height: 1),
                    fill: ControlLook.fill(ControlLook.stepperDivider, context).opacity(strength))
        let ink = ControlLook.fill(ControlLook.stepperInk, context).opacity(strength)
        scene.symbol("chevron.up", center: CGPoint(x: box.minX + 8.5, y: box.minY + 4.75), size: 10, weight: .bold, color: ink,
                     cache: context.cache, scale: context.scale, monochrome: true)
        scene.symbol("chevron.down", center: CGPoint(x: box.minX + 8.5, y: box.minY + 14.75), size: 10, weight: .bold, color: ink,
                     cache: context.cache, scale: context.scale, monochrome: true)
        paintFocus(box, radius: 5, &scene, context)
    }

    public override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        let element = CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .incrementor, label: accessibilityTitle,
                                                 value: accessibilityValueNow, enabled: enabled, press: nil,
                                                 increment: { [weak self] in self?.stepBy(true) }, decrement: { [weak self] in self?.stepBy(false) })
        element.setAccessibilityMinValue(NSNumber(value: minValue))
        element.setAccessibilityMaxValue(NSNumber(value: maxValue))
        return element
    }
}

/// A slider (its width the host's: Settings' sliders 198, Line Height's track 165.5): a track 4 tall, the accent up to
/// its knob, a white knob 17 by 13; with `ticks`, a knob 10 by 17 standing
/// up and a dot under the track for each step. A click on the track takes the knob there, and it follows the drag,
/// telling each step; the arrows move it by a step (a twentieth of its range when it has none).
@MainActor
public final class CanvasSlider: CanvasControl {
    public var value: Double { didSet { if value != oldValue { valueChanged() } } }
    public var minValue: Double, maxValue: Double
    /// Values it snaps to, from `minValue`; nil, any.
    public var step: Double?
    /// A dot for each step under the track.
    public var ticks: Bool
    public var onChange: ((Double) -> Void)?

    public init(value: Double, in range: ClosedRange<Double> = 0...1, step: Double? = nil, ticks: Bool = false) {
        (self.value, minValue, maxValue, self.step, self.ticks) = (value, range.lowerBound, range.upperBound, step, ticks)
        super.init()
    }

    public override var intrinsicSize: CGSize { CGSize(width: 160, height: 20) }
    public override var accessibilityValueNow: Any? { NSNumber(value: value) }

    /// The track, 4 tall, centred 10 below the control's top.
    var track: CGRect { CGRect(x: frame.minX, y: frame.minY + 8, width: frame.width, height: 4) }
    /// The knob's slot along the track: as wide as the knob, so it ends at the track's ends.
    private var slot: CGFloat { ticks && step != nil ? 10 : 18 }
    private var fraction: CGFloat { maxValue > minValue ? CGFloat((value - minValue) / (maxValue - minValue)) : 0 }
    /// The knob's centre along the track.
    var knobX: CGFloat { track.minX + slot / 2 + fraction * (track.width - slot) }

    /// `value` snapped to a step and kept in range.
    private func snapped(_ value: Double) -> Double {
        var value = min(max(value, minValue), maxValue)
        if let step, step > 0 { value = minValue + ((value - minValue) / step).rounded() * step }
        return min(max(value, minValue), maxValue)
    }

    private func set(_ new: Double) {
        let new = snapped(new)
        guard new != value else { return }
        value = new
        onChange?(new)
    }

    private func value(at point: CGPoint) -> Double {
        let along = (point.x - track.minX - slot / 2) / max(track.width - slot, 1)
        return minValue + Double(min(max(along, 0), 1)) * (maxValue - minValue)
    }

    public override func began(at point: CGPoint, event: NSEvent) { set(value(at: point)) }
    public override func moved(to point: CGPoint, event: NSEvent) { set(value(at: point)) }
    public override func ended(at point: CGPoint, inside: Bool, event: NSEvent) {}

    /// One step up or down: a twentieth of the range without a step.
    public func stepBy(_ up: Bool) {
        let amount = step ?? (maxValue - minValue) / 20
        set(value + (up ? amount : -amount))
    }

    public override func key(_ event: NSEvent) -> Bool {
        guard enabled else { return false }
        switch event.specialKey {
        case .rightArrow?, .upArrow?: stepBy(true); return true
        case .leftArrow?, .downArrow?: stepBy(false); return true
        default: return false
        }
    }

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        let track = track, x = knobX
        scene.shape(track, radius: 2, fill: ControlLook.fill(ControlLook.track, context).opacity(strength))
        scene.shape(CGRect(x: track.minX, y: track.minY, width: x - track.minX, height: 4), radius: 2,
                    fill: context.color(.controlAccentColor).opacity(strength))
        if ticks, let step, step > 0, maxValue > minValue {
            let count = Int(((maxValue - minValue) / step).rounded()) + 1, dot = ControlLook.fill(ControlLook.tick, context).opacity(strength)
            for index in 0..<count {
                let at = track.minX + slot / 2 + CGFloat(index) / CGFloat(max(count - 1, 1)) * (track.width - slot)
                scene.shape(CGRect(x: at - 1, y: track.midY + 6 - 1, width: 2, height: 2), radius: 1, fill: dot)
            }
        }
        let knob = ticks && step != nil ? CGSize(width: 10, height: 17) : CGSize(width: 17, height: 13)
        let rect = CGRect(x: x - knob.width / 2, y: track.midY - knob.height / 2, width: knob.width, height: knob.height)
        let radius = min(knob.width, knob.height) / 2
        scene.shape(rect.insetBy(dx: -1, dy: -1).offsetBy(dx: 0, dy: 0.5), radius: radius + 1,
                    fill: CanvasColor(r: 0, g: 0, b: 0, a: (context.isDark ? 0.10 : 0.16) * strength))
        scene.shape(rect, radius: radius, fill: CanvasColor(r: 1, g: 1, b: 1, a: strength))
        if pressed { scene.shape(rect, radius: radius, fill: CanvasColor(r: 0, g: 0, b: 0, a: 0.06)) }
        paintFocus(rect, radius: radius, &scene, context)
    }

    public override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        let element = CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .slider, label: accessibilityTitle,
                                                 value: accessibilityValueNow, enabled: enabled, press: nil,
                                                 increment: { [weak self] in self?.stepBy(true) }, decrement: { [weak self] in self?.stepBy(false) })
        element.setAccessibilityMinValue(NSNumber(value: minValue))
        element.setAccessibilityMaxValue(NSNumber(value: maxValue))
        return element
    }
}

/// A bordered push button (a `Button` in a form or a dialog): 20 tall, its title and 10 either side; the default one
/// the accent with its title white.
@MainActor
public final class CanvasButton: CanvasControl {
    public var title: String { didSet { setNeedsFrame() } }
    /// The default (Return) button.
    public var isDefault = false { didSet { setNeedsFrame() } }
    public var onPress: (() -> Void)?

    public init(_ title: String, onPress: (() -> Void)? = nil) {
        (self.title, self.onPress) = (title, onPress)
        super.init()
    }

    public override var intrinsicSize: CGSize { CGSize(width: (ControlLook.text(title).size.width + 20).rounded(.up), height: 20) }

    public override func activate() { onPress?() }

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        let bezel = CGRect(x: frame.minX, y: frame.midY - 10, width: frame.width, height: 20)
        let fill = isDefault ? context.color(.controlAccentColor) : ControlLook.fill(ControlLook.bezel, context)
        scene.shape(bezel, radius: 5, fill: fill.opacity(strength))
        if pressed { scene.shape(bezel, radius: 5, fill: isDefault ? CanvasColor(r: 0, g: 0, b: 0, a: 0.15) : ControlLook.pressedFill(context)) }
        let text = ControlLook.text(title, color: isDefault ? .white : .labelColor)
        paintText(text, x: bezel.midX - text.size.width / 2, centerY: bezel.midY,
                  opacity: (isDefault ? 1 : ControlLook.ink(context, secondary: false)) * strength, &scene, context)
        paintFocus(bezel, radius: 5, &scene, context)
    }

    public override var accessibilityTitle: String { label.isEmpty ? title : label }

    public override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .button, label: accessibilityTitle,
                                   enabled: enabled, press: { [weak self] in self?.activate() })
    }
}

/// What a menu's items are sent to: the index of the one chosen.
@MainActor
final class MenuTarget: NSObject {
    var chose: (Int) -> Void = { _ in }
    @objc func choose(_ item: NSMenuItem) { chose(item.tag) }
}

/// A thin progress bar, as SwiftUI's linear `ProgressView` at `.controlSize(.mini)` tinted `.primary` draws one: a track
/// 6 points tall with a hairline above and below, and the done part a capsule in the label's colour, never narrower than
/// it is tall. Indeterminate (`fraction` nil), a segment runs out of one end and back from the other as AppKit's does
/// (`segment(at:width:)`); it marks the scene as
/// moving (`Scene.animates`), so its canvas draws again while it is in sight, and stands still under Reduce Motion.
/// Measured on 35 (dark) and 239 (light) at 2×: the track 52 and 225, its hairlines 60 and 209, the fill 224 and 34.
@MainActor
public enum ProgressBar {
    public static let height: CGFloat = 6

    /// `onGlass`: on a card's glass, whose vibrancy changes SwiftUI's colours (the transfers card, files-transfer.png):
    /// the fill 235 on 46 in dark, black at half strength in light (114 on 240), the track a hair lighter than the card.
    public static func paint(in rect: CGRect, fraction: Double?, _ scene: inout Scene, _ context: PaintContext,
                             time: CFTimeInterval = CACurrentMediaTime(), onGlass: Bool = false) {
        let dark = context.isDark
        let track = CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height)
        let trackFill = switch (dark, onGlass) {
        case (true, false): CanvasColor(r: 1, g: 1, b: 1, a: 0.077)
        case (false, false): CanvasColor(r: 0, g: 0, b: 0, a: 0.059)
        case (true, true): CanvasColor(r: 1, g: 1, b: 1, a: 0.081) // 63 on 46
        case (false, true): CanvasColor(r: 1, g: 1, b: 1, a: 0.04) // 241 on 240
        }
        scene.shape(track, radius: height / 2, fill: trackFill)
        // The hairlines along its straight part, over the fill: the rounded ends read as the fill alone.
        let edge = switch (dark, onGlass) {
        case (true, false): CanvasColor(r: 1, g: 1, b: 1, a: 0.039)
        case (false, false): CanvasColor(r: 0, g: 0, b: 0, a: 0.071)
        case (true, true): CanvasColor(r: 1, g: 1, b: 1, a: 0.042) // 71 on the track's 63
        case (false, true): CanvasColor(r: 1, g: 1, b: 1, a: 0.07) // 242 on 241
        }
        let straight = track.insetBy(dx: height / 2, dy: 0)
        if straight.width > 0 {
            scene.shape(CGRect(x: straight.minX, y: track.minY, width: straight.width, height: 0.5), fill: edge)
            scene.shape(CGRect(x: straight.minX, y: track.maxY - 0.5, width: straight.width, height: 0.5), fill: edge)
        }
        let ink = switch (dark, onGlass) {
        case (true, false): CanvasColor(r: 224 / 255.0, g: 224 / 255.0, b: 224 / 255.0)
        case (false, false): CanvasColor(r: 34 / 255.0, g: 34 / 255.0, b: 34 / 255.0)
        case (true, true): CanvasColor(r: 235 / 255.0, g: 235 / 255.0, b: 235 / 255.0)
        case (false, true): CanvasColor(r: 0, g: 0, b: 0, a: 0.525) // 114 on 240
        }
        if let fraction {
            let width = max(CGFloat(min(max(fraction, 0), 1)) * track.width, height)
            scene.shape(CGRect(x: track.minX, y: track.minY, width: min(width, track.width), height: height), radius: height / 2, fill: ink)
            return
        }
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        scene.pushClip(track)
        if still { // standing: a third of the track in its middle
            let segment = track.width / 3
            scene.shape(CGRect(x: track.midX - segment / 2, y: track.minY, width: segment, height: height), radius: height / 2, fill: ink)
        } else if let (from, to) = segment(at: time, width: track.width) {
            scene.shape(CGRect(x: track.minX + from, y: track.minY, width: to - from, height: height), radius: height / 2, fill: ink)
        }
        scene.popClip()
        if !still { scene.animates = true }
    }

    /// The indeterminate segment at `time` on a track `width` long, from its start: nil while none shows. As AppKit's
    /// mini bar moves it (filmed at 2× in tracks of 300 and 150 points): out of one end, its front at 1000 points a
    /// second for 0.165 s and 600 after, its back from 0.125 s at 940, from 0.165 s at 1100 and from 0.202 s at 640, out of
    /// the far end; at
    /// 0.68 s a short bit (27 points) comes back at that end and shrinks to a dot by 0.83, which rests there until the
    /// half of `period` is over, and the next half goes back the other way.
    static func segment(at time: CFTimeInterval, width: CGFloat) -> (CGFloat, CGFloat)? {
        let half = period / 2
        let cycle = time.truncatingRemainder(dividingBy: period), back = cycle >= half
        let t = CGFloat(back ? cycle - half : cycle)
        let front = t < 0.165 ? 1000 * t : 165 + 600 * (t - 0.165)
        let rear = t < 0.125 ? 0 : t < 0.165 ? 940 * (t - 0.125) : t < 0.202 ? 37.6 + 1100 * (t - 0.165) : 78.3 + 640 * (t - 0.202)
        let dot = height
        var span: (CGFloat, CGFloat)?
        if rear < width {
            span = (rear, max(min(front, width), rear + dot))
        } else if t >= 0.68 { // back in at the far end: a bit, then a dot
            let length = t < 0.83 ? 27 - (27 - dot) * (t - 0.68) / 0.15 : dot
            span = (width - length, width)
        }
        guard let (from, to) = span else { return nil }
        return back ? (width - to, width - from) : (from, to)
    }

    /// How long the indeterminate segment takes to go across and back (filmed: 1.9 s, whatever the track's length).
    public static var period: CFTimeInterval = 1.9
}
