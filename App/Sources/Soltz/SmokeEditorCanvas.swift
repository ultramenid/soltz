// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CodeEditTextView
import SoltzCanvas

// Test harness: compiled only into SoltzTest.app (SOLTZ_HARNESS), as Smoke.swift.
#if SOLTZ_HARNESS
extension Smoke {
    /// The editor's text and gutter on the canvas (CodeEditTextView's `TextView+Canvas.swift`, CodeEditSourceEditor's
    /// `GutterView+Canvas.swift`), used as a user uses it, on a file of 3000 lines made in the run's own folder: no line
    /// is a view of its own and the canvas draws the text; what is typed, an input method's marked text, a selection and
    /// ⌘D's cursors are drawn; a line landed on is in sight and drawn; a scroll moves the text's and the gutter's
    /// canvases with it; wrapping makes a long line taller. Nothing here runs a loop of
    /// its own inside the task (no click in the text: a text view's click tracks the mouse in one).
    static func canvasEditor(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas editor"
        let folder = dataDir.appending(path: "editor-canvas")
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var lines = (1...3000).map { "let value\($0) = \($0) * 2 // line \($0)" }
        lines[9] = "let long = \"" + String(repeating: "a long line of words ", count: 30) + "\""
        let file = folder.appending(path: "big.swift"), path = file.path(percentEncoded: false)
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)

        func until(_ done: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(6)
            while !done() {
                if Date() > deadline { return false }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }
        guard let session = workspace.newEditorPane(from: nil, in: folder.path(percentEncoded: false)), let page = session.editor,
              await until({ !page.listed.isEmpty }) else { return check(name, false, "no editor on the folder") }
        defer { workspace.close(session.id) }
        page.open(path, keep: true)
        guard await until({ page.open[path]?.view?.window != nil }), let opened = page.open[path], let view = opened.view,
              let window = view.window, let scroll = view.enclosingScrollView else { return check(name, false, "the file's text view") }
        func canvases(_ view: NSView) -> [CanvasView] { (view as? CanvasView).map { [$0] } ?? view.subviews.flatMap(canvases) }
        func ink(_ canvas: CanvasView, rows: ClosedRange<CGFloat>? = nil) -> Int {
            guard let image = canvas.image(scale: 2), let data = image.dataProvider?.data as Data? else { return -1 }
            let from = rows.map { Int($0.lowerBound * 2) } ?? 0, to = rows.map { Int($0.upperBound * 2) } ?? image.height
            var total = 0
            for y in max(from, 0)..<min(to, image.height) { for x in 0..<image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) } }
            return total
        }
        guard let text = view.subviews.compactMap({ $0 as? CanvasView }).first,
              let gutter = scroll.subviews.flatMap(canvases).first(where: { $0 !== text && !$0.isDescendant(of: view) }) else {
            func tree(_ view: NSView, _ depth: Int = 0) -> [String] {
                guard depth < 6 else { return [] }
                return ["\(String(repeating: " ", count: depth))\(type(of: view))\(view.isHidden ? " hidden" : "")"] + view.subviews.flatMap { tree($0, depth + 1) }
            }
            return check(name, false, "no canvas in the text view or the gutter (TextCanvas.isOn \(TextCanvas.isOn)); the scroll view's tree: \(tree(scroll).joined(separator: ", "))")
        }
        // A canvas covers what is in sight (with a margin above and below it: `TextView.canvasMargin`), the gutter's as
        // far up and down as the text's, across the gutter.
        func covers(_ frame: CGRect, _ sight: CGRect) -> Bool {
            frame.minY <= sight.minY + 0.5 && frame.maxY >= sight.maxY - 0.5 && frame.minX <= sight.minX + 0.5 && frame.maxX >= sight.maxX - 0.5
        }
        let gutterSight = { gutter.superview?.visibleRect ?? .zero }
        let textInGutter = { gutter.superview.map { $0.convert(text.frame, from: view) } ?? .zero }
        func gutterFollows() -> Bool {
            covers(gutter.frame, gutterSight()) && abs(gutter.frame.minY - textInGutter().minY) < 0.5 && abs(gutter.frame.maxY - textInGutter().maxY) < 0.5
        }

        // 1. No line is a view of its own; the canvas lies over the part in sight and draws its text.
        let noViews = !view.subviews.contains { $0 is LineFragmentView }
        let placed = covers(text.frame, view.visibleRect) && text.frame.height > 0
        let drawn = ink(text) > 10_000 && ink(gutter) > 1_000
        // And on screen: the window as the window server has it, where the text is in sight (right of the gutter), has
        // text in it. The canvases' own pictures had text while the screen showed none (a surface left 0 by AppKit's
        // autoresizing), which `drawn` could not see.
        func presentedInk() -> Int {
            typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
            // shortcut: the call is obsoleted in the SDK, as Snapshot.swift's capture says; looked up at run time.
            guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return -1 }
            let ids = [UnsafeRawPointer(bitPattern: UInt(window.windowNumber))]
            guard let array = ids.withUnsafeBufferPointer({ CFArrayCreate(nil, UnsafeMutablePointer(mutating: $0.baseAddress), $0.count, nil) }),
                  let image = unsafeBitCast(symbol, to: Capture.self)(.null, array, 1 << 0 | 1 << 3)?.takeRetainedValue(),
                  let data = image.dataProvider?.data as Data? else { return -1 }
            let scale = CGFloat(image.width) / window.frame.width, bytes = image.bitsPerPixel / 8
            let sight = view.visibleRect, gutterRight = view.convert(gutter.bounds, from: gutter).maxX
            let lines = view.convert(sight.divided(atDistance: max(gutterRight - sight.minX, 0), from: .minXEdge).remainder, to: nil)
            let x0 = max(Int(lines.minX * scale), 0), x1 = min(Int(lines.maxX * scale), image.width)
            let y0 = max(Int((window.frame.height - lines.maxY) * scale), 0), y1 = min(Int((window.frame.height - lines.minY) * scale), image.height)
            guard x0 < x1, y0 < y1 else { return 0 }
            var greens: [UInt8] = []
            for y in stride(from: y0, to: y1, by: 1) { for x in stride(from: x0, to: x1, by: 1) { greens.append(data[y * image.bytesPerRow + x * bytes + 1]) } }
            let ground = Int(greens.sorted()[greens.count / 2]) // the glass behind the text: what most of it is
            return greens.count { abs(Int($0) - ground) > 50 } // the text's strokes
        }
        let presented = await until { presentedInk() > 2_000 }

        // 2. What is typed is drawn: the first line's ink changes.
        window.makeFirstResponder(view)
        view.selectionManager.setSelectedRanges([NSRange(location: 0, length: 0)])
        let lineRow = { (line: Int) -> ClosedRange<CGFloat> in
            let y = (view.layoutManager.textLineForIndex(line)?.yPos ?? 0) - text.frame.minY
            return y...(y + (view.layoutManager.textLineForIndex(line)?.height ?? 16))
        }
        let before = ink(text, rows: lineRow(0))
        view.insertText("typed ", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typed = await until { view.textStorage.string.hasPrefix("typed let") && ink(text, rows: lineRow(0)) > before }

        // 3. An input method's marked text is underlined, then committed.
        let unmarked = ink(text, rows: lineRow(0))
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        let marked = await until { ink(text, rows: lineRow(0)) > unmarked }
        view.insertText("か", replacementRange: NSRange(location: NSNotFound, length: 0))
        let committed = await until { view.textStorage.string.hasPrefix("typed か") && !view.hasMarkedText() }

        // 4. A selection is filled; ⌘D makes more cursors, each drawn.
        let plain = ink(text, rows: lineRow(1))
        view.selectionManager.setSelectedRanges([NSRange(location: (view.textStorage.string as NSString).range(of: "value2").location, length: 6)])
        let selected = await until { ink(text, rows: lineRow(1)) > plain }
        for _ in 0..<2 {
            if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                                          context: nil, characters: "d", charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2) {
                _ = page.takes(key)
            }
        }
        let cursors = await until { view.selectionManager.textSelections.count == 3 }
        // And a key typed is typed at each of them, and each line drawn again. (The key goes to the view as AppKit
        // hands it on: a test's window is not key, so the app's own sending would not reach it.)
        let cursorLines = view.selectionManager.textSelections.compactMap { view.layoutManager.textLineForOffset($0.range.location)?.index }
        let inked = cursorLines.map { ink(text, rows: lineRow($0)) }
        window.makeFirstResponder(view)
        if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, characters: "Q", charactersIgnoringModifiers: "Q", isARepeat: false, keyCode: 12) {
            view.keyDown(with: key)
        }
        let typedAtEach = await until {
            view.textStorage.string.components(separatedBy: "Q").count - 1 == 3 && zip(cursorLines, inked).allSatisfy { ink(text, rows: lineRow($0)) != $1 }
        }
        // A Return too, and the three cursors stay for what is typed next (the editor's filters set one selection).
        view.insertNewline(nil)
        let returned = view.selectionManager.textSelections.count == 3
        let typing = "\(view.textStorage.string.components(separatedBy: "Q").count - 1) of 3 typed, \(view.selectionManager.textSelections.count) cursors after a Return, cursorLines \(cursorLines) ink \(inked) to \(cursorLines.map { ink(text, rows: lineRow($0)) })"
        // Escape leaves one cursor, ⇧⌘L selects every place the text is, and ⌘U takes back the one ⌘D added.
        func press(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                          context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
                _ = page.takes(key)
            }
        }
        press("\u{1b}", 53)
        let escaped = view.selectionManager.textSelections.count == 1
        let firstQ = NSRange(location: (view.textStorage.string as NSString).range(of: "Q").location, length: 1)
        view.selectionManager.setSelectedRanges([firstQ])
        press("l", 37, [.command, .shift])
        let everyPlace = view.selectionManager.textSelections.count
        view.selectionManager.setSelectedRanges([firstQ])
        press("d", 2, .command)
        let addedOne = view.selectionManager.textSelections.count
        press("u", 32, .command)
        let undone = addedOne == 2 && view.selectionManager.textSelections.map(\.range) == [firstQ]
        let cursorKeys = escaped && everyPlace == 3 && undone

        // 5. A line landed on is in sight, and drawn there.
        page.open(path, at: 2000)
        let landed = await until {
            guard let line = view.layoutManager.textLineForIndex(1999) else { return false }
            return text.frame.minY <= line.yPos && line.yPos < text.frame.maxY && ink(text, rows: lineRow(1999)) > 0
        }

        // 6. A scroll moves both canvases with the view: at the display's next refresh, once however many events came,
        // the picture moving with the text meanwhile.
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 4000.5))
        scroll.reflectScrolledClipView(scroll.contentView)
        // Scrolled there (the clip view puts its bounds on the pixel: 4001 for 4000.5), both canvases following.
        let moved = await until { abs(view.visibleRect.minY - 4000.5) <= 1 && covers(text.frame, view.visibleRect) && gutterFollows() }
        let inks = (text: ink(text), gutter: ink(gutter))
        let followed = moved && inks.text > 10_000 && inks.gutter > 1_000
        let seen = "text at \(text.frame) for \(view.visibleRect) in sight, gutter at \(gutter.frame) for \(gutterSight()) and the text's \(textInGutter()), ink \(inks)"

        // 7. Wrapping makes the long line taller.
        scroll.contentView.scroll(to: .zero)
        let longLine = { view.layoutManager.textLineForOffset((view.textStorage.string as NSString).range(of: "let long").location) } // moved by the Returns above
        let single = longLine()?.height ?? 0
        page.wraps = true
        let wrapped = await until { (longLine()?.height ?? 0) > single * 2 }
        page.wraps = nil

        check("the canvas editor: no line is a view and the canvas draws the text and the gutter, on screen; typing, marked text, a selection and ⌘D's cursors are drawn, and Escape, ⇧⌘L and ⌘U act on the cursors; a line landed on is drawn in sight; a scroll moves both canvases; wrapping makes a long line taller",
              noViews && placed && drawn && presented && typed && marked && committed && selected && cursors && typedAtEach && returned && cursorKeys && landed && followed && wrapped,
              "no views \(noViews), placed \(placed), drawn \(drawn), on screen \(presented) (\(presentedInk()) pixels of text), typed \(typed), marked \(marked), committed \(committed), selected \(selected), cursors \(cursors), typed at each \(typedAtEach) and kept \(returned) (\(typing)), Escape to one \(escaped), ⇧⌘L \(everyPlace) of 3, ⌘U after ⌘D's \(addedOne) \(undone), landed \(landed), followed \(followed) (\(seen)), wrapped \(wrapped)")
        opened.dirty = false // nothing to ask about as it closes
    }
}
#endif
