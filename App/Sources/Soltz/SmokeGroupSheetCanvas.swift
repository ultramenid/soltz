// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzModel

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// New group and Rename group on the canvas (`GroupSheetCanvas`), used as a user uses them: typed into through the
    /// field's own editor, Return making the group and Escape leaving it unmade, the main action off while there is no
    /// name (or the same one), the footer telling where a host goes, and VoiceOver reading the card.
    static func canvasGroupSheet(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas group card"
        let made = "Smoke Group \(UUID().uuidString.prefix(6))", renamed = made + " 2"
        func folder(_ named: String) -> Folder? { workspace.folders.first { $0.name == named } }
        defer {
            workspace.naming = nil
            for named in [made, renamed] {
                if let folder = folder(named) { workspace.change("smoke") { try await workspace.deleteGroup(folder) } }
            }
        }

        // The card on screen: its canvas in the sheet, its field with the keys.
        func card() -> GroupCardView? {
            func find(_ view: NSView) -> GroupCardView? { (view as? GroupCardView) ?? view.subviews.lazy.compactMap(find).first }
            return NSApp.windows.lazy.compactMap(\.attachedSheet).compactMap { $0.contentView.flatMap(find) }.first
        }
        func opened(_ naming: GroupNaming) async -> (GroupCardView, NSTextField, NSTextView)? {
            workspace.naming = naming
            guard await waitGroup(until: { card()?.field?.currentEditor() != nil }), let canvas = card(), let field = canvas.field,
                  let editor = field.currentEditor() as? NSTextView else { return nil }
            return (canvas, field, editor)
        }
        func enabled(_ canvas: GroupCardView) -> Bool? { (canvas.root as? GroupCard.Root)?.action.enabled }
        /// What VoiceOver reads, in order: the canvas's elements and the field over it. `pressable`: VoiceOver can press it.
        func read(_ canvas: GroupCardView) -> [(label: String, role: String, pressable: Bool)] {
            (canvas.accessibilityChildren() ?? []).compactMap { child -> (String, String, Bool)? in
                guard let element = child as? NSObject & NSAccessibilityProtocol, let label = element.accessibilityLabel() else { return nil }
                return (label, element.accessibilityRole()?.rawValue ?? "",
                        element.isAccessibilitySelectorAllowed(#selector(NSAccessibilityProtocol.accessibilityPerformPress)))
            }
        }
        func type(_ text: String, _ editor: NSTextView) {
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }

        // New group: nothing typed, Return does nothing; typed, Return makes it.
        guard let (canvas, field, editor) = await opened(GroupNaming()) else { return check(name, false, "no card with its field taking the keys") }
        let offAtFirst = enabled(canvas) == false
        let spokenEmpty = read(canvas)
        if let window = canvas.window, let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                                     windowNumber: window.windowNumber, context: nil, characters: "\r",
                                                                     charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            _ = window.performKeyEquivalent(with: enter) // as AppKit offers a key to the window first
        }
        let stayed = workspace.naming != nil
        type(made, editor)
        let named = await waitGroup(until: { field.stringValue == made && enabled(canvas) == true }) // the card's own state, not `workspace.naming`
        let spokenNamed = read(canvas)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:))) // Return in the field
        let created = await waitGroup(until: { workspace.naming == nil && folder(made) != nil })
        check("\(name): no name, Return does nothing and the main action is off; a name typed in the field turns it on, and Return makes the group",
              offAtFirst && stayed && named && created,
              "off at first \(offAtFirst), stayed \(stayed), named \(named) (field “\(field.stringValue)”), created \(created)")
        check("\(name): VoiceOver reads the title as a heading, the footer, Cancel, and Create (off until a name is typed); the field is called Name",
              spokenEmpty.map { $0.label } == ["New group", "Name", "Drag hosts onto it, or right-click a host and choose Move to Group.", "Cancel", "Create"]
                  && spokenEmpty.first?.role == "AXHeading" && spokenEmpty.contains { $0.label == "Name" && $0.role == "AXTextField" }
                  && spokenEmpty.contains { $0.label == "Cancel" && $0.pressable }
                  && spokenEmpty.contains { $0.label == "Create" && !$0.pressable } && spokenNamed.contains { $0.label == "Create" && $0.pressable },
              "read \(spokenEmpty.map { "\($0.label) (\($0.role)\($0.pressable ? ", pressable" : ""))" }), then Create pressable \(spokenNamed.contains { $0.label == "Create" && $0.pressable })")

        // Tab: the field, then Cancel and Create, which Full Keyboard Access reaches (`CanvasView` lets a control be a stop then).
        let stops = canvas.keyStops.map { stop -> String in
            switch stop {
            case .view(let view): view === field ? "field" : "view"
            case .control(let control): (control as? PillControl)?.title ?? "control"
            case .region(let region): region.id
            }
        }
        check("\(name): Tab goes round the field, Cancel and the main action", stops == ["field", "Cancel", "Create"], "\(stops)")

        // Escape: the card goes, and nothing is made.
        _ = await waitGroup(until: { card() == nil })
        guard let (_, secondField, second) = await opened(GroupNaming()) else { return check("\(name): Escape", false, "the card did not open again") }
        type("Never Made", second)
        _ = await waitGroup(until: { secondField.stringValue == "Never Made" })
        second.doCommand(by: #selector(NSResponder.cancelOperation(_:))) // Escape in the field
        let left = await waitGroup(until: { workspace.naming == nil })
        try? await Task.sleep(for: .milliseconds(300))
        check("\(name): Escape closes it and makes nothing", left && folder("Never Made") == nil, "closed \(left)")

        // Rename: its name in the field, the main action off until it is another, Return renames it.
        _ = await waitGroup(until: { card() == nil })
        guard let group = folder(made), let (renaming, renameField, third) = await opened(GroupNaming(folder: group, name: group.name)) else {
            return check("\(name): Rename", false, "no group to rename, or the card did not open")
        }
        let same = renameField.stringValue == made && enabled(renaming) == false && read(renaming).contains { $0.label == "Rename group" }
        type(renamed, third)
        _ = await waitGroup(until: { enabled(renaming) == true })
        third.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let done = await waitGroup(until: { workspace.naming == nil && folder(renamed) != nil && folder(made) == nil })
        check("\(name): Rename shows the name, is off until it is changed, and Return renames the group", same && done, "same \(same), renamed \(done)")

        // With a host: the footer says it moves into the group. Left with Escape, so nothing moves.
        _ = await waitGroup(until: { card() == nil })
        if let host = workspace.connections.first, let (withHost, _, fourth) = await opened(GroupNaming(host: host)) {
            let footer = read(withHost).contains { $0.label.hasSuffix("moves into it.") }
            fourth.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
            _ = await waitGroup(until: { workspace.naming == nil })
            check("\(name): New Group for a host says the host moves into it", footer, read(withHost).map { $0.label }.joined(separator: ", "))
        }
    }

    private static func waitGroup(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
