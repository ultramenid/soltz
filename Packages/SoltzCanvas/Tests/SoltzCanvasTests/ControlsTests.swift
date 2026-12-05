// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import SoltzCanvas
import Testing

private func mouse(_ type: NSEvent.EventType) -> NSEvent {
    NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                       eventNumber: 0, clickCount: 1, pressure: 1)!
}

private func key(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
}

private var space: NSEvent { key(" ", code: 49) }
private var tab: NSEvent { key("\t", code: 48) }
private var backTab: NSEvent { key("\u{19}", code: 48, flags: .shift) }
private var right: NSEvent { key(String(UnicodeScalar(NSRightArrowFunctionKey)!), code: 124) }
private var left: NSEvent { key(String(UnicodeScalar(NSLeftArrowFunctionKey)!), code: 123) }
private var up: NSEvent { key(String(UnicodeScalar(NSUpArrowFunctionKey)!), code: 126) }

/// A click that goes down and comes up at `point`.
@MainActor
private func click(_ element: Element, at point: CGPoint) {
    _ = element.mouseDown(at: point, event: mouse(.leftMouseDown))
    _ = element.mouseUp(at: point, event: mouse(.leftMouseUp))
}

/// `element` drawn alone, `size` points at 2 pixels a point, in the dark appearance (or the light) on a clear ground.
@MainActor
private func picture(_ element: Element, size: CGSize, dark: Bool = true) throws -> CGImage {
    let renderer = try #require(CanvasRenderer())
    var scene = Scene(size: size)
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    appearance.performAsCurrentDrawingAppearance {
        element.paint(&scene, PaintContext(cache: renderer.glyphs, scale: 2, appearance: appearance))
    }
    return try #require(renderer.image(scene, size: size, scale: 2))
}

/// The pixel at `point` (in points), its components 0 to 255, premultiplied.
private func pixel(_ image: CGImage, _ x: CGFloat, _ y: CGFloat) -> (r: Int, g: Int, b: Int, a: Int) {
    let data = image.dataProvider!.data! as Data
    let at = Int(y * 2) * image.bytesPerRow + Int(x * 2) * 4
    return (Int(data[at + 2]), Int(data[at + 1]), Int(data[at]), Int(data[at + 3]))
}

/// An alpha of 0 to 1 as stored, within a step either way.
private func near(_ value: Int, _ alpha: Float) -> Bool { abs(value - Int((alpha * 255).rounded())) <= 2 }

@MainActor
struct SwitchTests {
    @Test func itIsDrawnAsMeasuredOffAndOn() throws {
        let toggle = CanvasToggle()
        toggle.place(in: CGRect(origin: .zero, size: toggle.size))
        #expect(toggle.size == CGSize(width: 44, height: 20))
        var image = try picture(toggle, size: CGSize(width: 44, height: 20))
        #expect(near(pixel(image, 40, 10).a, 0.10)) // the track, white α 0.10
        #expect(pixel(image, 15, 10) == (255, 255, 255, 255)) // the knob, 25 by 15 from 2.5 in: white
        #expect(pixel(image, 29, 10).a < 40) // right of it, the track
        image = try picture(toggle, size: CGSize(width: 44, height: 20), dark: false)
        #expect(near(pixel(image, 40, 10).a, 0.10) && pixel(image, 40, 10).r == 0) // black α 0.10 in light
        toggle.isOn = true // no window: the knob is there at once
        image = try picture(toggle, size: CGSize(width: 44, height: 20))
        #expect(pixel(image, 35, 10) == (255, 255, 255, 255)) // the knob at the right: 16.5 to 41.5
        let accent = pixel(image, 5, 10)
        #expect(accent.a == 255 && accent.b > accent.r) // the accent, opaque
    }

    @Test func aClickSpaceAndVoiceOverTurnItAndDisabledItDoesNothing() throws {
        var told: [Bool] = []
        let toggle = CanvasToggle()
        toggle.onChange = { told.append($0) }
        toggle.place(in: CGRect(x: 0, y: 0, width: 44, height: 20))
        click(toggle, at: CGPoint(x: 10, y: 10))
        #expect(toggle.isOn && told == [true])
        // Pressed in it and let go outside: no change.
        _ = toggle.mouseDown(at: CGPoint(x: 10, y: 10), event: mouse(.leftMouseDown))
        #expect(toggle.pressed)
        _ = toggle.mouseDragged(at: CGPoint(x: 100, y: 10), event: mouse(.leftMouseDragged))
        #expect(!toggle.pressed)
        _ = toggle.mouseUp(at: CGPoint(x: 100, y: 10), event: mouse(.leftMouseUp))
        #expect(told == [true])
        #expect(toggle.key(space) && told == [true, false])
        toggle.label = "Reopen Agents"
        let element = try #require(toggle.accessibilityElements(in: NSView(frame: CGRect(x: 0, y: 0, width: 44, height: 20))).first as? CanvasAccessibilityElement)
        #expect(element.accessibilityRole() == .checkBox && element.accessibilitySubrole() == .switch)
        #expect(element.accessibilityLabel() == "Reopen Agents" && (element.accessibilityValue() as? NSNumber) == 0)
        #expect(element.accessibilityPerformPress() && told == [true, false, true])
        toggle.enabled = false
        click(toggle, at: CGPoint(x: 10, y: 10))
        #expect(!toggle.key(space) && told.count == 3)
        let disabled = try #require(toggle.accessibilityElements(in: NSView()).first as? CanvasAccessibilityElement)
        #expect(!disabled.isAccessibilityEnabled() && !disabled.accessibilityPerformPress())
    }
}

@MainActor
struct SegmentedTests {
    func control() -> CanvasSegmented {
        let control = CanvasSegmented(["System", "Light", "Dark"], selectedIndex: 1)
        control.width = 177 // as Settings' Theme: 59 each
        control.place(in: CGRect(x: 0, y: 0, width: 177, height: 20))
        return control
    }

    @Test func itIsDrawnAsMeasured() throws {
        let image = try picture(control(), size: CGSize(width: 177, height: 20))
        #expect(near(pixel(image, 20, 2).a, 0.08)) // the track, α 0.08, over an unchosen one
        let chosen = pixel(image, 62, 2)
        #expect(chosen.a == 255 && chosen.b > chosen.r) // the chosen, 59 to 118: the accent
        #expect(pixel(image, 0.5, 0.5).a < 10) // its corner: rounded
    }

    @Test func aClickTheArrowsAndVoiceOverChooseASegment() throws {
        let control = control()
        var told: [Int] = []
        control.onChange = { told.append($0) }
        click(control, at: CGPoint(x: 150, y: 10))
        #expect(control.selectedIndex == 2)
        _ = control.mouseDown(at: CGPoint(x: 10, y: 10), event: mouse(.leftMouseDown)) // down in one, up in another: none
        _ = control.mouseUp(at: CGPoint(x: 70, y: 10), event: mouse(.leftMouseUp))
        #expect(control.selectedIndex == 2)
        // The arrows move a focus among the segments, as AppKit's do, and Space chooses the one it is on.
        #expect(control.key(left) && control.focusedSegment == 1 && control.selectedIndex == 2)
        #expect(control.key(space) && control.selectedIndex == 1)
        #expect(control.key(right) && control.key(right) && control.key(right) && control.focusedSegment == 2) // no further
        #expect(control.key(space) && told == [2, 1, 2])
        control.label = "Theme"
        let group = try #require(control.accessibilityElements(in: NSView(frame: CGRect(x: 0, y: 0, width: 177, height: 20))).first as? CanvasAccessibilityElement)
        #expect(group.accessibilityRole() == .radioGroup && group.accessibilityLabel() == "Theme")
        let radios = try #require(group.accessibilityChildren() as? [CanvasAccessibilityElement])
        #expect(radios.map { $0.accessibilityLabel() } == ["System", "Light", "Dark"])
        #expect(radios.map { $0.accessibilityRole() } == [.radioButton, .radioButton, .radioButton])
        #expect((radios[2].accessibilityValue() as? NSNumber) == 1)
        #expect(radios[0].accessibilityFrameInParentSpace().minX == 0 && radios[1].accessibilityFrameInParentSpace().minX == 59)
        #expect(radios[0].accessibilityPerformPress() && control.selectedIndex == 0)
    }
}

@MainActor
struct PopUpTests {
    /// Under the pointer, a bezel round its title and its box, reaching left of the title; none otherwise.
    @Test func underThePointerItHasItsWholeBezel() throws {
        let popUp = CanvasPopUp([.title("Production")])
        popUp.place(in: CGRect(x: 20, y: 0, width: popUp.size.width, height: 20))
        let plain = try picture(popUp, size: CGSize(width: popUp.size.width + 30, height: 20))
        popUp.hover(at: CGPoint(x: 30, y: 10))
        let hovered = try picture(popUp, size: CGSize(width: popUp.size.width + 30, height: 20))
        #expect(pixel(plain, 10, 10).a == 0 && pixel(hovered, 10, 10).a > 0) // 10 points left of its title: in it
        #expect(pixel(hovered, 9, 10).a == 0) // 10.5 and more: not
        popUp.hover(at: nil)
    }

    @Test func itsMenuTicksTheChosenAndAChoiceIsTold() throws {
        let popUp = CanvasPopUp([.title("Default"), .separator, .header("Fixed Pitch"), .title("Menlo"), .title("Monaco")], selectedIndex: 3)
        var told: [Int] = []
        popUp.onChange = { told.append($0) }
        #expect(popUp.title == "Menlo")
        let menu = popUp.makeMenu()
        #expect(menu.items.map(\.title) == ["Default", "", "Fixed Pitch", "Menlo", "Monaco"])
        #expect(menu.items[1].isSeparatorItem && menu.items[2].isSectionHeader)
        #expect(menu.items[3].state == .on && menu.items[4].state == .off)
        _ = menu.performActionForItem(at: 4)
        #expect(told == [4] && popUp.title == "Monaco")
        let title = ControlLook.text("Monaco").size.width
        #expect(popUp.intrinsicSize == CGSize(width: (title + 10.5 + 16 + 3.5).rounded(.up), height: 20))
        popUp.place(in: CGRect(origin: .zero, size: popUp.size))
        let image = try picture(popUp, size: popUp.size)
        let box = popUp.size.width - 3.5 - 16
        #expect(near(pixel(image, box + 1.5, 10).a, 0.08)) // the chevron box, α 0.08, left of its chevron
        #expect(pixel(image, popUp.size.width - 1, 10).a == 0) // 3.5 of nothing after it
        popUp.label = "Font"
        let element = try #require(popUp.accessibilityElements(in: NSView()).first as? CanvasAccessibilityElement)
        #expect(element.accessibilityRole() == .popUpButton && element.accessibilityValue() as? String == "Monaco")
    }

    @Test func aPullDownIsAMenuButton() throws {
        let pullDown = CanvasPullDown("Add Jump Host") { NSMenu() }
        #expect(pullDown.intrinsicSize.height == 20)
        let element = try #require(pullDown.accessibilityElements(in: NSView()).first as? CanvasAccessibilityElement)
        #expect(element.accessibilityRole() == .menuButton && element.accessibilityLabel() == "Add Jump Host")
    }
}

@MainActor
struct StepperAndSliderTests {
    @Test func aStepperStepsByItsHalvesItsArrowsAndVoiceOverWithinItsRange() throws {
        let stepper = CanvasStepper(value: 11, in: 8...36)
        var told: [Double] = []
        stepper.onChange = { told.append($0) }
        stepper.place(in: CGRect(x: 0, y: 0, width: 17, height: 20))
        click(stepper, at: CGPoint(x: 8, y: 4))
        click(stepper, at: CGPoint(x: 8, y: 16))
        click(stepper, at: CGPoint(x: 8, y: 16))
        #expect(told == [12, 11, 10])
        #expect(stepper.key(up) && stepper.value == 11)
        stepper.value = 36
        #expect(stepper.key(up) && told.count == 4) // at its top: not told
        let element = try #require(stepper.accessibilityElements(in: NSView()).first as? CanvasAccessibilityElement)
        #expect(element.accessibilityRole() == .incrementor && (element.accessibilityMaxValue() as? NSNumber) == 36)
        #expect(element.accessibilityPerformDecrement() && stepper.value == 35)
        let image = try picture(stepper, size: CGSize(width: 17, height: 20))
        #expect(near(pixel(image, 1, 7).a, 0.08)) // its fill, α 0.08
        #expect(near(pixel(image, 8, 10).a, 0.08 + 0.20 * 0.92)) // the line across its middle, α 0.20 over it
    }

    @Test func aSliderFollowsTheDragEvenOutsideItsFormAndSnapsToItsStep() throws {
        let slider = CanvasSlider(value: 0, in: 0...1, step: 0.25)
        slider.width = 118
        var told: [Double] = []
        slider.onChange = { told.append($0) }
        let form = CanvasForm([.init(rows: [.init("Blur", accessories: [slider])])])
        form.place(in: CGRect(x: 0, y: 0, width: 200, height: 40))
        let track = slider.track
        #expect(track.width == 118 && slider.frame.maxX == 190) // at the trailing edge, 10 in
        _ = form.mouseDown(at: CGPoint(x: track.midX, y: track.midY), event: mouse(.leftMouseDown)) // the middle of the track
        #expect(slider.value == 0.5)
        _ = form.mouseDragged(at: CGPoint(x: 500, y: 300), event: mouse(.leftMouseDragged)) // far outside the form
        _ = form.mouseUp(at: CGPoint(x: 500, y: 300), event: mouse(.leftMouseUp))
        #expect(slider.value == 1 && told == [0.5, 1])
        #expect(slider.key(left) && slider.value == 0.75)
        let element = try #require(slider.accessibilityElements(in: NSView()).first as? CanvasAccessibilityElement)
        #expect(element.accessibilityRole() == .slider && element.accessibilityLabel() == "Blur" && (element.accessibilityValue() as? NSNumber) == 0.75)
        #expect(element.accessibilityPerformIncrement() && slider.value == 1)
    }

    @Test func aSliderIsDrawnAsMeasuredPlainAndWithTicks() throws {
        let plain = CanvasSlider(value: 0.5)
        plain.place(in: CGRect(x: 0, y: 0, width: 100, height: 20))
        var image = try picture(plain, size: CGSize(width: 100, height: 20))
        let filled = pixel(image, 5, 10)
        #expect(filled.a == 255 && filled.b > filled.r) // the accent, from the start to the knob
        #expect(near(pixel(image, 95, 10).a, 0.10)) // the rest of the track, α 0.10, 4 tall
        #expect(pixel(image, 95, 7.5).a == 0 && pixel(image, 95, 12.5).a == 0)
        #expect(pixel(image, 50, 10) == (255, 255, 255, 255)) // the knob in the middle
        let ticked = CanvasSlider(value: 2, in: 1...2, step: 0.25, ticks: true) // at its maximum
        ticked.place(in: CGRect(x: 0, y: 0, width: 100, height: 20))
        image = try picture(ticked, size: CGSize(width: 100, height: 20))
        #expect(pixel(image, 5, 16).a > 40) // the first tick, 6 under the track, from the knob's centre at the minimum
        #expect(pixel(image, 96, 10) == (255, 255, 255, 255)) // the knob 10 wide at the maximum: 90 to 100
        #expect(pixel(image, 50, 16).a > 40 && pixel(image, 50, 14).a == 0) // the middle tick, and nothing between
    }
}

@MainActor
struct CheckboxAndButtonTests {
    /// Regular, as a plain sheet's: its box 16 for 14, its title 13 points for 11, 6 after the box for 5.
    @Test func aRegularCheckboxIsLargerThanTheCardsSmallOne() {
        let small = CanvasCheckbox("Apply to All"), regular = CanvasCheckbox("Apply to All", controlSize: .regular)
        let title13 = ControlLook.text("Apply to All", font: .systemFont(ofSize: 13)), title11 = ControlLook.text("Apply to All")
        #expect(small.size == CGSize(width: 14 + 5 + title11.size.width, height: max(14, title11.size.height)))
        #expect(regular.size == CGSize(width: 16 + 6 + title13.size.width, height: max(16, title13.size.height)))
    }

    @Test func aCheckboxIsCheckedByItsBoxOrItsTitle() throws {
        let box = CanvasCheckbox("Apply to All")
        var told: [Bool] = []
        box.onChange = { told.append($0) }
        box.place(in: CGRect(origin: .zero, size: box.size))
        click(box, at: CGPoint(x: 7, y: 7))
        click(box, at: CGPoint(x: box.size.width - 2, y: 7))
        #expect(told == [true, false])
        #expect(box.key(space) && box.isOn)
        let image = try picture(box, size: box.size)
        let fill = pixel(image, 1.5, 7)
        #expect(fill.a == 255 && fill.b > fill.r) // checked: the accent
        let element = try #require(box.accessibilityElements(in: NSView()).first as? CanvasAccessibilityElement)
        #expect(element.accessibilityRole() == .checkBox && element.accessibilityLabel() == "Apply to All" && (element.accessibilityValue() as? NSNumber) == 1)
    }

    @Test func aBorderedButtonIsAsMeasuredAndPressedByAClickOrSpace() throws {
        var presses = 0
        let button = CanvasButton("Copy MCP Command") { presses += 1 }
        #expect(button.intrinsicSize == CGSize(width: (ControlLook.text("Copy MCP Command").size.width + 20).rounded(.up), height: 20))
        button.place(in: CGRect(origin: .zero, size: button.size))
        click(button, at: CGPoint(x: 5, y: 10))
        #expect(button.key(space) && presses == 2)
        let image = try picture(button, size: button.size, dark: false)
        #expect(near(pixel(image, 2, 10).a, 0.08) && pixel(image, 2, 10).r == 0) // black α 0.08 in light
        button.isDefault = true
        let accent = pixel(try picture(button, size: button.size), 2, 10)
        #expect(accent.a == 255 && accent.b > accent.r)
    }
}

@MainActor
struct FormTests {
    /// As Settings: Appearance (a segmented row, a slider row), Terminal (a switch), a footer, then a section with neither.
    func form() -> (CanvasForm, CanvasSegmented, CanvasSlider, CanvasToggle, CanvasToggle) {
        let theme = CanvasSegmented(["System", "Light", "Dark"]), blur = CanvasSlider(value: 0.5), reopen = CanvasToggle(), updates = CanvasToggle()
        blur.width = 198
        let form = CanvasForm([
            .init(header: "Appearance", rows: [.init("Theme", accessories: [theme]), .init("Blur", accessories: [blur])]),
            .init(header: "Terminal", footer: "Agents come back where they were.", rows: [.init("Reopen Agents", accessories: [reopen])]),
            .init(rows: [.init("Check for Updates Automatically", subtitle: "Version 0.6.0", accessories: [updates])]),
        ])
        form.place(in: CGRect(x: 0, y: 0, width: 380, height: 400))
        return (form, theme, blur, reopen, updates)
    }

    @Test func itsSectionsRowsAndControlsAreWhereTheFormPutsThem() {
        let (form, theme, blur, reopen, updates) = form()
        // Appearance: its header's line from 0, its section 24 down; a control row 37, its 20 point control 7 in.
        #expect(form.rect(ofRow: 0, inSection: 0) == CGRect(x: 0, y: 24, width: 380, height: 37))
        #expect(theme.frame.minY == 31 && theme.frame.maxX == 370) // 10 in from the trailing edge
        // A slider row 36, after the line between: the track centred in it.
        #expect(form.rect(ofRow: 1, inSection: 0) == CGRect(x: 0, y: 62, width: 380, height: 36))
        #expect(blur.track.midY == 80 && blur.frame.width == 198)
        // Terminal: its section 54 under Appearance's (30 to its header's line, 24 to the section), as Settings' 235 → 289.
        #expect(form.rect(ofRow: 0, inSection: 1).minY == 152)
        #expect(reopen.frame == CGRect(x: 326, y: 159, width: 44, height: 20))
        // Its footer 10 under it; the next section 32 under the footer; a two-line row 50, its switch by its title.
        let footer = ControlLook.text("Agents come back where they were.", color: .secondaryLabelColor, width: 360).size.height
        let last = form.rect(ofRow: 0, inSection: 2)
        #expect(last.minY == 152 + 37 + 10 + footer + 32 && last.height == 50)
        #expect(updates.frame.midY == last.minY + 17) // by its title, not in the row's middle
        #expect(form.height(forWidth: 380) == last.maxY)
        #expect(theme.label == "Theme" && updates.help == "Version 0.6.0") // called by their rows
    }

    /// A row of a taller control (a pill of 22) is 27 and half of it tall, 38, its controls 17 under its top as a 20
    /// point control's are; a footer with a symbol has its text past the symbol.
    @Test func aTallerControlMakesItsRowTallerAndAFooterHasItsSymbol() {
        final class Tall: CanvasControl {
            override var intrinsicSize: CGSize { CGSize(width: 60, height: 22) }
        }
        let pill = Tall(), toggle = CanvasToggle()
        let form = CanvasForm([.init(footer: "Wrong password.", footerSymbol: "exclamationmark.triangle",
                                     rows: [.init("Copy", accessories: [pill]), .init("On", accessories: [toggle])])])
        form.place(in: CGRect(x: 0, y: 0, width: 300, height: 200))
        #expect(form.rect(ofRow: 0, inSection: 0).height == 38 && pill.frame.midY == 17)
        #expect(form.rect(ofRow: 1, inSection: 0).height == 37 && toggle.frame.midY == 39 + 17)
        let plain = CanvasForm([.init(footer: "Wrong password.", rows: [.init("On", accessories: [CanvasToggle()])])])
        plain.place(in: CGRect(x: 0, y: 0, width: 300, height: 200))
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let footerX = { (form: CanvasForm) in
            (form.accessibilityElements(in: view).compactMap { $0 as? NSAccessibilityElement }.last { $0.accessibilityLabel() == "Wrong password." })?
                .accessibilityFrame().minX
        }
        #expect(footerX(form)! == footerX(plain)! + CanvasForm.footerSymbolRoom)
    }

    @Test func aFieldOverTheCanvasIsRightAlignedToTheTrailingEdge() throws {
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 360, height: 200)
        let field = NSTextField(string: "")
        view.addSubview(field)
        let form = CanvasForm([.init(rows: [.init("Host", field: field)])])
        view.root = form
        view.layout()
        #expect(form.rect(ofRow: 0, inSection: 0).height == 36)
        #expect(field.frame.maxX == 352 && field.frame.height == 16 && field.frame.midY == 18) // its text 2 in: at 350
        #expect(field.frame.minX == 10 + ControlLook.text("Host").size.width + 12)
        #expect(field.accessibilityLabel() == "Host")
    }

    @Test func itsSectionsAndLinesAreDrawnAsMeasured() throws {
        let (form, _, _, _, _) = form()
        let image = try picture(form, size: CGSize(width: 380, height: 400))
        #expect(near(pixel(image, 150, 50).a, 0.026)) // the section's fill, white α 0.026 (left of the segmented control)
        #expect(near(pixel(image, 200, 61).a, 0.026 + 0.048 * 0.974)) // the line between rows over it
        #expect(pixel(image, 5, 61).a == pixel(image, 5, 50).a) // the line is 10 in from the side
        #expect(pixel(image, 0.5, 24.5).a == 0) // a rounded corner
        let light = try picture(form, size: CGSize(width: 380, height: 400), dark: false)
        #expect(near(pixel(light, 150, 50).a, 0.026))
    }

    @Test func voiceOverReadsHeadersControlsByTheirRowsAndFooters() {
        let (form, _, _, _, _) = form()
        let labels = form.accessibilityElements(in: NSView(frame: CGRect(x: 0, y: 0, width: 380, height: 400)))
            .compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        #expect(labels == ["Appearance", "Theme", "Blur", "Terminal", "Reopen Agents", "Agents come back where they were.",
                           "Check for Updates Automatically"])
    }
}

@MainActor
struct KeyboardTests {
    /// A canvas in a window never shown, with a switch, a text field over it and a slider, in that order.
    func setUp() throws -> (CanvasView, NSWindow, CanvasToggle, NSTextField, CanvasSlider) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: .titled, backing: .buffered, defer: true)
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        window.contentView = view
        let toggle = CanvasToggle(), slider = CanvasSlider(value: 0.5, step: 0.1), field = NSTextField(string: "")
        view.addSubview(field)
        view.root = CanvasForm([.init(rows: [.init("A", accessories: [toggle]), .init("Name", field: field), .init("B", accessories: [slider])])])
        view.layout()
        view.keyStops = [.control(toggle), .view(field), .control(slider)]
        return (view, window, toggle, field, slider)
    }

    func turn() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }

    func editing(_ field: NSTextField, in window: NSWindow) -> Bool {
        (window.firstResponder as? NSTextView)?.delegate === field
    }

    @Test func tabGoesRoundTheControlsAndTheFieldWithFullKeyboardAccess() throws {
        CanvasView.fullKeyboardAccess = { true }
        defer { CanvasView.fullKeyboardAccess = { NSApp?.isFullKeyboardAccessEnabled ?? false } }
        let (view, window, toggle, field, slider) = try setUp()
        view.moveFocus(forward: true)
        #expect(window.firstResponder === view && view.focusedControl === toggle && toggle.isFocused)
        view.keyDown(with: space)
        #expect(toggle.isOn)
        view.keyDown(with: tab)
        #expect(editing(field, in: window) && view.focusedControl == nil)
        window.selectKeyView(following: field) // Tab in the field: its key view after it hands the focus on
        turn()
        #expect(window.firstResponder === view && view.focusedControl === slider)
        view.keyDown(with: right)
        #expect(abs(slider.value - 0.6) < 1e-9)
        view.keyDown(with: tab) // round again
        #expect(view.focusedControl === toggle)
        view.keyDown(with: backTab)
        #expect(view.focusedControl === slider)
        view.keyDown(with: backTab)
        #expect(editing(field, in: window))
        window.selectKeyView(preceding: field) // ⇧Tab in the field
        turn()
        #expect(view.focusedControl === toggle)
        // The ring is drawn round the focused one alone.
        let ringed = view.scene(scale: 2).count
        view.moveFocus(forward: true)
        view.moveFocus(forward: true) // the slider
        #expect(view.scene(scale: 2).count == ringed) // one ring either way
        window.makeFirstResponder(nil)
        #expect(view.scene(scale: 2).count == ringed - 1 && !slider.isFocused)
    }

    @Test func withoutFullKeyboardAccessTabGoesToTheFieldsAlone() throws {
        CanvasView.fullKeyboardAccess = { false }
        defer { CanvasView.fullKeyboardAccess = { NSApp?.isFullKeyboardAccessEnabled ?? false } }
        let (view, window, _, field, _) = try setUp()
        #expect(!view.acceptsFirstResponder)
        view.moveFocus(forward: true)
        #expect(editing(field, in: window))
        window.selectKeyView(following: field)
        turn()
        #expect(editing(field, in: window)) // round to itself: the one stop there is
    }

    @Test func returnAndEscapeAreTheHostsDefaultAndCancel() throws {
        let (view, _, _, _, _) = try setUp()
        var said: [String] = []
        #expect(!view.performKeyEquivalent(with: key("\r", code: 36))) // none given: not taken
        view.onDefaultAction = { said.append("default") }
        view.onCancelAction = { said.append("cancel") }
        #expect(view.performKeyEquivalent(with: key("\r", code: 36)))
        #expect(view.performKeyEquivalent(with: key("\u{1b}", code: 53)))
        #expect(view.performKeyEquivalent(with: key(".", code: 47, flags: .command)))
        #expect(!view.performKeyEquivalent(with: key("\r", code: 36, flags: .command)))
        view.keyDown(with: key("\r", code: 76)) // Enter, with the canvas's keys
        view.cancelOperation(nil) // Escape up the responder chain from a field over the canvas
        #expect(said == ["default", "cancel", "cancel", "default", "cancel"])
    }
}


@MainActor
struct ReviewFixTests {
    @Test func aFormsFieldsAreVoiceOversInTheirRowsPlaces() throws {
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 360, height: 200)
        let host = NSTextField(string: ""), port = NSTextField(string: ""), theme = CanvasSegmented(["A", "B"])
        view.addSubview(host)
        view.addSubview(port)
        view.root = CanvasForm([.init(rows: [.init("Host", field: host), .init("Theme", accessories: [theme]), .init("Port", field: port)])])
        view.layout()
        view.keyStops = [.view(host), .control(theme), .view(port)] // its key views are no one's to read
        let children = try #require(view.accessibilityChildren())
        #expect(children.count == 3)
        // What VoiceOver reads of a text field: its cell, an AXTextField with its row's label (the view is ignored).
        let first = children[0] as AnyObject, third = children[2] as AnyObject
        #expect(first === host.cell && third === port.cell)
        #expect(host.cell?.accessibilityRole() == .textField && host.cell?.accessibilityLabel() == "Host")
        #expect(port.cell?.accessibilityRole() == .textField && port.cell?.accessibilityLabel() == "Port")
        #expect((children[1] as? NSAccessibilityElement)?.accessibilityLabel() == "Theme")
    }

    @Test func aViewOverTheCanvasThatNoElementListsIsReadToo() throws {
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        let list = ListElement()
        list.rowHeight = 20
        list.rowCount = 2
        list.accessibilityLabel = { "row \($0)" }
        view.root = list
        view.layout()
        view.edit("notes", in: CGRect(x: 0, y: 0, width: 200, height: 20), font: .systemFont(ofSize: 11)) { _ in } // a rename's field
        let field = try #require(view.subviews.compactMap { $0 as? NSTextField }.first)
        let children = try #require(view.accessibilityChildren())
        let last = children[children.count - 1] as AnyObject
        #expect(children.count == 3 && last === field.cell) // after the rows, once; no surface, no key views
        view.endEditing(commit: false)
        #expect(view.accessibilityChildren()?.count == 2)
    }

    @Test func aControlKeepsOneElementWhoseValueIsAlwaysItsOwn() throws {
        let toggle = CanvasToggle()
        toggle.place(in: CGRect(x: 0, y: 0, width: 44, height: 20))
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        let element = try #require(toggle.accessibilityElements(in: view).first as? NSAccessibilityElement)
        #expect(toggle.accessibilityElements(in: view).first as? NSAccessibilityElement === element) // VoiceOver keeps its place
        toggle.isOn = true
        #expect((element.accessibilityValue() as? NSNumber) == 1) // told at once, not when next asked
        toggle.place(in: CGRect(x: 30, y: 0, width: 44, height: 20))
        _ = toggle.accessibilityElements(in: view)
        #expect(element.accessibilityFrameInParentSpace().minX == 30)
        toggle.enabled = false // what it may do changed: a new one
        #expect(toggle.accessibilityElements(in: view).first as? NSAccessibilityElement !== element)
        let segmented = CanvasSegmented(["A", "B"])
        segmented.place(in: CGRect(x: 0, y: 0, width: 100, height: 20))
        let group = try #require(segmented.accessibilityElements(in: view).first as? NSAccessibilityElement)
        segmented.selectedIndex = 1
        let radios = try #require(group.accessibilityChildren() as? [NSAccessibilityElement])
        #expect((radios[1].accessibilityValue() as? NSNumber) == 1 && (radios[0].accessibilityValue() as? NSNumber) == 0)
    }

    @Test func theFocusedControlIsVoiceOversFocusedElement() throws {
        CanvasView.fullKeyboardAccess = { true }
        defer { CanvasView.fullKeyboardAccess = { NSApp?.isFullKeyboardAccessEnabled ?? false } }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: true)
        let view = try #require(CanvasView())
        window.contentView = view
        let toggle = CanvasToggle(), slider = CanvasSlider(value: 0.5)
        view.root = CanvasForm([.init(rows: [.init("A", accessories: [toggle]), .init("B", accessories: [slider])])])
        view.layout()
        view.moveFocus(forward: true)
        view.moveFocus(forward: true)
        let focused = view.accessibilityFocusedUIElement as? NSAccessibilityElement
        #expect(focused != nil && focused === slider.accessibilityElements(in: view).first as? NSAccessibilityElement)
    }

    @Test func returnWhileAnInputMethodComposesIsItsOwn() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: true)
        let view = try #require(CanvasView())
        window.contentView = view
        let text = NSTextView(frame: CGRect(x: 0, y: 0, width: 200, height: 20))
        view.addSubview(text)
        var defaults = 0
        view.onDefaultAction = { defaults += 1 }
        window.makeFirstResponder(text)
        text.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(text.hasMarkedText())
        #expect(!view.performKeyEquivalent(with: key("\r", code: 36)) && defaults == 0)
        text.unmarkText()
        #expect(view.performKeyEquivalent(with: key("\r", code: 36)) && defaults == 1)
    }

    @Test func eachAccessoryHasTheGapBeforeItThatItAsks() {
        let popUp = CanvasPopUp([.title("Default")]), stepper = CanvasStepper(value: 11, in: 8...36), size = CanvasLabel("11 pt", secondary: true)
        stepper.spacingBefore = 10
        size.spacingBefore = 4.5
        let form = CanvasForm([.init(rows: [.init("Font", accessories: [popUp, stepper, size])])])
        form.place(in: CGRect(x: 0, y: 0, width: 380, height: 60))
        #expect(size.frame.maxX == 370 && size.frame.minX - stepper.frame.maxX == 4.5 && stepper.frame.minX - popUp.frame.maxX == 10)
        form.sections = [.init(rows: [.init("Typeface", accessories: [popUp, stepper, size])])] // the row's label changed
        #expect(stepper.label == "Typeface")
        let own = CanvasToggle()
        own.label = "Mine"
        form.sections = [.init(rows: [.init("Row", accessories: [own])])]
        #expect(own.label == "Mine") // its own is kept
    }

    @Test func motionIsTheAppsToTurnOff() {
        let was = ControlLook.motion
        defer { ControlLook.motion = was }
        ControlLook.motion = nil
        #expect(ControlLook.response == nil)
    }

    @Test func theFieldsStayLinkedThoughTheWindowRecalculatesItsLoopOrTheLinksAreLost() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: true)
        let view = try #require(CanvasView())
        window.contentView = view
        window.autorecalculatesKeyViewLoop = true
        let field = NSTextField(string: "")
        view.addSubview(field)
        view.keyStops = [.view(field)]
        #expect(!window.autorecalculatesKeyViewLoop)
        let after = field.nextKeyView
        #expect(after is KeyProxy)
        field.nextKeyView = nil // lost, as when the window recalculates its loop
        view.layout()
        #expect(field.nextKeyView === after)
        view.keyStops = []
        #expect(window.autorecalculatesKeyViewLoop) // the window's own again
    }

    /// A field's key views hand the keys on only as Tab leaves the field past them; made first responder by the window
    /// (a sheet turning key), the one before a field gives the keys to that field, not to the field before it.
    @Test func aKeyViewBeforeAFieldGivenTheKeysDirectlyGivesThemToItsField() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 100), styleMask: .titled, backing: .buffered, defer: true)
        let view = try #require(CanvasView())
        window.contentView = view
        let first = NSTextField(string: ""), second = NSTextField(string: "")
        first.frame = CGRect(x: 0, y: 0, width: 100, height: 20)
        second.frame = CGRect(x: 0, y: 40, width: 100, height: 20)
        view.addSubview(first)
        view.addSubview(second)
        view.keyStops = [.view(first), .view(second)]
        func editing(_ field: NSTextField) -> Bool { (window.firstResponder as? NSText)?.delegate === field || window.firstResponder === field }
        let beforeSecond = try #require(view.subviews.compactMap { $0 as? KeyProxy }.first { $0.nextKeyView === second })
        window.makeFirstResponder(beforeSecond) // neither Tab nor ⇧Tab
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(editing(second))
        window.selectKeyView(preceding: second) // ⇧Tab out of it, as the field editor asks: the field before
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        #expect(editing(first))
    }

    @Test func aPopUpsMenuIsTheSmallSizesAndItsChosenItemGoesOverItsTitle() {
        let popUp = CanvasPopUp([.title("None"), .title("Work")], selectedIndex: 1)
        popUp.place(in: CGRect(x: 40, y: 10, width: popUp.size.width, height: 20))
        #expect(popUp.makeMenu().font?.pointSize == 11)
        #expect(popUp.titleOrigin == CGPoint(x: 40, y: (20 - ControlLook.text("Work").size.height / 2).rounded(.down)))
    }
}

@MainActor
struct ControlTipTests {
    @Test func aControlsTipIsTheCanvassWhileThePointerIsOverIt() throws {
        let view = try #require(CanvasView())
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 60)
        let toggle = CanvasToggle(), other = CanvasToggle()
        toggle.toolTip = "Programs may open panes beside their own"
        view.root = CanvasForm([.init(rows: [.init("Let Programs Open Panes", accessories: [toggle]), .init("Other", accessories: [other])])])
        view.layout()
        view.root?.hover(at: CGPoint(x: toggle.frame.midX, y: toggle.frame.midY))
        #expect(view.toolTip == "Programs may open panes beside their own")
        view.root?.hover(at: CGPoint(x: 5, y: 5)) // left it
        #expect(view.toolTip == nil)
        view.toolTip = "another element's"
        view.root?.hover(at: CGPoint(x: other.frame.midX, y: other.frame.midY)) // a control with none: left alone
        #expect(view.toolTip == "another element's")
        #expect(CanvasPopUp([.title("A")]).makeMenu().items.count == 1) // public, for a check that picks an item
    }
}
