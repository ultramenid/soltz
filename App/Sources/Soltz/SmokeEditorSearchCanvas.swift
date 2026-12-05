// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// The quick open's files on the canvas (`EditorSearchResultsCanvas`), used as a user uses them, in a repository of
    /// its own in a temporary folder: a name typed lists its files, VoiceOver reads them with the one Return opens
    /// selected, the arrows' choice moves that selection, a click opens a file.
    static func canvasEditorSearch(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas quick open"
        let folder = FileManager.default.temporaryDirectory.appending(path: "soltz-quick-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.path(percentEncoded: false), git = GitRunner.local
        try? FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        for file in ["alpha.txt", "sub/alphabet.md", "beta.txt"] { try? "x\n".write(to: folder.appending(path: file), atomically: true, encoding: .utf8) }
        guard await git.run(["init", "-q"], path) != nil, await git.run(["add", "."], path) != nil,
              await git.run(["-c", "user.name=Soltz", "-c", "user.email=smoke@soltz.invalid", "commit", "-qm", "First"], path) != nil,
              let session = workspace.newEditorPane(from: nil, in: path), let page = session.editor,
              await waitQuick(until: { page.changes != nil && !page.listed.isEmpty }) else { return check(name, false, "no editor on the repository") } // git's answer in: before it the names are the tree's, sub/ unlisted
        defer { workspace.close(session.id) }

        page.beginSearch()
        _ = await waitQuick(1) { false } // the names are read
        page.look(for: "alp")
        func canvases(_ view: NSView) -> [CanvasView] { (view as? CanvasView).map { [$0] } ?? view.subviews.flatMap(canvases) }
        func list() -> (CanvasView, ListElement)? {
            for window in NSApp.windows {
                if let canvas = window.contentView.map(canvases)?.first(where: { $0.identifier?.rawValue == "editor-search" && !$0.isHiddenOrHasHiddenAncestor }),
                   let list = canvas.root as? ListElement { return (canvas, list) }
            }
            return nil
        }
        guard await waitQuick(until: { list()?.1.rowCount == 2 }), let (canvas, rows) = list(), let window = canvas.window else {
            return check(name, false, "no list of 2 on the canvas: \(page.search?.files ?? [])")
        }
        func read() -> [(String, Bool)] {
            (canvas.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }.compactMap { element in
                element.accessibilityLabel().map { ($0, element.isAccessibilitySelected()) }
            }
        }
        let first = read()
        page.search?.picked = 1
        let moved = await waitQuick(until: { read().last?.1 == true && read().first?.1 == false })
        check("\(name): a name typed lists its files; VoiceOver reads them, the one Return opens selected, and the arrows' choice moves it",
              first.map { $0.0 } == ["alpha.txt", "alphabet.md"] && first.first?.1 == true && moved, "read \(first), moved \(moved)")

        // A click on the second opens it, and the list goes.
        let row = rows.rect(ofRow: 1)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: canvas.convert(CGPoint(x: row.midX, y: row.midY), to: nil), modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
        }
        let opened = await waitQuick(until: { page.search == nil && page.current == page.root + "/sub/alphabet.md" })
        check("\(name): a click opens its file", opened, "current \(page.current ?? "none")")
    }

    private static func waitQuick(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
