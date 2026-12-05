// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI
import SwiftUI

// Test harness: compiled only into SoltzTest.app (SOLTZ_HARNESS), as Smoke.swift.
#if SOLTZ_HARNESS
extension Smoke {
    /// The panes' headers, the editor's tabs and its bar on the canvas (`PaneHeaderCanvas`, `EditorHeaderCanvas`,
    /// `EditorTabsCanvas`, `EditorBarCanvas`), used as VoiceOver and the mouse use them: what each shows and says, its
    /// buttons and what they do, its menus, a pane dragged by its header, and widths against the SwiftUI views before them.
    static func canvasHeaders(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        await paneHeader(workspace, check)
        await editorParts(workspace, check)
        await webHeader(workspace, check)
        await filesHeader(workspace, check)
    }

    // MARK: Helpers

    static func waitHeaders(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    /// What VoiceOver reads on a canvas, in order, a group's elements after the group, and each element by its label.
    static func spoken(_ canvas: CanvasView) -> [CanvasAccessibilityElement] {
        func flat(_ element: CanvasAccessibilityElement) -> [CanvasAccessibilityElement] {
            [element] + (element.accessibilityChildren() ?? []).compactMap { $0 as? CanvasAccessibilityElement }.flatMap(flat)
        }
        return (canvas.accessibilityChildren() ?? []).compactMap { $0 as? CanvasAccessibilityElement }.flatMap(flat)
    }

    /// Whether VoiceOver's press of `label` does nothing: an unavailable button. (Not `isAccessibilityEnabled`: an element
    /// says that only when it is off.)
    static func off(_ label: String, on canvas: CanvasView) -> Bool {
        spoken(canvas).first { $0.accessibilityLabel() == label }.map { !$0.accessibilityPerformPress() } ?? false
    }

    static func labels(_ canvas: CanvasView) -> [String] { spoken(canvas).compactMap { $0.accessibilityLabel() } }

    /// Presses what VoiceOver reads as `label`: false when it has no press.
    @discardableResult
    static func press(_ label: String, on canvas: CanvasView) -> Bool {
        spoken(canvas).first { $0.accessibilityLabel() == label }?.accessibilityPerformPress() ?? false
    }

    /// The tooltip the canvas shows with the pointer at `point`.
    static func tip(at point: CGPoint, on canvas: CanvasView) -> String? {
        guard let window = canvas.window, let event = NSEvent.mouseEvent(with: .mouseMoved, location: canvas.convert(point, to: nil), modifierFlags: [],
                                                                         timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                                         eventNumber: 0, clickCount: 0, pressure: 0) else { return nil }
        canvas.mouseMoved(with: event)
        let tip = canvas.toolTip
        canvas.mouseExited(with: event)
        return tip
    }

    /// The mouse, as it reaches the canvas: `type` at `point` in it.
    static func mouse(_ type: NSEvent.EventType, _ point: CGPoint, on canvas: CanvasView, clicks: Int = 1) {
        guard let window = canvas.window,
              let event = NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) else { return }
        switch type {
        case .leftMouseDown: canvas.mouseDown(with: event)
        case .leftMouseDragged: canvas.mouseDragged(with: event)
        case .mouseMoved: canvas.mouseMoved(with: event)
        default: canvas.mouseUp(with: event)
        }
    }

    /// Whether anything is drawn inside `rect` of the canvas's picture.
    static func inked(_ canvas: CanvasView, in rect: CGRect) -> Bool {
        guard let image = canvas.image(scale: 2), let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return false }
        let perRow = image.bytesPerRow, perPixel = image.bitsPerPixel / 8
        for y in Int(rect.minY * 2)..<min(Int(rect.maxY * 2), image.height) {
            for x in Int(rect.minX * 2)..<min(Int(rect.maxX * 2), image.width) where bytes[y * perRow + x * perPixel + 3] > 40 { return true }
        }
        return false
    }

    /// A SwiftUI view's own width, as its old header laid it out.
    static func fitting<V: View>(_ view: V) -> CGFloat { NSHostingView(rootView: view.fixedSize()).fittingSize.width }

    // MARK: The terminal pane's header

    private static func paneHeader(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas pane header"
        let session = workspace.newLocalTerminal()
        defer { workspace.close(session.id) }
        func header(_ id: String) -> HeaderCanvas.Coordinator? { HeaderCanvas.Coordinator.find(id) }
        guard await waitHeaders(until: { session.isAttached && (header(session.id)?.element?.frame.width ?? 0) > 0 }),
              let coordinator = header(session.id), let canvas = coordinator.strip.canvas else {
            return check(name, false, "no header on the canvas for the new pane")
        }
        let expected = { (session: TerminalSession, buttons: [String]) -> [String] in
            [session.shortID, workspace.label(of: session)] + (session.cwd.map { [PaneCard.abbreviated($0)] } ?? []) + buttons
        }
        let alone = ["New Pane at the Right", "New Pane Below", "Maximize Pane", "Float Pane", "Close Pane"]
        // The folder comes when the shell first says where it is: read once it has.
        let read = await waitHeaders(until: { labels(canvas) == expected(session, alone) })
        check("\(name): VoiceOver reads its id, title, folder and buttons, in order", read,
              "read \(labels(canvas).joined(separator: ", ")); expected \(expected(session, alone).joined(separator: ", "))")
        check("\(name): Maximize does nothing in a pane alone, and VoiceOver says it is off", !press("Maximize Pane", on: canvas)
              && spoken(canvas).first { $0.accessibilityLabel() == "Maximize Pane" }?.isAccessibilityEnabled() == false, "") // set when off

        let laid = coordinator.layout(coordinator.element?.frame ?? .zero)
        check("\(name): the id's tooltip, at the id", laid.id.map { tip(at: CGPoint(x: $0.rect.midX, y: $0.rect.midY), on: canvas) }
              == "This pane’s id: an agent told it can name this pane", "")
        let close = laid.buttons.first { $0.button.id == "close" }?.rect ?? .zero
        check("\(name): a button's tooltip", tip(at: CGPoint(x: close.midX, y: close.midY), on: canvas) == "Close Pane", "")
        check("\(name): its title is drawn where it is laid", laid.title.map { inked(canvas, in: $0.rect) } ?? false, "")

        // The handle drags the pane: the app's own drag, the chip at the pointer. Driven by the mouse; what it would
        // carry is taken before the system's drag begins (none begins: it would follow the real pointer and drop).
        var drag: CanvasDrag?
        if let element = coordinator.element {
            let carries = element.drag
            element.drag = { point in
                drag = carries?(point)
                return CanvasDrag(items: [], frame: .zero)
            }
            let start = CGPoint(x: laid.handle.midX, y: laid.handle.midY)
            mouse(.leftMouseDown, start, on: canvas)
            mouse(.leftMouseDragged, CGPoint(x: start.x + 20, y: start.y + 10), on: canvas)
            mouse(.leftMouseUp, CGPoint(x: start.x + 20, y: start.y + 10), on: canvas)
            element.drag = carries
        }
        let dragged = (drag?.items.first as? NSPasteboardItem)?.data(forType: Dragged.pasteboardType)
            .flatMap { try? JSONDecoder().decode(Dragged.self, from: $0) }
        check("\(name): its handle drags the pane, with its chip", dragged?.kind == .pane && dragged?.id == session.id && drag?.image != nil, "")
        check("\(name): no drag from a button", coordinator.drag(at: CGPoint(x: close.midX, y: close.midY), in: canvas) == nil, "")

        // A split's menu is what "+" asks.
        let menu = CanvasStrip.newMenu(workspace, from: session, .right).items.filter { !$0.isSeparatorItem }.map(\.title)
        check("\(name): a split button's menu is the new pane's choices", menu == workspace.newChoices(from: session, .right).map(\.title),
              menu.joined(separator: ", "))
        check("\(name): narrow, only Maximize, Float and Close", coordinator.buttons(narrow: true).map(\.id) == ["maximize", "float", "close"], "")

        // A program serving a port: a pill, its tooltip, its width the SwiftUI pill's.
        session.ports = [3000]
        guard await waitHeaders(until: { labels(canvas).contains(":3000") }) else { return check("\(name): a port's button", false, labels(canvas).joined(separator: ", ")) }
        let port = coordinator.layout(coordinator.element?.frame ?? .zero).ports.first?.rect ?? .zero
        check("\(name): a port's tooltip", tip(at: CGPoint(x: port.midX, y: port.midY), on: canvas)
              == "A program in this pane serves localhost:3000. Open it in a page beside the pane", "")
        let pill = fitting(Button {} label: { Label { Text(verbatim: ":3000") } icon: { Image(systemName: "globe") } }
            .buttonStyle(Pill(height: 18, font: Theme.chrome.monospacedDigit())))
        check("\(name): a port's pill as wide as the SwiftUI pill", abs(pill - port.width) <= 1, "SwiftUI \(pill), canvas \(port.width)")
        session.ports = []

        // Split: Maximize works, and turns into Restore.
        let second = workspace.newLocalTerminal(.right)
        defer { workspace.close(second.id) }
        guard await waitHeaders(until: { labels(canvas).contains("Maximize Pane") && header(second.id)?.strip.canvas != nil }) else {
            return check("\(name): split", false, labels(canvas).joined(separator: ", "))
        }
        check("\(name): Maximize maximizes a pane of a split", press("Maximize Pane", on: canvas)
              && workspace.layout.maximizedPaneId != nil, "")
        check("\(name): Maximize turns into Restore", await waitHeaders(until: { labels(canvas).contains("Restore Pane") }), labels(canvas).joined(separator: ", "))
        press("Restore Pane", on: canvas)
        check("\(name): Restore restores", workspace.layout.maximizedPaneId == nil, "")

        // Float: the floating card's header has its own buttons.
        guard let other = header(second.id)?.strip.canvas else { return }
        check("\(name): Float floats the pane", press("Float Pane", on: other) && workspace.floating.contains(second.id), "")
        // The floating card's pane is a header made anew: the one in the tab goes.
        guard await waitHeaders(until: { header(second.id).map { labels($0.strip.canvas ?? other).contains("Back Among the Panes") } ?? false }),
              let floated = header(second.id)?.strip.canvas else {
            let seen = HeaderCanvas.Coordinator.all.allObjects.filter { $0.session?.id == second.id }
                .map { "[\($0.strip.canvas.map(labels)?.joined(separator: ", ") ?? "no canvas") in window \($0.strip.canvas?.window != nil)]" }
            return check("\(name): a floating pane's buttons", false, "floating \(workspace.floating.contains(second.id)); headers \(seen.joined(separator: " "))")
        }
        check("\(name): a floating pane has Back, Minimize and Close, and no ports or splits",
              labels(floated).suffix(3) == ["Back Among the Panes", "Minimize", "Close Pane"], labels(floated).joined(separator: ", "))
        check("\(name): Back brings it among the panes", press("Back Among the Panes", on: floated) && !workspace.floating.contains(second.id), "")
    }

    // MARK: The editor's header, bar and tabs

    private static func editorParts(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas editor"
        let folder = FileManager.default.temporaryDirectory.appending(path: "soltz-headers-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.path(percentEncoded: false), git = GitRunner.local
        try? FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        for (file, text) in [("a.md", "# A\n"), ("b.txt", "b\n"), ("sub/b.txt", "sub b\n")] {
            try? text.write(to: folder.appending(path: file), atomically: true, encoding: .utf8)
        }
        guard await git.run(["init", "-q"], path) != nil, await git.run(["add", "."], path) != nil,
              await git.run(["-c", "user.name=Soltz", "-c", "user.email=smoke@soltz.invalid", "commit", "-qm", "First"], path) != nil
        else { return check(name, false, "no git") }
        try? "# A\nmore\n".write(to: folder.appending(path: "a.md"), atomically: true, encoding: .utf8)
        guard let session = workspace.newEditorPane(from: nil, in: path), let page = session.editor,
              await waitHeaders(until: { !page.listed.isEmpty && page.changes?.isEmpty == false }) else {
            return check(name, false, "no editor on the repository")
        }
        defer { workspace.close(session.id) }

        // Its header: its name the handle, the file shown after it, the pane's buttons.
        guard await waitHeaders(until: { HeaderCanvas.Coordinator.find(session.id) != nil }),
              let header = HeaderCanvas.Coordinator.find(session.id), let headerCanvas = header.strip.canvas else {
            return check("\(name) header", false, "no header on the canvas")
        }
        check("\(name) header: VoiceOver reads its name, then the pane's buttons",
              labels(headerCanvas).first == fileName(page.root) && labels(headerCanvas).last == "Close Pane", labels(headerCanvas).joined(separator: ", "))
        let laid = header.layout(header.element?.frame ?? .zero)
        let handle = header.drag(at: CGPoint(x: laid.mark.midX, y: laid.mark.midY), in: headerCanvas)
        check("\(name) header: its name drags the pane", (handle?.items.first as? NSPasteboardItem)?.data(forType: Dragged.pasteboardType) != nil, "")

        // Its bar.
        let key = ObjectIdentifier(page).debugDescription as NSString
        guard await waitHeaders(until: { BarCanvas.Coordinator.live.object(forKey: key)?.strip.canvas?.window != nil }),
              let bar = BarCanvas.Coordinator.live.object(forKey: key), let barCanvas = bar.strip.canvas else {
            return check("\(name) bar", false, "no bar on the canvas")
        }
        check("\(name) bar: VoiceOver reads its buttons", labels(barCanvas) == ["Hide Files", "Find in Files (⇧⌘F)", "Open a File by Name",
                                                                                "Switch Branch", "Show Changes"], labels(barCanvas).joined(separator: ", "))
        // What a press changes reaches the bar on SwiftUI's next update: its labels are waited for.
        let showed = press("Show Changes", on: barCanvas) && page.showsChanges
        let lit = await waitHeaders(until: { spoken(barCanvas).first { $0.accessibilityLabel() == "Back to the File" }?.isAccessibilitySelected() == true })
        check("\(name) bar: Show Changes shows them, lit", showed && lit,
              "pressed \(showed), showsChanges \(page.showsChanges), read: \(spoken(barCanvas).map { "\($0.accessibilityLabel() ?? "")\($0.isAccessibilitySelected() ? " (selected)" : "")" }.joined(separator: ", "))")
        let back = press("Back to the File", on: barCanvas)
        let backed = await waitHeaders(until: { labels(barCanvas).contains("Show Changes") })
        check("\(name) bar: and back to the file", back && !page.showsChanges && backed,
              "pressed \(back), showsChanges \(page.showsChanges), read: \(labels(barCanvas).joined(separator: ", "))")
        let changes = bar.layout(bar.element?.frame ?? .zero).first { $0.count }?.rect ?? .zero
        let count = fitting(LineCount(added: page.lines.added, removed: page.lines.removed, files: page.changes?.count ?? 0).font(Theme.chrome))
        let counted = bar.count(bar.shows!).reduce(0) { $0 + $1.gap + $1.text.size.width }
        check("\(name) bar: the lines changed as wide as LineCount", abs(count - counted) <= 1, "SwiftUI \(count), canvas \(counted)")
        check("\(name) bar: the count's own tooltip", tip(at: CGPoint(x: changes.maxX - 8, y: changes.midY), on: barCanvas) == bar.countHelp(bar.shows!), "")
        press("Hide Files", on: barCanvas)
        check("\(name) bar: Hide Files hides the tree", !page.showsTree, "")
        page.showsTree = true

        // A file shown: its language, Preview and Wrap.
        guard let markdown = page.rows.first(where: { $0.entry.name == "a.md" })?.entry else { return check("\(name) bar", false, "no a.md") }
        page.open(markdown, keep: true)
        guard await waitHeaders(until: { labels(barCanvas).contains("Preview (⇧⌘V)") }) else {
            return check("\(name) bar: a Markdown file's buttons", false, labels(barCanvas).joined(separator: ", "))
        }
        check("\(name) header: the file shown after its name", labels(headerCanvas).contains("a.md"), labels(headerCanvas).joined(separator: ", "))
        let wrapped = page.wrapsNow
        press(wrapped ? "Don’t Wrap Lines (⌥Z)" : "Wrap Lines (⌥Z)", on: barCanvas)
        check("\(name) bar: Wrap turns wrapping over", page.wrapsNow != wrapped, "")
        press("Preview (⇧⌘V)", on: barCanvas)
        check("\(name) bar: Preview previews", page.current.flatMap { page.open[$0] }?.previewed == true, "")
        page.problem = "Something went wrong"
        check("\(name) bar: a problem is said", await waitHeaders(until: { labels(barCanvas).contains("Something went wrong") }), "")
        page.problem = nil

        // The quick open's field: SwiftUI's, in the room the canvas leaves.
        press("Open a File by Name", on: barCanvas)
        let room = await waitHeaders(until: { bar.layout(bar.element?.frame ?? .zero).first { $0.kind == .field }?.width == EditorSearchResults.width - 34 })
        check("\(name) bar: the quick open's field has its room", page.search != nil && room, "\(bar.shows?.fieldWidth ?? -1)")
        page.endSearch()

        // Its tabs.
        let a = page.root + "/a.md", b = page.root + "/b.txt", subB = page.root + "/sub/b.txt"
        // One after the other: each is read from disk in a task of its own, and a file read while another is only looked at
        // takes that one's tab (`EditorPage.read`): opened together, b.txt could take sub/b.txt's.
        page.open(b, keep: true)
        let keptB = await waitHeaders(until: { page.open[b] != nil })
        page.open(subB)
        let lookedAt = await waitHeaders(until: { page.open[subB] != nil })
        let strip = await waitHeaders(until: { TabsCanvas.Coordinator.live.object(forKey: key)?.tabs.count == 3 })
        guard keptB, lookedAt, strip, let tabs = TabsCanvas.Coordinator.live.object(forKey: key), let tabsCanvas = tabs.strip.canvas,
              tabsCanvas.window != nil else {
            return check("\(name) tabs: three files open, two of one name", false,
                         "b.txt open \(keptB), sub/b.txt open \(lookedAt), strip of three \(strip); tabs \(page.tabs.map(fileName)), "
                             + "strip \(TabsCanvas.Coordinator.live.object(forKey: key)?.tabs.map(\.path).map(fileName) ?? []), problem \(page.problem ?? "none")")
        }
        let root = fileName(page.root)
        check("\(name) tabs: VoiceOver reads each, two of one name by their folders",
              ["a.md", "b.txt \(root)", "b.txt sub", "New File"].allSatisfy(labels(tabsCanvas).contains), labels(tabsCanvas).joined(separator: ", "))
        let passing = tabs.tabs.first { $0.path == subB }
        let titleRect = passing.map { tabs.drawn($0) }.map { CGRect(x: $0.minX + TabsCanvas.padding, y: $0.minY, width: passing?.title.size.width ?? 0, height: $0.height) }
        check("\(name) tabs: a file only looked at is in italics", page.passing == subB
              && passing?.font.fontDescriptor.symbolicTraits.contains(.italic) == true && titleRect.map { inked(tabsCanvas, in: $0) } == true,
              "passing \(page.passing.map(fileName) ?? "none"), font \(passing?.font.fontName ?? "none"), inked \(titleRect.map { inked(tabsCanvas, in: $0) } ?? false)")
        check("\(name) tabs: the file shown is selected", spoken(tabsCanvas).first { $0.accessibilityLabel() == "b.txt sub" }?.isAccessibilitySelected() == true,
              "shown \(page.current.map(fileName) ?? "none"), selected: \(spoken(tabsCanvas).filter { $0.isAccessibilitySelected() }.compactMap { $0.accessibilityLabel() })")
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) { Smoke.mouse(type, point, on: tabsCanvas, clicks: clicks) }
        func frame(_ path: String) -> CGRect {
            let frame = tabs.layout().first { $0.path == path }?.frame ?? .zero
            return frame.offsetBy(dx: (tabs.element?.frame.minX ?? 0), dy: (tabs.element?.frame.minY ?? 0))
        }
        func middle(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX - 8, y: rect.midY) } // clear of the close button
        mouse(.leftMouseDown, middle(frame(a)))
        mouse(.leftMouseUp, middle(frame(a)))
        check("\(name) tabs: a click shows its file", page.current == a, "shown \(page.current.map(fileName) ?? "none"), tab at \(frame(a))")
        mouse(.leftMouseDown, middle(frame(subB)), clicks: 2)
        mouse(.leftMouseUp, middle(frame(subB)), clicks: 2)
        check("\(name) tabs: a second click keeps the file looked at", page.current == subB && page.passing == nil,
              "shown \(page.current.map(fileName) ?? "none"), looked at \(page.passing.map(fileName) ?? "none")")
        // The strip has what the second click changed (the file kept, in sight alone) on SwiftUI's next update.
        let caughtUp = await waitHeaders(until: { tabs.shows?.current == subB && tabs.shows?.passing == nil && tabs.shows?.columns == [subB] })
        let menu = tabs.menu(for: subB).items
        check("\(name) tabs: its menu", menu.map(\.title) == ["Open to the Side", "Show Alone", "Close"] && menu.map(\.isEnabled) == [false, false, true],
              "strip caught up \(caughtUp), columns \(page.columns.map(fileName)): " + menu.map { "\($0.title) \($0.isEnabled)" }.joined(separator: ", "))

        // Dragged along the strip, a tab takes the place of the one whose middle the pointer passed.
        let first = page.tabs.first
        mouse(.leftMouseDown, middle(frame(a)))
        mouse(.leftMouseDragged, CGPoint(x: frame(b).maxX - 2, y: frame(b).midY))
        mouse(.leftMouseUp, CGPoint(x: frame(b).maxX - 2, y: frame(b).midY))
        check("\(name) tabs: a tab dragged past another's middle takes its place", first == a && page.tabs.firstIndex(of: a) == 1,
              "first was \(first.map(fileName) ?? "none"), now \(page.tabs.map(fileName)); a at \(frame(a)), b at \(frame(b))")

        // Its close button, and "+", once the strip has the new order.
        _ = await waitHeaders(until: { tabs.shows?.tabs == page.tabs })
        // A tab not shown, with no edits: its button is there once the pointer is over it, not before.
        func closeButton(_ path: String) -> CGPoint {
            let tab = frame(path)
            return CGPoint(x: tab.maxX - TabsCanvas.padding - TabsCanvas.close / 2, y: tab.midY)
        }
        mouse(.leftMouseDown, closeButton(a))
        mouse(.leftMouseUp, closeButton(a))
        let noButton = page.tabs.contains(a) && page.current == a // no button there yet: the click was the tab's
        mouse(.mouseMoved, closeButton(b))
        mouse(.leftMouseDown, closeButton(b))
        mouse(.leftMouseUp, closeButton(b))
        check("\(name) tabs: a tab's button is there under the pointer, and closes it", noButton && !page.tabs.contains(b) && page.current == a,
              "a click where an unseen button is showed its tab: \(noButton); \(page.tabs.map(fileName)), shown \(page.current.map(fileName) ?? "none")")
        let open = page.tabs.count
        let made = press("New File", on: tabsCanvas)
        check("\(name) tabs: \"+\" makes a new text", made && page.tabs.count == open + 1, "pressed \(made); \(page.tabs.map(fileName))")
        if let untitled = page.tabs.last { page.close(untitled) }
    }

    // MARK: The web pane's header and the Files pane's

    private static func webHeader(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas web header"
        let session = workspace.newWebPane()
        defer { workspace.close(session.id) }
        guard await waitHeaders(until: { HeaderCanvas.Coordinator.find(session.id).map { !labels($0.strip.canvas!).isEmpty } ?? false }),
              let header = HeaderCanvas.Coordinator.find(session.id), let canvas = header.strip.canvas else {
            return check(name, false, "no header on the canvas for the page")
        }
        let read = labels(canvas)
        check("\(name): VoiceOver reads its title, its page's buttons, then the pane's", Array(read.prefix(4)) == ["Web", "Back", "Forward", "Reload"]
              && read.last == "Close Pane", read.joined(separator: ", "))
        check("\(name): Back and Forward are off on a page with nowhere to go",
              off("Back", on: canvas) && off("Forward", on: canvas), "")
        // Full Keyboard Access stops at the buttons that can be pressed, as at SwiftUI's: on a blank page Back, Forward and
        // Reload are off, and Maximize in a tab of one pane; never the title.
        let regions = header.regions()
        let stops = regions.filter(\.keyFocus).map(\.id)
        let buttons = regions.filter { $0.enabled && $0.accessibilityRole != .staticText }.map(\.id)
        check("\(name): Tab stops at the buttons that are on, and goes on past them",
              stops == buttons && stops.last == "close" && !stops.contains("nav.reload") && !canvas.tabWraps,
              "stops \(stops.joined(separator: ", ")); buttons on \(buttons.joined(separator: ", "))")
        let laid = header.layout(header.element?.frame ?? .zero)
        // SwiftUI's address field where the canvas left the capsule's room, in the canvas: padded 8 in from its capsule,
        // as the old header had it, and a plain TextField's NSTextField reaches 2 points past its SwiftUI frame (its cell's inset), so 6.
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        let address = canvas.window?.contentView.map(fields)?.map { canvas.convert($0.bounds, from: $0) }
            .first { $0.intersects(canvas.bounds) && $0.minX > (laid.title?.rect.maxX ?? 0) }
        check("\(name): the address has the room the canvas leaves it, beside a title of 160",
              laid.field.map { field in address.map { abs($0.minX - (field.minX + 6)) <= 1 && abs($0.maxX - (field.maxX - 6)) <= 1 } ?? false } ?? false
                  && laid.handle.width == HeaderCanvas.Coordinator.webTitle,
              "canvas capsule \(laid.field.map { "\($0)" } ?? "none"), SwiftUI's field \(address.map { "\($0)" } ?? "none"), title frame \(laid.handle.width)")
        var drag: CanvasDrag?
        if let element = header.element {
            let carries = element.drag
            element.drag = { point in
                drag = carries?(point)
                return CanvasDrag(items: [], frame: .zero)
            }
            let start = CGPoint(x: laid.title?.rect.midX ?? 0, y: laid.title?.rect.midY ?? 0)
            mouse(.leftMouseDown, start, on: canvas)
            mouse(.leftMouseDragged, CGPoint(x: start.x + 20, y: start.y + 10), on: canvas)
            mouse(.leftMouseUp, CGPoint(x: start.x + 20, y: start.y + 10), on: canvas)
            element.drag = carries
        }
        let dragged = (drag?.items.first as? NSPasteboardItem)?.data(forType: Dragged.pasteboardType)
            .flatMap { try? JSONDecoder().decode(Dragged.self, from: $0) }
        check("\(name): its title drags the pane", dragged?.id == session.id, "")
    }

    /// The Files pane's header is a host's (no host here): its view, in a window of its own, on a folder of this Mac,
    /// with the parts a local pane's buttons give it.
    private static func filesHeader(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas Files header"
        let folder = FileManager.default.temporaryDirectory.appending(path: "soltz-files-header-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let deep = folder.appending(path: "a/b")
        try? FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        var path = deep.standardizedFileURL.path(percentEncoded: false)
        if path.hasSuffix("/") { path.removeLast() }
        let start = path, a = (path as NSString).deletingLastPathComponent
        let shell = workspace.newLocalTerminal()
        defer { workspace.close(shell.id) }
        var parts = FilesHeaderBridge.parts(shell, workspace)
        var dragged: CGPoint?
        parts.drag = { point, _ in
            dragged = point
            return CanvasDrag(items: [], frame: .zero) // nothing dragged for real: it would follow the real pointer
        }
        let binding = Binding(get: { path }, set: { path = $0 })
        let host = NSHostingView(rootView: FilePaneView(provider: LocalFileProvider(), path: binding, cards: .soltz)
            .environment(\.filesStyle, .soltz).environment(\.filesHeaderParts, parts).frame(width: 640, height: 300))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        defer { window.contentView = nil }
        func canvases(_ view: NSView) -> [CanvasView] { (view as? CanvasView).map { [$0] } ?? view.subviews.flatMap(canvases) }
        func row() -> CanvasView? { canvases(host).first { labels($0).contains("More") } }
        let leaf = (start as NSString).lastPathComponent
        guard await waitHeaders(until: { row().map { labels($0).contains(leaf) } ?? false }), let canvas = row() else {
            return check(name, false, "no header row on the canvas: \(canvases(host).map { labels($0).joined(separator: ", ") })")
        }
        let read = labels(canvas)
        let grouped = spoken(canvas).first { $0.accessibilityLabel() == "Folder path" }?.accessibilityChildren()?
            .compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() } ?? []
        check("\(name): VoiceOver reads the title, the path's buttons, its parts in \"Folder path\", More and the pane's buttons",
              read.first == workspace.fileLabel(shell) && read.contains("Enclosing Folder") && grouped.contains("a") && grouped.contains(leaf)
                && read.contains("More") && read.last == "Close Pane", read.joined(separator: ", "))
        check("\(name): Back is off before the pane has moved", off("Back", on: canvas), labels(canvas).joined(separator: ", "))
        let opened = press("a", on: canvas)
        check("\(name): a part of the path opens its folder", opened && path == a, "pressed \(opened): \(path) for \(a)")
        // Back is on once SwiftUI has drawn the move: pressed as soon as it takes the press.
        let back = await waitHeaders(until: { press("Back", on: canvas) })
        let returned = await waitHeaders(until: { path == start && labels(canvas).contains(leaf) })
        check("\(name): and Back takes it back", back && returned, "Back pressed \(back); \(path), read: \(labels(canvas).joined(separator: ", "))")
        // The title drags the pane: driven by the mouse.
        if let title = spoken(canvas).first(where: { $0.accessibilityLabel() == workspace.fileLabel(shell) }) {
            let frame = title.accessibilityFrame()
            let inCanvas = canvas.convert(window.convertFromScreen(frame), from: nil)
            let point = CGPoint(x: inCanvas.midX, y: inCanvas.midY)
            mouse(.leftMouseDown, point, on: canvas)
            mouse(.leftMouseDragged, CGPoint(x: point.x + 20, y: point.y), on: canvas)
            mouse(.leftMouseUp, CGPoint(x: point.x + 20, y: point.y), on: canvas)
        }
        check("\(name): its title drags the pane", dragged != nil, "")
        // The folder shown, pressed, is its path to type: SwiftUI's field over the path.
        let shown = await waitHeaders(until: { labels(canvas).contains(leaf) })
        let pressed = press(leaf, on: canvas)
        func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
        let typing = await waitHeaders(until: { fields(host).contains { $0.isEditable } && !labels(canvas).contains(leaf) })
        check("\(name): the folder shown, pressed, is its path to type", typing,
              "\(leaf) shown \(shown), pressed \(pressed); path \(path); fields \(fields(host).count) (editable \(fields(host).filter(\.isEditable).count)); read: \(labels(canvas).joined(separator: ", "))")
    }
}
#endif
