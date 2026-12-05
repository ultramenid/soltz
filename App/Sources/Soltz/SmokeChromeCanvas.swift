// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// The window's chrome on the canvas (`ChromeCanvas.swift`), used as a user uses it, from an empty workspace: its hint,
    /// read by VoiceOver; the sidebar's footer, whose Settings a click opens, with tips; the strip's "+", a button that
    /// opens its menu as the mouse goes down, lit while a drag would land at the strip's end; a pane's ended capsule, drawn
    /// and read; the spinner turning; and a minimized floating pane's capsule, which a click brings back.
    static func canvasChrome(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas chrome"
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) else { return check(name, false, "no window") }
        func wait(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done() {
                if Date() > deadline { return false }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }
        /// `seen`: not hidden, by itself or a view it is in (the hint's view is kept while a card steps it back).
        func canvas(_ id: String, seen: Bool = true) -> CanvasView? {
            func find(_ view: NSView) -> CanvasView? {
                if let canvas = view as? CanvasView, canvas.identifier?.rawValue == id, !seen || !canvas.isHiddenOrHasHiddenAncestor { return canvas }
                return view.subviews.lazy.compactMap(find).first
            }
            return window.contentView.flatMap(find)
        }
        func regions(_ canvas: CanvasView?) -> [RowRegion] { (canvas?.root as? RegionsElement)?.regions() ?? [] }
        func read(_ canvas: CanvasView?) -> [String] {
            (canvas?.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityProtocol)?.accessibilityLabel() }
        }
        func click(_ canvas: CanvasView, _ id: String) {
            guard let rect = regions(canvas).first(where: { $0.id == id })?.rect else { return }
            let at = canvas.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
        }
        func ink(_ image: CGImage?, _ rect: CGRect? = nil) -> Int {
            guard let image, let data = image.dataProvider?.data as Data? else { return -1 }
            let box = rect ?? CGRect(x: 0, y: 0, width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2)
            var total = 0
            for y in Int(box.minY * 2)..<Int(box.maxY * 2) where y >= 0 && y < image.height {
                for x in Int(box.minX * 2)..<Int(box.maxX * 2) where x >= 0 && x < image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) }
            }
            return total
        }

        // The empty workspace: its hint, drawn and read.
        // Nothing of the checks before: every tab and floating pane closed here, closed again while one comes back (a
        // files pane reconnecting, a tab reopened), and no card up (the hint steps back while one is).
        let empty = await wait(6) {
            if !workspace.tabs.isEmpty || !workspace.floating.isEmpty { workspace.closeAll() }
            return workspace.tabs.isEmpty && workspace.floating.isEmpty && workspace.shown == nil && SheetCards.shared.frame == nil
                && NSApp.windows.allSatisfy { $0.attachedSheet == nil }
        }
        // What was left, if anything: each pane by its title and kind, and the card or sheet still up.
        let left = empty ? "" : "left: shown \(workspace.shown ?? "none"), panes "
            + (workspace.layout.splitTabs.flatMap(\.root.sessionIds) + workspace.floating).compactMap { workspace.sessions[$0] }
                .map { "\(workspace.label(of: $0)) (\($0.symbol)\($0.editor.map { $0.unsaved.isEmpty ? "" : ", unsaved \($0.unsaved.count)" } ?? ""))" }
                .joined(separator: ", ")
            + ", card \(SheetCards.shared.frame != nil), sheets \(NSApp.windows.filter { $0.attachedSheet != nil }.map { $0.attachedSheet.map { String(describing: type(of: $0)) } ?? "" })"
        let hint = await wait(6) { canvas("empty-hint", seen: false) != nil }
        let hintRead = read(canvas("empty-hint", seen: false)) == [EmptyHintCanvas.words] && ink(canvas("empty-hint", seen: false)?.image(scale: 2)) > 0

        // The footer: the promise and Settings, drawn and read, with a tip; a click opens Settings.
        let footer = canvas("home-footer")
        let footerRead = read(footer) == [HomeFooterCanvas.note, "Settings"] && ink(footer?.image(scale: 2)) > 0
            && regions(footer).first { $0.id == "settings" }?.toolTip == "Terminal font and size"
        if let footer { click(footer, "settings") }
        let settings = await wait { workspace.showingSettings }
        workspace.showingSettings = false
        _ = await wait { !workspace.showingSettings && SheetCards.shared.frame == nil }

        // A tab: the strip's "+" beside it, a menu button pressed as the mouse goes down; the ring while a drag would land.
        let session = workspace.newLocalTerminal()
        defer { if workspace.sessions[session.id] != nil { workspace.close(session.id) } }
        let plusShown = await wait { canvas("new-tab") != nil }
        let plus = regions(canvas("new-tab")).first
        let plusRight = plus?.accessibilityLabel == "New Tab" && plus?.accessibilityRole == .menuButton && plus?.pressesOnMouseDown == true
            && plus?.toolTip?.contains("⇧⌘+") == true && read(canvas("new-tab")) == ["New Tab"]
        let bare = ink(canvas("new-tab")?.image(scale: 2), CGRect(x: 0, y: 0, width: 4, height: Theme.tabBar))
        workspace.dropTarget = Workspace.stripEnd
        let ringed = await wait { ink(canvas("new-tab")?.image(scale: 2), CGRect(x: 0, y: 0, width: 4, height: Theme.tabBar)) > bare + 500 }
        workspace.dropTarget = nil

        // A minimized floating pane: its capsule, its name read and its tip; a click brings the card back.
        workspace.float(session.id)
        workspace.setMinimized(session.id, true)
        let capsuleShown = await wait { canvas("floating-capsule") != nil }
        let capsule = canvas("floating-capsule"), label = workspace.label(of: session)
        let capsuleRead = read(capsule) == [label] && regions(capsule).first?.toolTip == "Show \(label)" && ink(capsule?.image(scale: 2)) > 0
        if let capsule { click(capsule, "show") }
        let restored = await wait { !workspace.minimized.contains(session.id) }
        workspace.restore(session.id)

        // The session ended: its capsule over the pane, drawn and read.
        _ = await wait { session.isAttached }
        session.end()
        let ended = await wait { read(canvas("pane-state")) == ["Session ended"] }
        let endedDrawn = ink(canvas("pane-state")?.image(scale: 2)) > 0

        // The spinner: drawn, and a step on an eighth of a second later.
        let spinning = PaneState(title: "Connecting…", spinning: true, note: "Host still unreachable — retrying every 30 seconds")
        let size = spinning.layout().size
        let spinner = CanvasView() ?? CanvasView(renderer: nil)!
        spinner.frame = CGRect(origin: .zero, size: size)
        let parts = RegionsElement()
        parts.paint = { rect, state, scene, paint in spinning.paint(rect, state, &scene, paint, canvas: nil) }
        spinner.root = parts
        let icon = spinning.layout().icon
        let first = spinner.image(scale: 2), firstStep = Spinner.step(at: CACurrentMediaTime())
        try? await Task.sleep(for: .milliseconds(140))
        let second = spinner.image(scale: 2), secondStep = Spinner.step(at: CACurrentMediaTime())
        let turned = ink(first, icon) > 0 && ink(second, icon) > 0 && firstStep != secondStep
            && first?.dataProvider?.data as Data? != second?.dataProvider?.data as Data?

        check("\(name): the empty workspace's hint is drawn and read; the footer's promise and Settings are read, with a tip, and a click opens Settings; the strip's \"+\" is a menu button pressed as the mouse goes down, with its tip, ringed while a drag would land at the strip's end; a minimized pane's capsule is read with its tip and a click brings its card back; an ended session's capsule is drawn and read; the spinner turns",
              hint && hintRead && footerRead && settings && plusShown && plusRight && ringed && capsuleShown && capsuleRead && restored
                && ended && endedDrawn && turned,
              "empty \(empty) \(left), hint \(hint) \(hintRead), footer \(footerRead) (\(read(footer))), settings \(settings), plus \(plusShown) \(plusRight) (\(read(canvas("new-tab")))), ringed \(ringed), capsule \(capsuleShown) \(capsuleRead) (\(read(capsule))), restored \(restored), ended \(ended) \(endedDrawn) (\(read(canvas("pane-state")))), turned \(turned)")
    }
}
#endif
