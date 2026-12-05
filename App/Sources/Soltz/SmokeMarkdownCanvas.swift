// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)

extension Smoke {
    /// A Markdown file's preview on the canvas (`MarkdownCanvas`), in a folder of its own in a temporary folder: a row a
    /// block; a link to a file beside it is a link to VoiceOver and opens that file here; a code block wider than its
    /// box is wider than the list (it scrolls sideways); a press on a paragraph's text lays a text view of that text over it.
    static func canvasMarkdown(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas Markdown preview"
        func wait(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done() {
                if Date() > deadline { return false }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "soltz-markdown-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = """
            # Title

            A paragraph with ~~struck~~ words and a [link](other.md) to the file beside it.

            - [x] done
            - [ ] to do

            ```swift
            let wide = "\(String(repeating: "a long line of code ", count: 30))"
            ```

            | A | B |
            |---|---|
            | one | two |
            """
        try? text.write(to: folder.appending(path: "README.md"), atomically: true, encoding: .utf8)
        try? "# Other\n".write(to: folder.appending(path: "other.md"), atomically: true, encoding: .utf8)
        let path = folder.path(percentEncoded: false)
        guard let session = workspace.newEditorPane(from: nil, in: path), let page = session.editor,
              let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }),
              await wait(until: { page.rows.contains { $0.entry.name == "README.md" } }),
              let readme = page.rows.first(where: { $0.entry.name == "README.md" })?.entry else { return check(name, false, "no editor on the folder") }
        defer { workspace.close(session.id) }
        page.open(readme, keep: true)
        _ = await wait { page.current == readme.path }
        page.open[readme.path]?.previewed = true

        func canvases(_ view: NSView) -> [CanvasView] { (view as? CanvasView).map { [$0] } ?? view.subviews.flatMap(canvases) }
        let blocks = Markdown.blocks(text)
        guard await wait(until: {
            (window.contentView.map(canvases)?.first { $0.identifier == MarkdownCanvas.id }?.root as? ListElement)?.rowCount == blocks.count
        }), let canvas = window.contentView.map(canvases)?.first(where: { $0.identifier == MarkdownCanvas.id }) as? MarkdownCanvasView,
              let list = canvas.root as? ListElement, let markdown = canvas.coordinator else {
            return check(name, false, "no canvas with \(blocks.count) rows")
        }
        try? await Task.sleep(for: .milliseconds(300))

        // Rows as tall as their blocks; the code block wider than the list.
        let tall = (0..<blocks.count).allSatisfy { list.rect(ofRow: $0).height > 0 }
        let code = blocks.firstIndex { if case .code = $0.kind { true } else { false } }
        let wide = code.flatMap { list.contentWidthOfRow?($0) }.map { $0 > list.frame.width } ?? false

        // A press on the paragraph's text: a text view of its text over it, with the keys.
        let paragraph = blocks.firstIndex { $0.kind == .paragraph && String($0.text.characters).hasPrefix("A paragraph") }
        var selects = false, selected = ""
        if let paragraph {
            let rect = list.contentRect(ofRow: paragraph)
            if let view = markdown.beginSelection(at: CGPoint(x: rect.minX + list.frame.width / 2 - 100, y: rect.minY + 4)) {
                selected = view.string
                selects = view.string.hasPrefix("A paragraph with struck") && window.firstResponder === view
                markdown.letGoOfSelection()
            }
        }

        // VoiceOver's elements, the rows' and theirs: the heading as a heading, the done task with its box.
        func elements(_ of: [Any]?) -> [NSAccessibilityElement] {
            (of ?? []).compactMap { $0 as? NSAccessibilityElement }.flatMap { [$0] + elements($0.accessibilityChildren()) }
        }
        let read = elements(canvas.accessibilityChildren())
        let heading = read.contains { $0.accessibilityRole() == CanvasAccessibilityElement.heading && $0.accessibilityLabel() == "Title" }
        let task = read.contains { $0.accessibilityLabel() == "☑ done" } && markdown.label(blocks.firstIndex { $0.marker == "☐" } ?? -1) == "☐ to do"

        // The link: VoiceOver's link, and a click on it opens the file beside this one here.
        var link = false, opened = false
        if let paragraph, let region = markdown.regions(paragraph, list.contentRect(ofRow: paragraph)).first {
            link = region.accessibilityRole == .link && region.accessibilityLabel == "link"
                && read.contains { $0.accessibilityRole() == .link && $0.accessibilityLabel() == "link" }
            let location = canvas.convert(CGPoint(x: region.rect.midX, y: region.rect.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
            opened = await wait { page.current?.hasSuffix("other.md") == true }
        }

        check("\(name): a row a block; the code wider than its box scrolls sideways; a press on a paragraph's text gives a text view of it; VoiceOver reads the heading as one and the tasks with their boxes; a link is VoiceOver's link and opens the file beside it here",
              tall && wide && selects && heading && task && link && opened,
              "rows \(list.rowCount) tall \(tall), wide \(wide), selects \(selects) \"\(selected.prefix(30))\", heading \(heading), task \(task), link \(link), opened \(opened) (\(page.current ?? "none"))")
    }
}

#endif
