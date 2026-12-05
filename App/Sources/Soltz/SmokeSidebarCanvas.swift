// SPDX-License-Identifier: AGPL-3.0-only
#if SOLTZ_HARNESS
import AppKit
import SoltzCanvas
import SoltzHostsUI
import SoltzModel

extension Smoke {
    /// The sidebar's tree on the canvas (`SidebarCanvas`), used as a user uses it: a click shows a session; a host's
    /// click closes its folder and its chevron opens it again, the selection kept; the pointer's row is lit and Close
    /// says what it closes and closes it; the menus are the rows'; a double click names a session over its row; a drag
    /// carries `Dragged`; a host dropped by the system on a group joins it; a pane told of is under Needs You;
    /// VoiceOver reads the rows, their state and their actions.
    static func canvasSidebar(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        func wait(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(seconds)
            while !done() {
                if Date() > deadline { return false }
                try? await Task.sleep(for: .milliseconds(20))
            }
            return true
        }
        func canvases(_ view: NSView) -> [CanvasView] { (view as? CanvasView).map { [$0] } ?? view.subviews.flatMap(canvases) }
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) else {
            return check("the canvas sidebar: the window is there", false, "")
        }
        let first = workspace.newLocalTerminal(), second = workspace.newLocalTerminal()
        guard await wait(until: { window.contentView.map(canvases)?.contains { $0.identifier?.rawValue == "sidebar-canvas" } == true }),
              let canvas = window.contentView.map(canvases)?.first(where: { $0.identifier?.rawValue == "sidebar-canvas" }),
              let list = canvas.root as? ListElement, let sidebar = SidebarCanvas.Coordinator.last else {
            return check("the canvas sidebar: drawn on a canvas", false, "")
        }
        func index(of id: String) -> Int? {
            sidebar.refs.firstIndex {
                switch $0 {
                case .session(_, let shown): shown.id == id
                case .host(let row, _, _): row.id == id
                case .group(let folder): folder.id == id
                default: false
                }
            }
        }
        func click(_ point: CGPoint, count: Int = 1) {
            let at = canvas.convert(point, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: count, pressure: 1) else { continue }
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
        }
        // In view first: a row scrolled out of the canvas is no place to click or drop.
        func middle(_ index: Int) -> CGPoint {
            list.reveal(index)
            return CGPoint(x: list.rect(ofRow: index).midX, y: list.rect(ofRow: index).midY)
        }
        func region(_ id: String, of index: Int) -> CGPoint? {
            list.reveal(index)
            return sidebar.regions(index, list.rect(ofRow: index)).first { $0.id == id }.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) }
        }
        // The rows are lit only where the pointer really is: the window is brought under it, as `SystemDrop` brings it.
        let frame = window.frame
        defer { window.setFrame(frame, display: true) }
        func hover(_ point: CGPoint?) {
            if let point {
                let at = canvas.convert(point, to: nil), pointer = NSEvent.mouseLocation
                window.setFrameOrigin(NSPoint(x: pointer.x - at.x, y: pointer.y - at.y))
            }
            list.hover(at: point)
        }
        func ink(_ rect: CGRect) -> Int {
            guard let image = canvas.image(scale: 2), let data = image.dataProvider?.data as Data? else { return -1 }
            var total = 0
            for y in Int(rect.minY * 2)..<Int(rect.maxY * 2) where y >= 0 && y < image.height {
                for x in Int(rect.minX * 2)..<Int(rect.maxX * 2) where x >= 0 && x < image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) }
            }
            return total
        }
        guard await wait(until: { index(of: first.id) != nil && index(of: second.id) != nil && index(of: Workspace.thisMac) != nil }) else {
            return check("the canvas sidebar: This Mac and its sessions are rows", false, "\(sidebar.looks.map(\.id))")
        }

        // A click on a session shows it and selects it.
        click(middle(index(of: first.id)!))
        let shown = await wait { workspace.activeSession?.id == first.id && index(of: first.id).map { sidebar.looks[$0].selected } == true }

        // This Mac's row closes its folder (its selected session is the host's row then); its chevron opens it, the selection kept.
        click(middle(index(of: Workspace.thisMac)!))
        let folded = await wait { index(of: first.id) == nil && index(of: Workspace.thisMac).map { sidebar.looks[$0].selected } == true }
        if let chevron = index(of: Workspace.thisMac).flatMap({ region("chevron", of: $0) }) { click(chevron) }
        let unfolded = await wait { index(of: first.id) != nil }
        let kept = index(of: first.id).map { sidebar.looks[$0].selected } == true

        // The pointer's row is lit, and Close under it says what it closes.
        var lit = false, tip: String?
        if let row = index(of: second.id) {
            let rect = list.rect(ofRow: row), plain = ink(rect)
            hover(middle(row))
            lit = await wait { ink(rect) > plain }
            if let close = region("close", of: row) { hover(close) }
            tip = canvas.toolTip
            hover(nil)
        }

        // The menus are the rows': through the canvas, as a right click asks.
        func menu(at index: Int?) -> [String] {
            guard let index, let event = NSEvent.mouseEvent(with: .rightMouseDown, location: canvas.convert(middle(index), to: nil), modifierFlags: [],
                                                             timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                                             clickCount: 1, pressure: 1),
                  let menu = canvas.menu(for: event) else { return [] }
            NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
            return menu.items.map(\.title)
        }
        let hostMenu = menu(at: index(of: Workspace.thisMac)), sessionMenu = menu(at: index(of: first.id))
        // This Mac's "+" offers what `Workspace.newChoices` offers there (built as its press builds it; popping it up is a menu's own loop).
        let plusMenu = index(of: Workspace.thisMac).flatMap { sidebar.newMenu($0) }?.items.map(\.title) ?? []
        let plus = ["Terminal", "Editor", "Web"].allSatisfy(plusMenu.contains)

        // A double click names a session over its row.
        if let row = index(of: first.id) {
            click(middle(row))
            click(middle(row), count: 2)
        }
        var named = false
        if await wait(until: { canvas.isEditing }), let field = canvas.subviews.compactMap({ $0 as? NSTextField }).first {
            field.stringValue = "smoke-named"
            canvas.endEditing(commit: true)
            named = await wait { first.name == "smoke-named" && workspace.renaming == nil && !canvas.isEditing }
            workspace.rename(first.id, to: "")
        }

        // The name being typed stays over its row as the list scrolls under it: 30 hosts more give it room to scroll.
        var extra: [Connection] = []
        for index in 1...30 {
            guard let host = try? Connection(json: ["id": .string(UUID().uuidString.lowercased()), "host": .string("sidebar-scroll-\(index).invalid"),
                                                    "port": 22, "username": "root", "tags": [], "created_at": "", "updated_at": "", "clocks": [:]]),
                  await workspace.perform("save", { try await workspace.save(host, HostSecrets()) }) else { continue }
            extra.append(host)
        }
        var followed = false, scrolledBy: CGFloat = 0, field = "none"
        if await wait(until: { list.maxOffset >= 100 }), let row = index(of: first.id) {
            list.scroll(to: 0)
            click(middle(row))
            click(middle(row), count: 2)
            if await wait(until: { canvas.isEditing }), let typing = canvas.subviews.compactMap({ $0 as? NSTextField }).first, let row = index(of: first.id) {
                // 100 points whichever way there is room for (renaming may have brought the row into view first).
                let start = list.offset, over = typing.frame.midY - list.rect(ofRow: row).midY
                list.scroll(to: list.maxOffset - start >= 100 ? start + 100 : max(start - 100, 0))
                scrolledBy = list.offset - start
                let now = typing.frame.midY - list.rect(ofRow: row).midY
                field = "\(over) → \(now)"
                followed = abs(scrolledBy) >= 50 && abs(now - over) < 0.5
                canvas.endEditing(commit: false)
                _ = await wait { workspace.renaming == nil && !canvas.isEditing }
            }
            list.scroll(to: 0)
        }
        for host in extra { _ = await workspace.perform("delete", { try await workspace.delete(host) }) }
        check("the canvas sidebar: the name being typed follows its row as the list scrolls", followed,
              "scrolled by \(scrolledBy), the field's middle against its row's \(field)")

        // A drag carries the row as the SwiftUI rows wrote it.
        func carried(_ index: Int?) -> Dragged? {
            guard let index, let item = list.dragItems?(IndexSet(integer: index)).first as? NSPasteboardItem,
                  let data = item.data(forType: Dragged.pasteboardType) else { return nil }
            return try? JSONDecoder().decode(Dragged.self, from: data)
        }
        let draggedHost = carried(index(of: Workspace.thisMac)), draggedSession = carried(index(of: first.id))
        // The chip that follows the pointer: the row's name in a capsule (the list's own drag hooks; a drag session itself is the system's loop).
        let chip = index(of: first.id).flatMap { list.dragImage?(IndexSet(integer: $0)) }?.size ?? .zero
        let carries = chip.width > 40 && chip.height > 20 && draggedHost?.kind == .host && draggedHost?.id == Workspace.thisMac
            && draggedSession?.kind == .session && draggedSession?.id == first.id

        // The row's own payload, dropped by the system at the strip's end (past its "+": SwiftUI's drop there, or the
        // strip's canvas), opens a tab on the host: the strip reads what the canvas writes.
        var opened = false
        if let row = index(of: Workspace.thisMac), let item = sidebar.payload(row)?.item, workspace.plusFrame != .zero,
           let height = window.contentView?.bounds.height {
            let tabs = workspace.tabs.count, before = Set(workspace.sessions.keys)
            _ = await SystemDrop.send(at: NSPoint(x: workspace.plusFrame.maxX + 10, y: height - workspace.plusFrame.midY), in: window) { _ in [item] }
            opened = await wait { workspace.tabs.count == tabs + 1 }
            for id in Set(workspace.sessions.keys).subtracting(before) { workspace.close(id) }
        }

        // A host the system drops on a group joins it.
        var joined = false, cleared = false
        let hostID = UUID().uuidString.lowercased()
        if let host = try? Connection(json: ["id": .string(hostID), "host": "sidebar.invalid", "port": 22, "username": "root",
                                             "tags": [], "created_at": "", "updated_at": "", "clocks": [:]]),
           await workspace.perform("save", { try await workspace.save(host, HostSecrets()) }),
           await workspace.perform("group", { try await workspace.newGroup("Smoke Sidebar Group") }),
           let group = workspace.folders.first(where: { $0.name == "Smoke Sidebar Group" }),
           await wait(until: { index(of: group.id) != nil && index(of: hostID) != nil }), let row = index(of: group.id) {
            _ = await SystemDrop.send(Dragged(kind: .host, id: hostID), at: canvas.convert(middle(row), to: nil), in: window)
            joined = await wait { workspace.connections.first { $0.id == hostID }?.folderID == group.id }
            cleared = await wait { workspace.dropTarget == nil }
            _ = await workspace.perform("delete", { try await workspace.deleteGroup(group) })
            if let saved = workspace.connections.first(where: { $0.id == hostID }) {
                _ = await workspace.perform("delete", { try await workspace.delete(saved) })
            }
        }

        // A pane told of is under Needs You, with what it said.
        workspace.tell(of: second, "smoke says")
        let needs = await wait { sidebar.looks.contains { $0.kind == .need && $0.said == "smoke says" } }
        workspace.showNeeding()

        // VoiceOver reads the rows, the selected one as selected, and a session's actions.
        let elements = canvas.accessibilityChildren()?.compactMap { $0 as? NSAccessibilityElement } ?? []
        let session = elements.first { $0.accessibilityLabel()?.hasPrefix(workspace.label(of: first) + ",") == true }
        let actions = (session?.accessibilityCustomActions() ?? []).map(\.name)
        let read = elements.contains { $0.accessibilityLabel()?.hasPrefix("Local terminal,") == true }
            && actions.contains("Rename") && actions.contains("Close")

        // Close in a session's row closes it.
        // As a user does: the pointer comes to the row, then to its Close, and clicks there.
        if let row = index(of: second.id) {
            hover(middle(row))
            if let close = region("close", of: row) {
                hover(close)
                click(close)
            }
            hover(nil)
        }
        let closed = await wait { workspace.sessions[second.id] == nil }

        check("the canvas sidebar: a click shows a session; a host's click folds it and its chevron opens it, the selection kept; the pointer's row is lit and Close's tip says it; the menus are the rows'; a double click names a session; a drag carries Dragged and, dropped at the strip's end, opens a tab; a system drop on a group moves a host into it; Needs You lists a pane told of; VoiceOver reads rows and actions; Close closes",
              shown && folded && unfolded && kept && lit && tip == "Close this session" && hostMenu.contains("New Terminal Tab") && plus
                  && sessionMenu.contains("Rename…") && sessionMenu.contains("Close") && named && carries && opened && joined && cleared && needs && read && closed,
              "shown \(shown), folded \(folded), unfolded \(unfolded), kept \(kept), lit \(lit), tip \(tip ?? "none"), host menu \(hostMenu), plus \(plusMenu), chip \(chip), session menu \(sessionMenu), named \(named), carries \(carries), opened \(opened), joined \(joined), cleared \(cleared), needs \(needs), read \(read) \(actions), closed \(closed)")
        workspace.close(first.id)
    }
}
#endif
