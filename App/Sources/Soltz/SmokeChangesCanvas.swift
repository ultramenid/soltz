// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

// Test harness: compiled only into SoltzTest.app (SOLTZ_HARNESS), as Smoke.swift.
#if SOLTZ_HARNESS
extension Smoke {
    /// The Changes tab on the canvas (`ChangesCanvas`), used as a user uses it, in a repository made in the run's own
    /// folder: the diffs are read as they come into view; the old side of a change is on red and the new on green; a
    /// click on a new line's number begins a comment, typed in its field, which follows a scroll; a click on a line's
    /// text is a text view to select in; an arrow shows more of the file, the rows on screen staying where they were;
    /// the chevron folds a file; Open File opens it; VoiceOver reads the lines and comments on one. The Changes tab is
    /// always the canvas.
    static func canvasChanges(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let folder = dataDir.appending(path: "changes-canvas"), git = GitRunner.local, path = folder.path(percentEncoded: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var lines = (1...60).map { "line \($0)" }
        func write(_ name: String, _ text: [String]) { try? (text.joined(separator: "\n") + "\n").write(to: folder.appending(path: name), atomically: true, encoding: .utf8) }
        write("lines.txt", lines)
        guard await git.run(["init", "-q", "-b", "work"], path) != nil, await git.run(["add", "."], path) != nil,
              await git.run(["-c", "user.name=Soltz", "-c", "user.email=smoke@soltz.invalid", "commit", "-qm", "First"], path) != nil
        else { return check("the canvas Changes view: a repository to change", false, "no git") }
        lines[9] = "line 10 changed"
        lines[24] = "line 25 " + String(repeating: "and a few more words ", count: 24) // wraps
        lines[39] = "line forty"
        write("lines.txt", lines)
        write("new.txt", (1...80).map { "new \($0)" })
        // Files far down, past new.txt's 80 lines: their diffs are read only once they are scrolled to.
        let far = (1...30).map { String(format: "zz%02d.txt", $0) }
        for name in far { write(name, ["far"]) }
        let changed = 2 + far.count

        guard let session = workspace.newEditorPane(from: nil, in: path), let page = session.editor,
              await until({ page.changes?.count == changed }) else { return check("the canvas Changes view: an editor on the repository", false, "") }
        defer { page.comments = []; workspace.close(session.id) }
        page.showChanges(true)
        func canvases(_ view: NSView) -> [ChangesCanvasView] { (view as? ChangesCanvasView).map { [$0] } ?? view.subviews.flatMap(canvases) }
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }),
              await until({ window.contentView.map(canvases)?.contains { !$0.isHiddenOrHasHiddenAncestor } == true }),
              let canvas = window.contentView.map(canvases)?.first(where: { !$0.isHiddenOrHasHiddenAncestor }),
              let coordinator = canvas.coordinator else { return check("the canvas Changes view: drawn on a canvas", false, "") }
        let list = coordinator.list
        let old = page.root + "/lines.txt", added = page.root + "/new.txt", last = page.root + "/" + far[far.count - 1]

        // 1. Every changed file's diff is read as the view opens, the one far down too, without a scroll to it
        // (`loadDiffs`: read as rows came in sight, files grew under the fingers); its lines are rows of their own heights.
        let loaded = await until { page.diffs[old] != nil && page.diffs[added] != nil && coordinator.items.contains(.rule(added, 0))
            && list.rowCount == coordinator.items.count }
        let unscrolled = list.offset
        let all = await until { page.diffs[last] != nil && page.diffs.count == page.changes?.count }
        let eagerly = all && list.offset == unscrolled
        func row(_ item: DiffItem) -> Int? { coordinator.items.firstIndex(of: item) }
        func lineRow(_ path: String, _ index: Int, old isOld: Bool) -> Int? {
            coordinator.items.firstIndex { if case .line(path, index, let side) = $0 { side == nil || side == isOld } else { false } }
        }
        let header = row(.header(old)).map { list.rect(ofRow: $0).height }, rule = row(.rule(old, 7)).map { list.rect(ofRow: $0).height }
        check("the canvas Changes view reads every diff as it opens, one far down unscrolled to; a header is 30 points tall, a rule 7",
              loaded && eagerly && header == 30 && rule == 7,
              "loaded \(loaded), all read \(all) (\(page.diffs.count) of \(page.changes?.count ?? -1)), header \(header ?? -1), rule \(rule ?? -1)")

        // 2. The old side of a changed line is on red, the new on green.
        func tint(_ rect: CGRect) -> (red: Int, green: Int) {
            guard let image = canvas.image(scale: 2), let data = image.dataProvider?.data as Data? else { return (0, 0) }
            var (red, green) = (0, 0)
            for y in Int(rect.minY * 2)..<Int(rect.maxY * 2) where y >= 0 && y < image.height {
                for x in Int(rect.minX * 2)..<Int(rect.maxX * 2) where x >= 0 && x < image.width {
                    let at = y * image.bytesPerRow + x * 4 // blue, green, red, alpha
                    (red, green) = (red + Int(data[at + 2]), green + Int(data[at + 1]))
                }
            }
            return (red, green)
        }
        func side(_ row: Int, old isOld: Bool) -> CGRect {
            let rect = list.rect(ofRow: row)
            guard case .line(_, _, nil) = coordinator.items[row] else { return rect } // one column: the row is the side
            let half = (rect.width - 1) / 2
            return CGRect(x: isOld ? rect.minX : rect.minX + half + 1, y: rect.minY, width: half, height: rect.height)
        }
        try? await Task.sleep(for: .milliseconds(300))
        let red = lineRow(old, 9, old: true).map { tint(side($0, old: true)) }, green = lineRow(old, 9, old: false).map { tint(side($0, old: false)) }
        check("the canvas Changes view: a line taken out is on red, the line put in its place on green",
              (red.map { $0.red > $0.green } ?? false) && (green.map { $0.green > $0.red } ?? false), "red side \(String(describing: red)), green side \(String(describing: green))")

        // Clicks, as the mouse makes them.
        func click(_ point: CGPoint, count: Int = 1) {
            let at = canvas.convert(point, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: count, pressure: 1) else { continue }
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
        }
        func region(_ row: Int?, where test: (RowRegion) -> Bool) -> RowRegion? {
            row.flatMap { index in list.regions?(index, list.rect(ofRow: index)).first(where: test) }
        }
        func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }

        // 3. A new line's number: its tooltip, and a click begins a comment, whose field has the keys and follows a scroll.
        let commentRow = lineRow(old, 9, old: false)
        var tip: String?, typed = false, follows = false, focused = false, holder = "none"
        if let number = region(commentRow, where: { $0.toolTip == ChangesCanvas.Coordinator.commentTip }) {
            list.hover(at: center(number.rect))
            tip = canvas.toolTip
            list.hover(at: nil)
            click(center(number.rect))
            let begun = await until { page.comments.count == 1 && page.comments.first?.line == 9 }
            let host = await until { canvas.subviews.contains { $0 is ChangesCommentText } } ? canvas.subviews.first { $0 is ChangesCommentText } : nil
            _ = await until { (window.firstResponder as? NSView)?.isDescendant(of: host ?? canvas) == true && host != nil }
            focused = (window.firstResponder as? NSView).map { host.map($0.isDescendant(of:)) ?? false } ?? false
            holder = window.firstResponder.map { responder in
                // A field editor stands for its field: name the field and the views it is in.
                let field = ((responder as? NSTextView)?.delegate as? NSView) ?? responder as? NSView
                var chain: [String] = [], view = field
                while let at = view, chain.count < 6 { chain.append("\(type(of: at))"); view = at.superview }
                return "\(type(of: responder)) of \((field as? NSTextField)?.placeholderString ?? "?") \(chain.joined(separator: " < "))"
            } ?? "none"
            // Typed only where it would land in the comment: else it went to whatever had the keys (the sidebar's search).
            if focused { (window.firstResponder as? NSTextView)?.insertText("Say why", replacementRange: NSRange(location: NSNotFound, length: 0)) }
            let said = await until { page.comments.first?.text == "Say why" }
            typed = begun && said
            if let host, let id = page.comments.first?.id, let at = coordinator.items.firstIndex(of: .comment(id)) {
                let before = host.frame.minY
                // As Snapshot's `scrolling` makes them: a trackpad's, in the window, at a place in it, through the canvas.
                typealias Place = @convention(c) (CGEvent, CGPoint) -> Void
                let place = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map { unsafeBitCast($0, to: Place.self) }
                for delta in [-12, -8] as [Int32] {
                    guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0),
                          let content = window.contentView else { continue }
                    wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1) // in points, not in lines
                    if let field = CGEventField(rawValue: 51) { wheel.setIntegerValueField(field, value: Int64(window.windowNumber)) }
                    let inWindow = canvas.convert(center(list.frame), to: nil)
                    place?(wheel, CGPoint(x: inWindow.x, y: content.bounds.height - inWindow.y)) // the window's top left is its origin
                    if let event = NSEvent(cgEvent: wheel) { canvas.scrollWheel(with: event) }
                }
                follows = host.frame.minY != before && list.rect(ofRow: at).contains(host.frame)
                list.scroll(to: 0)
            }
        }
        check("the canvas Changes view: a new line's number says it comments, a click begins a comment with the keys in its field, typed in, following a scroll",
              tip == ChangesCanvas.Coordinator.commentTip && focused && typed && follows,
              "tip \(tip ?? "none"), focused \(focused) (keys: \(holder)), typed \(typed), follows \(follows), comments \(page.comments.map(\.text))")
        page.comments = []
        _ = await until { !coordinator.items.contains { if case .comment = $0 { true } else { false } } }

        // 4. A click on a line's text is a text view over it, under the click; a double click selects a word there.
        var selected = false, over = false
        if let at = lineRow(old, 9, old: false) {
            let rect = side(at, old: false), advance = EditorPalette.font(page.font).maximumAdvancement.width
            // In the line's first word: past the gutter, the number's two digits and the room after them.
            let point = CGPoint(x: rect.minX + ChangesCanvas.gutter + 2 * advance + ChangesCanvas.pad + 2.5 * advance, y: rect.minY + 4)
            // The text view's own tracking loop, driven by made-up events in a test run, broke the run (a corrupted stack):
            // so the view is put over the line as a press puts it, and a word is selected in it as a double click does.
            if let text = coordinator.beginSelection(at: point) {
                over = text.string == "line 10 changed" && text.superview === canvas && coordinator.selecting?.view === text
                text.setSelectedRange(NSRange(location: 1, length: 0))
                text.selectWord(nil)
                selected = text.selectedRange().length > 0
            }
            coordinator.letGoOfSelection()
        }
        check("the canvas Changes view: a press on a line's text puts it in a text view to select in, where a word is selected",
              over && selected, "over \(over), selected \(selected)")

        // 5. An arrow at a run's top shows five more lines above it; the row at the top of the view stays where it was.
        var revealed = false, kept = false
        func anyRow(_ index: Int) -> Int? { coordinator.items.firstIndex { if case .line(old, index, _) = $0 { true } else { false } } }
        if let first = anyRow(37) {
            list.scroll(to: list.offset + list.rect(ofRow: first).minY - list.frame.minY - 10)
            let top = list.row(at: CGPoint(x: list.frame.minX, y: list.frame.minY)).map { coordinator.items[$0] }
            let was = top.flatMap(row).map { list.rect(ofRow: $0).minY }
            let shown = page.diffs[old]?.shown.count ?? 0
            if let arrow = region(first, where: { $0.id == "arrow0" }) { click(center(arrow.rect)) }
            revealed = await until { page.diffs[old]?.shown.count == shown + FileDiff.step && anyRow(32) != nil }
            let now = top.flatMap(row).map { list.rect(ofRow: $0).minY }
            kept = was != nil && now.map { abs($0 - was!) < 0.5 } == true
            list.scroll(to: 0)
        }
        check("the canvas Changes view: an arrow shows five more lines of the file, the row at the top of the view where it was",
              revealed && kept, "revealed \(revealed), kept \(kept)")

        // 6. The chevron folds a file and unfolds it.
        let rows = list.rowCount
        if let fold = region(row(.header(old)), where: { $0.id == "fold" }) { click(center(fold.rect)) }
        let folded = await until { list.rowCount < rows && lineRow(old, 9, old: true) == nil }
        if let fold = region(row(.header(old)), where: { $0.id == "fold" }) { click(center(fold.rect)) }
        let unfolded = await until { list.rowCount == rows }
        check("the canvas Changes view: the chevron folds a file's lines away and brings them back", folded && unfolded,
              "folded \(folded), unfolded \(unfolded)")

        // 6b. A file folded with a comment on it takes the comment's field out of the canvas; a refresh while folded reads
        // its diff with every other file's (`loadDiffs`), not as it comes in sight, and unfolded its lines are there at
        // once; the comment comes back.
        var hidden = false, reread = false, back = false
        page.comment(on: old, line: 9)
        if await until({ canvas.subviews.contains { $0 is ChangesCommentText } }),
           let fold = region(row(.header(old)), where: { $0.id == "fold" }) {
            click(center(fold.rect))
            hidden = await until { lineRow(old, 9, old: true) == nil && !canvas.subviews.contains { $0 is ChangesCommentText } }
            await page.refreshGit() // returns once every diff is read
            let kept = page.diffs[old] != nil && page.diffs[added] != nil
            if let unfold = region(row(.header(old)), where: { $0.id == "fold" }) { click(center(unfold.rect)) }
            let read = await until { lineRow(old, 9, old: true) != nil }
            reread = kept && read
            back = await until { canvas.subviews.contains { $0 is ChangesCommentText } }
        }
        page.comments = []
        check("the canvas Changes view: a comment's field goes with its folded file and comes back with it; a refresh while folded reads its diff with the rest",
              hidden && reread && back, "hidden \(hidden), read again \(reread), back \(back)")

        // 6c. A narrower list wraps a long line into more lines: every row is measured again for the width.
        var rewrapped = false, heights: [CGFloat] = []
        if let long = coordinator.items.firstIndex(where: { if case .line(old, 24, _) = $0 { true } else { false } }) {
            let wide = canvas.frame.size
            heights.append(list.rect(ofRow: long).height)
            canvas.setFrameSize(NSSize(width: wide.width - 150, height: wide.height))
            canvas.needsLayout = true
            canvas.layoutSubtreeIfNeeded()
            heights.append(list.rect(ofRow: long).height)
            canvas.setFrameSize(wide)
            canvas.needsLayout = true
            canvas.layoutSubtreeIfNeeded()
            heights.append(list.rect(ofRow: long).height)
            let single = lineRow(old, 7, old: true).map { list.rect(ofRow: $0).height } ?? .greatestFiniteMagnitude
            rewrapped = heights[0] > single * 1.5 && heights[1] > heights[0] && heights[2] == heights[0]
        }
        check("the canvas Changes view: a long line wraps, into more lines when the list is narrower, and back", rewrapped, "heights \(heights)")

        // 7. VoiceOver reads a line by its number, and comments on it.
        let elements = canvas.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement } ?? []
        let read = elements.contains { $0.accessibilityLabel()?.contains("10: line 10 changed") == true }
        let action = elements.lazy.compactMap { $0.accessibilityCustomActions()?.first { $0.name == "Comment on This Line" } }.first
        _ = action?.handler?()
        let commented = await until { page.comments.count == 1 }
        page.comments = []
        check("the canvas Changes view: VoiceOver reads a line as its number and text, and its action comments on it", read && commented,
              "read \(read), action \(action != nil), commented \(commented)")

        // 8. Open File opens the file in the editor.
        if let open = region(row(.header(old)), where: { $0.id == "open" }) { click(center(open.rect)) }
        let opened = await until { page.current == old }
        check("the canvas Changes view: Open File opens the file", opened, "current \(page.current ?? "none")")
    }

    private static func until(_ done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(4)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
