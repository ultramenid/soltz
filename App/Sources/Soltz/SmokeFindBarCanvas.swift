// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// Find in a terminal's history on the canvas (`FindBarCanvas`), used as a user uses it: ⌘F puts the bar over the pane
    /// with the keys in its field; typing finds, newest first, and the count says where; Return goes on up, the buttons
    /// up and down; their tips; VoiceOver reads the field, the count and the buttons; ⌘F again gives the field the keys
    /// back; Escape closes it and gives the terminal the keys, the match still selected.
    static func canvasFindBar(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas find bar"
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) else { return check(name, false, "no window") }
        func wait(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done() {
                if Date() > deadline { return false }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }
        func bar() -> FindStripView? {
            func find(_ view: NSView) -> FindStripView? { (view as? FindStripView) ?? view.subviews.lazy.compactMap(find).first }
            return window.contentView.flatMap(find)
        }
        let session = workspace.newLocalTerminal()
        defer {
            if session.find != nil { workspace.endFind(session) }
            if let tab = workspace.layout.splitTabs.first(where: { $0.root.sessionIds.contains(session.id) }) { workspace.closeTab(tab.id) }
        }
        // Two lines with the word, fed as output: a command typed would have it a third time.
        guard await wait(until: { session.terminal.readScreenText() != nil }) else { return check(name, false, "no terminal on screen") }
        session.terminal.feed(Data("needle one\r\nneedle two\r\n".utf8))

        // ⌘F: the bar on the canvas, the keys in its field.
        workspace.showFind()
        guard await wait(until: { bar()?.field?.currentEditor() != nil }), let canvas = bar(), let field = canvas.field,
              let editor = field.currentEditor() as? NSTextView, let parts = (canvas.root as? FindStrip.Root)?.parts else {
            return check(name, false, "open \(session.find != nil), bar \(bar() != nil), keys \(bar()?.field?.currentEditor() != nil)")
        }
        let opened = abs(canvas.bounds.width - FindStrip.width(count: "")) < 0.5 && canvas.bounds.height == Theme.searchField

        // Typing finds, newest first: "1 of 2", drawn.
        editor.insertText("needle", replacementRange: editor.selectedRange())
        let found = await wait { session.find?.place.current == 1 && session.find?.place.total == 2 }
        let counted = await wait { parts.regions().first { $0.id == "count" }?.accessibilityLabel == "1 of 2" }
        let sized = await wait { abs(canvas.bounds.width - FindStrip.width(count: "1 of 2")) < 0.5 }
        func ink(_ id: String) -> Int {
            guard let rect = parts.regions().first(where: { $0.id == id })?.rect, let image = canvas.image(scale: 2),
                  let data = image.dataProvider?.data as Data? else { return -1 }
            var total = 0
            for y in Int(rect.minY * 2)..<Int(rect.maxY * 2) where y >= 0 && y < image.height {
                for x in Int(rect.minX * 2)..<Int(rect.maxX * 2) where x >= 0 && x < image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) }
            }
            return total
        }
        let drawn = ink("count") > 0 && ["older", "newer", "close"].allSatisfy { ink($0) > 0 }

        // Return goes on up; the buttons up and down, pressed by a click.
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let returned = await wait { session.find?.place.current == 2 }
        func click(_ id: String) {
            guard let rect = parts.regions().first(where: { $0.id == id })?.rect else { return }
            let at = canvas.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
        }
        click("newer")
        let newer = await wait { session.find?.place.current == 1 }
        click("older")
        let older = await wait { session.find?.place.current == 2 }
        let tips = parts.regions().compactMap(\.toolTip)
        _ = await wait { parts.regions().first { $0.id == "count" }?.accessibilityLabel == "2 of 2" } // SwiftUI's update, a pass after

        // VoiceOver: the field, the count, the three buttons, which it presses.
        let read = (canvas.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityProtocol)?.accessibilityLabel() ?? ($0 as? NSTextField)?.cell?.accessibilityLabel() }
        let newerElement = (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }.first { $0.accessibilityLabel() == "Newer Match" }
        _ = newerElement?.accessibilityPerformPress()
        let voicePressed = await wait { session.find?.place.current == 1 }

        // ⌘F again, from the terminal: the field has the keys back.
        session.terminal.focus()
        _ = await wait { field.currentEditor() == nil }
        workspace.showFind()
        let again = await wait { field.currentEditor() != nil }

        // Escape: closed, the terminal has the keys.
        (field.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let closed = await wait { session.find == nil && bar() == nil }
        let terminalKeys = await wait { window.firstResponder.map { String(describing: type(of: $0)).contains("TerminalSurface") } == true }

        check("\(name): ⌘F puts it over the pane with the keys in its field; typing finds newest first and the count says so; Return goes up, its buttons up and down, with tips; VoiceOver reads and presses; ⌘F again gives the field the keys; Escape closes it and gives the terminal the keys",
              opened && found && counted && sized && drawn && returned && newer && older && tips.count == 3 && read.contains("Find")
                && ["2 of 2", "Older Match", "Newer Match", "Close"].allSatisfy(read.contains) && read.filter { $0 == "Find" }.count == 1 && voicePressed && again && closed && terminalKeys,
              "opened \(opened) (\(canvas.bounds.size)), found \(found), counted \(counted), sized \(sized), drawn \(drawn), return \(returned), newer \(newer), older \(older), tips \(tips), read \(read), voice \(voicePressed), again \(again), closed \(closed), terminal keys \(terminalKeys) (\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"))")
    }
}
#endif
