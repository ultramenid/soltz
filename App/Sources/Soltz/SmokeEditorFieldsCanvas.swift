// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// The editor's fields on the canvas (`EditorFieldStrip`), used as a user uses them, in a repository of its own in a
    /// temporary folder. The Find view's top: the keys in its field as it opens, what it says before anything is typed and
    /// when nothing is found, typing finds and the count says where, Return and ⇧Return step, its buttons with tips and ink,
    /// Aa turned on by a click and read selected, ⌘Return opens the line's file, ⇧⌘F gives the field the keys again and
    /// Escape goes back. The quick open's field: the keys, typing lists, the arrows pick, Return opens, Escape puts it
    /// away. A new text's name: the keys, its words read, Escape asks no more, Return makes the file.
    static func canvasEditorFields(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas editor fields"
        let folder = FileManager.default.temporaryDirectory.appending(path: "soltz-fields-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.path(percentEncoded: false), git = GitRunner.local
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = ["a.txt": "needle one\nx\nx\nx\nx\nx\nx\nx\nneedle two\n", "b.txt": "needle b\n", "alpha.txt": "x\n", "alphabet.md": "x\n"]
        for (file, text) in files { try? text.write(to: folder.appending(path: file), atomically: true, encoding: .utf8) }
        func wait(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done() {
                if Date() > deadline { return false }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }
        guard await git.run(["init", "-q"], path) != nil, await git.run(["add", "."], path) != nil,
              await git.run(["-c", "user.name=Soltz", "-c", "user.email=smoke@soltz.invalid", "commit", "-qm", "First"], path) != nil,
              let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }),
              let session = workspace.newEditorPane(from: nil, in: path), let page = session.editor,
              await wait(until: { page.changes != nil && !page.listed.isEmpty }) else { return check(name, false, "no editor on the repository") }
        defer { // nothing of the check's left unsaved: closing would ask, and the next check's closeAll leave the pane
            for file in page.open.values { file.dirty = false }
            workspace.close(session.id)
        }

        func strip(_ id: String) -> EditorFieldView? {
            func find(_ view: NSView) -> EditorFieldView? {
                if let view = view as? EditorFieldView, view.identifier?.rawValue == id, !view.isHiddenOrHasHiddenAncestor { return view }
                return view.subviews.lazy.compactMap(find).first
            }
            return window.contentView.flatMap(find)
        }
        /// The strip `id` once its field has the keys, and the field's editor.
        func keyed(_ id: String) async -> (EditorFieldView, NSTextField, NSTextView, RegionsElement)? {
            guard await wait(until: { strip(id)?.field?.currentEditor() != nil }), let view = strip(id), let field = view.field,
                  let editor = field.currentEditor() as? NSTextView, let parts = (view.root as? EditorFieldStrip.Root)?.parts else { return nil }
            return (view, field, editor, parts)
        }
        func ink(_ canvas: CanvasView, _ rect: CGRect) -> Int {
            guard let image = canvas.image(scale: 2), let data = image.dataProvider?.data as Data? else { return -1 }
            var total = 0
            for y in Int(rect.minY * 2)..<Int(rect.maxY * 2) where y >= 0 && y < image.height {
                for x in Int(rect.minX * 2)..<Int(rect.maxX * 2) where x >= 0 && x < image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) }
            }
            return total
        }
        func click(_ id: String, _ parts: RegionsElement, on canvas: CanvasView) {
            guard let rect = parts.regions().first(where: { $0.id == id })?.rect else { return }
            mouse(.leftMouseDown, CGPoint(x: rect.midX, y: rect.midY), on: canvas)
            mouse(.leftMouseUp, CGPoint(x: rect.midX, y: rect.midY), on: canvas)
        }

        // 1. The Find view's top.
        page.beginFind()
        guard let (bar, field, editor, parts) = await keyed("editor-find-bar") else { return check("\(name): Find", false, "no field with the keys") }
        let sized = bar.bounds.height > EditorFieldStrip.findHeight // the note under it, in the list's place
        let noted = labels(bar).contains("Type what to find in this folder’s files.")
        editor.insertText("needle", replacementRange: editor.selectedRange())
        let found = await wait { page.finding.hits.count == 3 && labels(bar).contains("1/3") && abs(bar.bounds.height - EditorFieldStrip.findHeight) < 0.5 }
        let ids = ["case", "word", "pattern", "before", "next", "count", "close"]
        let drawn = ids.compactMap { id in parts.regions().first { $0.id == id }?.rect }.filter { ink(bar, $0) > 0 }.count == ids.count
        let tips = parts.regions().compactMap(\.toolTip)
        // Return through the field editor, as a key's binding sends it; with ⇧ or ⌘ as the field reads them from the key's
        // event (a posted key reaches no field while the harness's app is not in front).
        let submit = (bar.root as? EditorFieldStrip.Root)?.coordinator
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let returned = await wait { page.finding.picked == 1 }
        submit?.submit(.shift)
        let shifted = await wait { page.finding.picked == 0 }
        click("next", parts, on: bar)
        let nexted = await wait { page.finding.picked == 1 && labels(bar).contains("2/3") }
        click("case", parts, on: bar)
        let cased = await wait { page.finding.matchesCase && spoken(bar).first { $0.accessibilityLabel() == "Match Case" }?.isAccessibilitySelected() == true }
        press("Match Case", on: bar) // VoiceOver's press turns it off again
        let uncased = await wait { !page.finding.matchesCase }
        let read = (bar.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityProtocol)?.accessibilityLabel() ?? ($0 as? NSTextField)?.cell?.accessibilityLabel() }
        editor.selectAll(nil)
        editor.insertText("zzzqqq", replacementRange: editor.selectedRange())
        let nothing = await wait { labels(bar).contains("Nothing found.") && labels(bar).contains("0") }
        editor.selectAll(nil)
        editor.insertText("needle", replacementRange: editor.selectedRange())
        _ = await wait { page.finding.hits.count == 3 }
        page.stepFind(1)
        let line = page.finding.hits[page.finding.picked]
        submit?.submit(.command)
        let opened = await wait { !page.showsFind && page.current == page.root + "/" + line.path }
        check("\(name): the Find view's field has the keys and says what to do; typing finds and the count says where; its buttons drawn with tips; Return and ⇧Return step, a click on Next too; Aa by a click is on and read selected, VoiceOver turns it off; nothing found is said; ⌘Return opens the line's file",
              sized && noted && found && drawn && tips.count == 6 && returned && shifted && nexted && cased && uncased && nothing && opened
                && ["Find", "Match Case", "Whole Word", "Pattern (a regular expression)", "Line Found Before", "Next Line Found", "Back to the File"].allSatisfy(read.contains)
                && read.filter { $0 == "Find" }.count == 1 && field.font == EditorPalette.font(page.font),
              "sized \(sized), noted \(noted), found \(found) (\(page.finding.hits.count)), drawn \(drawn), tips \(tips), return \(returned), shift \(shifted), next \(nexted), case \(cased)/\(uncased), nothing \(nothing), opened \(opened) (\(page.current ?? "none")), read \(read)")

        page.beginFind()
        guard let (_, _, again, _) = await keyed("editor-find-bar") else { return check("\(name): ⇧⌘F again", false, "no field with the keys") }
        again.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let escaped = await wait { !page.showsFind && strip("editor-find-bar") == nil }
        check("\(name): ⇧⌘F gives the Find view's field the keys, Escape goes back to the file", escaped, "shows find \(page.showsFind)")

        // 2. The quick open's field.
        page.beginSearch()
        guard let (search, _, typed, _) = await keyed("editor-search-field") else { return check("\(name): quick open", false, "no field with the keys") }
        _ = await wait(1) { false } // the names are read
        typed.insertText("alp", replacementRange: typed.selectedRange())
        let listed = await wait { page.search?.files == ["alpha.txt", "alphabet.md"] }
        let room = abs(search.bounds.width - (EditorSearchResults.width - 34)) < 0.5 && search.bounds.height == EditorBar.height
        typed.doCommand(by: #selector(NSResponder.moveDown(_:)))
        let down = page.search?.picked == 1
        typed.doCommand(by: #selector(NSResponder.moveUp(_:)))
        let up = page.search?.picked == 0
        typed.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let chosen = await wait { page.search == nil && page.current == page.root + "/alpha.txt" }
        page.beginSearch()
        guard let (_, _, more, _) = await keyed("editor-search-field") else { return check("\(name): quick open again", false, "no field with the keys") }
        more.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let away = await wait { page.search == nil && strip("editor-search-field") == nil }
        check("\(name): the quick open's field has the keys and its room; typing lists, the arrows pick, Return opens, Escape puts it away",
              listed && room && down && up && chosen && away,
              "listed \(listed) (\(page.search?.files ?? [])), room \(room) (\(search.bounds.size)), down \(down), up \(up), chosen \(chosen), away \(away)")

        // 3. A new text's name.
        page.newFile()
        let untitled = page.current
        page.save()
        guard let (naming, _, name1, _) = await keyed("editor-name-field") else { return check("\(name): naming", false, "no field with the keys") }
        let words = labels(naming).contains("Save as \((page.root as NSString).lastPathComponent)/")
        let wide = abs(naming.bounds.width - EditorBarCanvas.width(of: .naming, page)) < 0.5
        name1.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let unasked = await wait { page.naming == nil && strip("editor-name-field") == nil }
        page.save()
        guard let (_, _, name2, _) = await keyed("editor-name-field") else { return check("\(name): naming again", false, "no field with the keys") }
        name2.insertText("new.txt", replacementRange: name2.selectedRange())
        let named = page.naming == "new.txt"
        name2.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let made = await wait { page.naming == nil && FileManager.default.fileExists(atPath: page.root + "/new.txt") && page.current == page.root + "/new.txt"
            && page.open[page.root + "/new.txt"]?.dirty == false } // saved, not only made
        check("\(name): a new text's name has the keys, its words read; Escape asks no more, Return makes the file",
              words && wide && unasked && named && made,
              "words \(words) (\(labels(naming))), wide \(wide), unasked \(unasked), named \(named), made \(made) (untitled \(untitled ?? "none"), current \(page.current ?? "none"), problem \(page.problem ?? "none"))")
    }
}
#endif
