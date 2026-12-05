// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// Settings on the canvas (`SettingsSheetCanvas`), used as a user uses it: VoiceOver reads its sections and controls by
    /// their rows with their values; a switch, a segment, the stepper and a slider change their settings (a slider at each
    /// step of a drag, the mouse still down); Return closes it; it fits the window. Every setting is put back after.
    static func canvasSettings(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas Settings card"
        let defaults = UserDefaults.standard
        let keys = [SettingsKey.appearance, SettingsKey.blur, SettingsKey.fontFamily, SettingsKey.fontSize, SettingsKey.resume]
        let before = keys.map { defaults.object(forKey: $0) }
        defer {
            workspace.showingSettings = false
            for (key, value) in zip(keys, before) { if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) } }
        }

        workspace.showingSettings = true
        func card() -> CardView? {
            func find(_ view: NSView) -> CardView? { (view as? CardView) ?? view.subviews.lazy.compactMap(find).first }
            return NSApp.windows.lazy.compactMap(\.attachedSheet).compactMap { $0.contentView.flatMap(find) }.first
        }
        guard await waitSettings(until: { card()?.window != nil && (card()?.root as? CardRoot)?.title == "Settings" }),
              let canvas = card(), let root = canvas.root as? CardRoot, let window = canvas.window else {
            return check(name, false, "no Settings card on the canvas")
        }
        func elements() -> [NSAccessibilityElement] { (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement } }
        func element(_ label: String) -> NSAccessibilityElement? { elements().first { $0.accessibilityLabel() == label } }

        // VoiceOver: the title and the sections' headers as headings, each control by its row, with its value.
        let read = elements()
        let headings = read.filter { $0.accessibilityRole()?.rawValue == "AXHeading" }.compactMap { $0.accessibilityLabel() }
        let roles = ["Theme": "AXRadioGroup", "Blur": "AXSlider", "Transparency": "AXSlider", "Font": "AXPopUpButton", "Size": "AXIncrementor",
                     "Line Height": "AXSlider", "Reopen Agents": "AXCheckBox", "Use Connected Hosts": "AXCheckBox",
                     "Let Programs Open Panes": "AXCheckBox", "Check for Updates Automatically": "AXCheckBox"]
        let missing = roles.filter { element($0.key)?.accessibilityRole()?.rawValue != $0.value }.map(\.key)
        let footer = read.contains { $0.accessibilityLabel()?.hasPrefix("Agents reach only hosts") == true }
        check("\(name): VoiceOver reads the title and headers as headings, each control by its row in its role, and the footer",
              headings == ["Settings", "Appearance", "Terminal", "Agents"] && missing.isEmpty && footer,
              "headings \(headings), wrong or missing \(missing.sorted()), footer \(footer)")

        // A switch, a segment, the stepper: VoiceOver's press and increment, as a user of it does; each is written.
        let resumed = defaults.object(forKey: SettingsKey.resume) as? Bool ?? true
        _ = element("Reopen Agents")?.accessibilityPerformPress()
        let toggled = await waitSettings(until: { (defaults.object(forKey: SettingsKey.resume) as? Bool) == !resumed })
        let dark = (element("Theme")?.accessibilityChildren() as? [NSAccessibilityElement])?.first { $0.accessibilityLabel() == "Dark" }
        _ = dark?.accessibilityPerformPress()
        let themed = await waitSettings(until: { defaults.string(forKey: SettingsKey.appearance) == AppearanceSetting.dark.rawValue })
        let size = defaults.object(forKey: SettingsKey.fontSize) as? Double ?? Theme.terminalSize
        _ = element("Size")?.accessibilityPerformIncrement()
        let stepped = await waitSettings(until: { (defaults.object(forKey: SettingsKey.fontSize) as? Double) == min(size + 1, 36) })
        let sizeRead = await waitSettings(until: { elements().contains { $0.accessibilityLabel() == "\(Int(min(size + 1, 36))) pt" } })
        check("\(name): a switch, a segment and the stepper change their settings, and the stepper's value is read",
              toggled && themed && stepped && sizeRead, "switch \(toggled), segment \(themed), stepper \(stepped), its value read \(sizeRead)")

        // The Font pop-up's menu: a family chosen in it is written, and the pop-up shows it; Default takes it back.
        var picked = "none", written = false, unpicked = false
        let popUp = root.form.sections.dropFirst().first?.rows.first?.accessories.first as? CanvasPopUp
        // The families are read off the main thread as the card opens: the first time, that takes a while.
        if let popUp, await waitSettings(10, until: { popUp.items.count > 1 }) {
            let menu = popUp.makeMenu()
            if let index = menu.items.indices.dropFirst().first(where: { !menu.items[$0].isSeparatorItem && !menu.items[$0].isSectionHeader }) {
                let family = menu.items[index].title
                menu.performActionForItem(at: index)
                written = await waitSettings(until: { defaults.string(forKey: SettingsKey.fontFamily) == family && popUp.selectedIndex == index })
                picked = "\(family), written \(defaults.string(forKey: SettingsKey.fontFamily) ?? "nil")"
                popUp.makeMenu().performActionForItem(at: 0)
                unpicked = await waitSettings(until: { defaults.string(forKey: SettingsKey.fontFamily) == "" && popUp.selectedIndex == 0 })
            }
        }
        check("\(name): a font chosen in the Font menu is written and shown, and Default takes it back",
              written && unpicked, "picked \(picked), back to Default \(unpicked), pop-up \(popUp.map { "with \($0.items.count) items" } ?? "not found")")

        // A slider follows a drag, writing at each step while the mouse is down.
        var live: [Double] = []
        if let blur = root.form.sections.first?.rows.dropFirst().first?.accessories.first as? CanvasSlider {
            func mouse(_ type: NSEvent.EventType, _ fraction: CGFloat) {
                let point = CGPoint(x: blur.frame.minX + 9 + fraction * (blur.frame.width - 18), y: blur.frame.midY)
                guard let event = NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                switch type {
                case .leftMouseDown: canvas.mouseDown(with: event)
                case .leftMouseDragged: canvas.mouseDragged(with: event)
                default: canvas.mouseUp(with: event)
                }
                live.append(defaults.double(forKey: SettingsKey.blur))
            }
            mouse(.leftMouseDown, 0.1)
            mouse(.leftMouseDragged, 0.5)
            mouse(.leftMouseDragged, 0.9)
            mouse(.leftMouseUp, 0.9)
        }
        let followed = live.count == 4 && abs(live[0] - 0.1) < 0.03 && abs(live[1] - 0.5) < 0.03 && abs(live[2] - 0.9) < 0.03
        check("\(name): a slider writes its setting at each step of a drag", followed, "\(live.map { $0.formatted(.number.precision(.fractionLength(2))) })")

        // It fits the window it opens in, and Return closes it.
        let fits = (window.sheetParent ?? window).contentLayoutRect.height >= canvas.bounds.height
        if let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                         context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            _ = window.performKeyEquivalent(with: enter)
        }
        let closed = await waitSettings(until: { !workspace.showingSettings })
        check("\(name): it fits the window, and Return closes it", fits && closed, "card \(canvas.bounds.height), fits \(fits), closed \(closed)")
    }

    private static func waitSettings(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
