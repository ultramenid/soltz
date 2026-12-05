// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)

extension Smoke {
    /// The Find view's list on the canvas (`EditorFindCanvas`), used as a user uses it, in a repository of its own in a
    /// temporary folder: its rows as tall as it lays them out (headers, rules, lines at the terminal's line height, a
    /// long one wrapped); a click on a line round a line found opens nothing, one on a line found opens its file there; the
    /// arrows' line is lit and put in the middle; a file folds by its chevron and opens by its pill; a line found has
    /// its tip; VoiceOver reads and presses it all; what was found is marked; the wheel scrolls it.
    static func canvasFind(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas Find view"
        let folder = FileManager.default.temporaryDirectory.appending(path: "soltz-find-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.path(percentEncoded: false), git = GitRunner.local
        // Ten lines found in a.txt, far enough apart that each is a run of its own under a rule; one too long for a line.
        let hits: Set<Int> = [3, 20, 26, 40, 50, 60, 70, 80, 90, 100]
        let a = (1...105).map { line in
            line == 20 ? "NEEDLExxxxxx" : line == 26 ? "needle " + String(repeating: "a long line of words ", count: 19)
                : hits.contains(line) ? "needle n" : "line \(line)"
        }.joined(separator: "\n") + "\n"
        try? FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        try? a.write(to: folder.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        try? "x\nneedle b\ny\n".write(to: folder.appending(path: "sub/b.txt"), atomically: true, encoding: .utf8)
        guard await git.run(["init", "-q"], path) != nil, await git.run(["add", "."], path) != nil,
              await git.run(["-c", "user.name=Soltz", "-c", "user.email=smoke@soltz.invalid", "commit", "-qm", "First"], path) != nil
        else { return check(name, false, "no git") }
        guard let session = workspace.newEditorPane(from: nil, in: path), let page = session.editor,
              let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }),
              await waitFind(until: { !page.listed.isEmpty }) else { return check(name, false, "no editor on the repository") }
        defer { workspace.close(session.id) }
        page.beginFind()
        page.find("needle")
        guard await waitFind(until: { page.finding.files.count == 2 && !page.finding.looking }) else {
            return check(name, false, "found \(page.finding.files.map(\.path))")
        }
        let files = page.finding.files
        let expected = files.reduce(0) { $0 + 1 + $1.rows.count + $1.rows.filter(\.begins).count }

        // The canvas the view is drawn on: made again each time the Find view comes back.
        func canvases(_ view: NSView) -> [CanvasView] { (view as? CanvasView).map { [$0] } ?? view.subviews.flatMap(canvases) }
        func located() -> (CanvasView, ListElement)? {
            guard let canvas = window.contentView.map(canvases)?.first(where: { $0.identifier == EditorFindCanvas.id && !$0.isHiddenOrHasHiddenAncestor }),
                  let list = canvas.root as? ListElement, list.frame.height > 0 else { return nil }
            return (canvas, list)
        }
        guard await waitFind(until: { located()?.1.rowCount == expected }), var (canvas, list) = located() else {
            return check(name, false, "no canvas with \(expected) rows: \(located().map { "\($0.1.rowCount)" } ?? "none")")
        }
        func send(_ point: CGPoint) { // a click, as the mouse makes one, at a point in the canvas
            let location = canvas.convert(point, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
        }
        func middle(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
        /// Each row's kind as the list is arranged, nothing folded: a file's header, a rule, or a file's line.
        func arranged() -> [(path: String, row: EditorFind.Row?, rule: Bool)] {
            var rows: [(path: String, row: EditorFind.Row?, rule: Bool)] = []
            for file in files {
                rows.append((file.path, nil, false))
                for row in file.rows {
                    if row.begins { rows.append((file.path, nil, true)) }
                    rows.append((file.path, row, false))
                }
            }
            return rows
        }
        func index(of line: Int, in file: String = "a.txt") -> Int? { arranged().firstIndex { $0.path == file && $0.row?.line == line } }
        func header(_ file: String) -> Int? { arranged().firstIndex { $0.path == file && $0.row == nil && !$0.rule } }

        // 1. Rows as the view lays them out: a header 38, a rule 13, a line its text's height at the room it has (the list's
        // width less the gutter and 24) at the terminal's line height, and at least one line.
        let font = EditorPalette.font(page.font), spacing = page.font.lineHeight
        let gutter = 26 + CGFloat(String(files.compactMap(\.rows.last?.line).max() ?? 1).count) * font.maximumAdvancement.width
        let room = list.frame.width - gutter - 24
        let theme = EditorPalette.theme(dark: canvas.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        let expression = page.finding.expression, word = NSColor.controlAccentColor.withAlphaComponent(0.4)
        var heights: [String] = [], tall = false
        for (index, item) in arranged().enumerated() {
            let have = list.rect(ofRow: index).height
            guard let row = item.row else {
                if have != (item.rule ? EditorFindCanvas.ruleHeight : EditorFindCanvas.headerHeight) { heights.append("\(index): \(have)") }
                continue
            }
            let file = files.first { $0.path == item.path }!, at = file.rows.firstIndex(of: row)!
            let found = row.hit ? expression?.matches(in: row.text, range: NSRange(location: 0, length: row.text.utf16.count)).map(\.range) ?? [] : []
            let text = FileDiff.drawn(row.text, file.marks.indices.contains(at) ? file.marks[at] : [], theme: theme, font: font, words: found, word: word)
            let line = TextLayout("0", font: font, lineHeight: spacing).size.height
            let single = TextLayout(text, truncation: .none, lineHeight: spacing)
            let expected = max(line, (single.size.width > room ? TextLayout(text, width: room, truncation: .none, lineHeight: spacing) : single).size.height)
            if abs(have - expected) > 0.5 { heights.append("\(row.line): \(have) for \(expected)") }
            if row.line == 26, item.path == "a.txt" { tall = have > list.rowHeight * 1.5 }
        }
        let rows = heights.isEmpty && tall

        // 6. VoiceOver, at the top: a line found is a button, one round it is read, the header's buttons are there.
        func readable() -> [(label: String, role: NSAccessibility.Role?)] {
            (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }.compactMap { element in
                element.accessibilityLabel().map { ($0, element.accessibilityRole()) }
            }
        }
        let read = readable()
        let voiced = read.contains { $0.label == "3: needle n" && $0.role == .button } && read.contains { $0.label == "1: line 1" && $0.role == .staticText }
            && read.contains { $0.label == "a.txt" } && read.contains { $0.label == "Hide" && $0.role == .button }
            && read.contains { $0.label == "Open File" && $0.role == .button }

        // 5. The tip: over a line found, and over none round it.
        var tips: [String?] = []
        for line in [3, 1] {
            if let row = index(of: line) { list.hover(at: middle(list.rect(ofRow: row))) }
            tips.append(canvas.toolTip)
        }
        list.hover(at: nil)
        let tipped = tips.count == 2 && tips[0] == "Open the file at this line" && tips[1] == nil

        // 7. What was found is marked: NEEDLE in line 20 has more ink under it than the xxxxxx after it.
        func ink(_ rect: CGRect) -> Int {
            guard let image = canvas.image(scale: 2), let data = image.dataProvider?.data as Data? else { return -1 }
            var total = 0
            for y in Int(rect.minY * 2)..<Int(rect.maxY * 2) where y >= 0 && y < image.height {
                for x in Int(rect.minX * 2)..<Int(rect.maxX * 2) where x >= 0 && x < image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) }
            }
            return total
        }
        var marks: [Int] = []
        if let row = index(of: 20) {
            list.scroll(toCenter: row)
            let rect = list.rect(ofRow: row), advance = font.maximumAdvancement.width, start = rect.minX + gutter + 12
            marks = [ink(CGRect(x: start, y: rect.minY, width: 6 * advance, height: rect.height)),
                     ink(CGRect(x: start + 6 * advance, y: rect.minY, width: 6 * advance, height: rect.height))]
        }
        let marked = marks.count == 2 && marks[0] > marks[1] * 3 / 2

        // 8. The wheel: three lines down.
        list.scroll(to: 0)
        var wheeled = false
        // A trackpad's step, continuous and in points, at the list's middle, for this window and at that place in it, as
        // the window server tells them (Snapshot's `scrolling`): through the canvas as AppKit hands it one.
        typealias Place = @convention(c) (CGEvent, CGPoint) -> Void
        let place = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map { unsafeBitCast($0, to: Place.self) }
        if let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -40, wheel2: 0, wheel3: 0),
           let content = window.contentView {
            wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            if let field = CGEventField(rawValue: 51) { wheel.setIntegerValueField(field, value: Int64(window.windowNumber)) }
            let inWindow = canvas.convert(middle(list.frame), to: nil)
            place?(wheel, CGPoint(x: inWindow.x, y: content.bounds.height - inWindow.y)) // the window's top left is its origin
            if let event = NSEvent(cgEvent: wheel) {
                canvas.scrollWheel(with: event)
                wheeled = list.offset > 0
            }
        }

        // 3. The arrows' line: in the middle (or as near as an end lets it), and lit.
        page.stepFind(5) // the sixth line found: line 60
        var centred = false, lit: [Int] = []
        if let row = index(of: 60), let other = index(of: 50) {
            centred = await waitFind(until: {
                abs(list.rect(ofRow: row).midY - list.frame.midY) < 1 || list.offset <= 0.5 || list.offset >= list.maxOffset - 0.5
            })
            try? await Task.sleep(for: .milliseconds(100))
            lit = [ink(list.rect(ofRow: row)), ink(list.rect(ofRow: other))] // the same text, but for the tint
        }
        let picked = centred && lit.count == 2 && lit[0] > lit[1] * 3 / 2

        // 2. A click round a line found opens nothing; one on a line found opens its file there.
        list.scroll(to: 0)
        if let row = index(of: 1) { send(middle(list.rect(ofRow: row))) }
        let stayed = !(await waitFind(0.5) { !page.showsFind })
        if let row = index(of: 20) {
            list.scroll(toCenter: row)
            send(middle(list.rect(ofRow: row)))
        }
        let aPath = page.root + "/a.txt"
        let opened = await waitFind {
            !page.showsFind && page.current == aPath && page.open[aPath]?.controller?.cursorPositions.first?.start.line == 20
        }

        // 4. The fold, by its chevron and by VoiceOver; Open File by its pill.
        page.beginFind()
        guard await waitFind(until: { located()?.1.rowCount == expected }), let again = located() else {
            return check(name, false, "the Find view did not come back")
        }
        (canvas, list) = again
        var folds: [Int] = [], foldedRead = false, openedB = false
        let bRows = files.first { $0.path == "sub/b.txt" }.map { $0.rows.count + $0.rows.filter(\.begins).count } ?? 0
        if let row = header("sub/b.txt") {
            list.scroll(toCenter: row)
            func region(_ id: String) -> CGRect? { list.regions?(row, list.rect(ofRow: row)).first { $0.id == id }?.rect }
            if let fold = region("fold") { send(middle(fold)) }
            _ = await waitFind { list.rowCount == expected - bRows }
            folds.append(list.rowCount)
            list.scroll(toCenter: row)
            let show = (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }.first { $0.accessibilityLabel() == "Show" }
            foldedRead = show != nil
            _ = show?.accessibilityPerformPress()
            _ = await waitFind { list.rowCount == expected }
            folds.append(list.rowCount)
            if let open = region("open") { send(middle(open)) }
            openedB = await waitFind { page.current == page.root + "/sub/b.txt" }
        }
        let folding = folds == [expected - bRows, expected] && foldedRead && openedB

        check("the canvas Find view: rows as the AppKit list's (a long line wrapped), a click round a line found opens nothing and one on it opens its file there; the arrows' line in the middle and lit; a file folds by its chevron and by VoiceOver, opens by its pill; a line found has its tip; VoiceOver reads it; what was found is marked; the wheel scrolls",
              rows && stayed && opened && picked && folding && tipped && voiced && marked && wheeled,
              "rows \(rows) (off: \(heights), long wrapped \(tall)), stayed \(stayed), opened \(opened), picked \(picked) (centred \(centred), ink \(lit)), folds \(folds) of \(expected) (Show read \(foldedRead), Open File \(openedB)), tips \(tips), read \(voiced) (\(read.prefix(8).map { $0.label })), mark ink \(marks), wheel \(wheeled)")
    }

    private static func waitFind(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
