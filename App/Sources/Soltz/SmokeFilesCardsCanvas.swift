// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// The Files pane's popups as cards on the canvas (`FilesCards.soltz`), opened as a user opens them on the smoke's own
    /// temp folder (`folder`, with its `tree` folder and `tree/sub/deep.txt`): Permissions… from a row's menu (each bit a
    /// box, the octal mode following them and typed, Apply only once something changes, the folder's mode changed), then
    /// Search Subfolders… from the header's "⋯" (what is found as typed, its folder read, nothing found said, Return going
    /// to the file in its own folder).
    static func canvasFileCards(_ shown: ShownList, _ workspace: Workspace, _ folder: String, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas Files cards"
        guard let canvas = shown.view as? CanvasView, let list = canvas.root as? ListElement, let window = canvas.window,
              let pane = workspace.activeSession else { return check(name, false, "no Files list on screen") }
        func sheetCard() -> CardView? {
            func find(_ view: NSView) -> CardView? { (view as? CardView) ?? view.subviews.lazy.compactMap(find).first }
            return NSApp.windows.lazy.compactMap(\.attachedSheet).compactMap { $0.contentView.flatMap(find) }.first
        }
        func elements(_ card: CardView) -> [NSObject & NSAccessibilityProtocol] {
            (card.accessibilityChildren() ?? []).compactMap { $0 as? NSObject & NSAccessibilityProtocol }
        }
        func element(_ card: CardView, _ label: String) -> (NSObject & NSAccessibilityProtocol)? { elements(card).first { $0.accessibilityLabel() == label } }
        func field(_ card: CardView, _ label: String) -> NSTextField? {
            func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            return views(card).compactMap { $0 as? NSTextField }.first { $0.cell?.accessibilityLabel() == label }
        }
        func type(_ text: String, into field: NSTextField?) {
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        func mode(_ path: String) -> Int? { (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? Int }

        // Permissions… of the tree folder, from its row's menu.
        let tree = folder + "/tree"
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tree)
        if let row = (0..<list.rowCount).first(where: { list.typeSelectLabel($0) == "tree" }),
           let event = NSEvent.mouseEvent(with: .rightMouseDown, location: canvas.convert(CGPoint(x: list.rect(ofRow: row).midX, y: list.rect(ofRow: row).midY), to: nil),
                                          modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
           let menu = canvas.menu(for: event) {
            menu.update()
            if let index = menu.items.firstIndex(where: { $0.title == "Permissions…" }) { menu.performActionForItem(at: index) }
            NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        }
        guard await waitFileCards(until: { (sheetCard()?.root as? CardRoot)?.title == "Permissions for “tree”" }), let card = sheetCard(),
              let root = card.root as? CardRoot else {
            return check("\(name): Permissions… opens its card", false, "no card")
        }
        var apply: PillControl? { root.actions.last }
        let read = elements(card).compactMap { $0.accessibilityLabel() }
        let rows = ["Permissions for “tree”", "Owner read", "Group write", "Others execute", "Set user ID", "Sticky", "Octal",
                    "Apply the changes to everything inside", "Cancel", "Apply"]
        let opened = rows.allSatisfy(read.contains) && field(card, "Octal")?.stringValue == "755" && apply?.enabled == false
        _ = element(card, "Others write")?.accessibilityPerformPress()
        let boxed = await waitFileCards(until: { field(card, "Octal")?.stringValue == "757" && apply?.enabled == true })
        type("700", into: field(card, "Octal"))
        let typed = await waitFileCards(until: {
            (element(card, "Group read")?.accessibilityValue() as? NSNumber) == 0 && (element(card, "Owner write")?.accessibilityValue() as? NSNumber) == 1
        })
        _ = element(card, "Apply")?.accessibilityPerformPress()
        let applied = await waitFileCards(until: { sheetCard() == nil && mode(tree) == 0o700 })
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tree)
        check("\(name): Permissions… reads each bit and row, Apply off until a box or the octal mode changes something; a box writes the mode, a mode typed sets the boxes; Apply changes the folder's mode and closes it",
              opened && boxed && typed && applied,
              "missing \(rows.filter { !read.contains($0) }), octal \(field(card, "Octal")?.stringValue ?? "none"), boxed \(boxed), typed \(typed), applied \(applied) (mode \(mode(tree).map { String($0, radix: 8) } ?? "none"))")

        // Search Subfolders… from the header's "⋯".
        _ = await waitFileCards(until: { NSApp.windows.allSatisfy { $0.attachedSheet == nil } })
        func regions(_ element: Element) -> [RegionsElement] { ((element as? RegionsElement).map { [$0] } ?? []) + element.children.flatMap(regions) }
        func canvases(_ view: NSView) -> [CanvasView] { ((view as? CanvasView).map { [$0] } ?? []) + view.subviews.flatMap(canvases) }
        let more = canvases(window.contentView ?? canvas).compactMap(\.root).flatMap(regions).lazy.flatMap { $0.regions() }
            .first { region in region.id == "more" && region.menu != nil }
        if let menu = more?.menu?() {
            menu.update()
            if let index = menu.items.firstIndex(where: { $0.title == "Search Subfolders…" }) { menu.performActionForItem(at: index) }
        }
        guard await waitFileCards(until: { sheetCard()?.firstField.map { ($0 as? NSControl)?.currentEditor() != nil } == true }), let search = sheetCard(),
              let searchField = search.firstField as? NSTextField, let searchRoot = search.root as? SearchSubfoldersCard.SearchRoot else {
            return check("\(name): Search Subfolders… opens its card with the field taking the keys", false, "header menu \(more != nil)")
        }
        let titled = searchRoot.card.title == "Search “left”"
        type("deep", into: searchField)
        let found = await waitFileCards(until: { searchRoot.list.rowCount == 1 && searchRoot.card.note == "1 item" && searchRoot.card.actions.last?.enabled == true })
        let row = searchRoot.list.accessibilityElements(in: search).compactMap { $0 as? NSAccessibilityElement }.first
        let readRow = row?.accessibilityLabel() == "deep.txt" && (row?.accessibilityValue() as? String) == "in tree/sub"
        type("no-such-name", into: searchField)
        let none = await waitFileCards(until: { searchRoot.empty?.title == "No Results for “no-such-name”" && searchRoot.card.actions.last?.enabled == false })
        type("deep", into: searchField)
        _ = await waitFileCards(until: { searchRoot.list.rowCount == 1 })
        (searchField.currentEditor() as? NSTextView)?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let went = await waitFileCards(until: { sheetCard() == nil && pane.filesPath.hasSuffix("/tree/sub") })
        check("\(name): Search Subfolders… finds as typed, reads the item and its folder, says when nothing is found, and Return goes to the file in its folder",
              titled && found && readRow && none && went,
              "titled \(titled) (\(searchRoot.card.title ?? "none")), found \(found) (\(searchRoot.list.rowCount) rows, \(searchRoot.card.note ?? "no note")), read \(readRow) (\(row?.accessibilityLabel() ?? "none")), none \(none), went \(went) (\(pane.filesPath))")
    }

    private static func waitFileCards(_ seconds: Double = 5, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
