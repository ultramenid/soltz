// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import Foundation
import SoltzCore
import SoltzFilesUI
import SoltzHostsUI
import SoltzKeychainUI
import SoltzModel
import SoltzWorkspace

// Test harness: compiled only into SoltzTest.app (SOLTZ_HARNESS, scripts/bundle-app.sh). See Harness.swift.
#if SOLTZ_HARNESS

/// `--smoke`: drives the real window and Rust core, prints one `[PASS]`/`[FAIL]` line per check
/// and exits 0 (all passed) or 1, within four minutes.
@MainActor
enum Smoke {
    static let requested = CommandLine.arguments.contains("--smoke")
    /// The smoke run's data directory, used with the in-memory keychain; removed when it exits.
    static let dataDir = FileManager.default.temporaryDirectory.appending(path: "soltz-smoke-\(UUID().uuidString)")

    nonisolated static func startWatchdog() {
        Thread.detachNewThread {
            // The window checks animate a resize three times, and drops are real drags; and every surface on the canvas is
            // used as a user uses it (`canvas…`). A run takes some two minutes.
            let most: TimeInterval = 240
            Thread.sleep(forTimeInterval: most)
            print("[FAIL] watchdog: smoke run did not finish within \(Int(most)) s")
            exit(1)
        }
    }

    static func run(_ workspace: Workspace) async -> Never {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("[\(ok ? "PASS" : "FAIL")] \(name)\(detail.isEmpty ? "" : ": \(detail)")")
            if !ok { failures += 1 }
        }
        // Projects kept by hand are in the test app's defaults, not in this run's data folder: a run killed between
        // keeping one and letting it go leaves it for the next. Every run starts with none.
        workspace.pinned = []
        // A login /bin/sh reads no zsh or bash rc files, so a slow or chatty user shell setup cannot fail the run.
        setenv("SHELL", "/bin/sh", 1)
        check("main window open", NSApp.windows.contains(where: \.isVisible))

        workspace.newLocalTerminal()
        guard let first = workspace.activeSession else {
            check("local terminal tab opened", false)
            exit(1)
        }
        check("local shell opened through the Rust core, terminal on screen",
              await wait { first.isAttached && first.terminal.readScreenText() != nil })
        workspace.route(Data("echo soltz-app-ok\n".utf8), from: first.id)
        check("echo soltz-app-ok printed by the shell", await wait { first.screenLines.contains("soltz-app-ok") },
              first.screenLines.suffix(3).joined(separator: " | "))

        // /bin/sh says nothing of where it is (no OSC 7), as a shell under an agent says nothing: the system is asked.
        workspace.route(Data("cd /private/tmp\n".utf8), from: first.id)
        check("where a local shell is, and what is in front in it, are the system's word",
              await wait { first.front?.folder == "/private/tmp" } && first.front?.argv.first?.hasSuffix("sh") == true
                  && Front.agent(in: ["claude", "--continue"]) == "claude" && Front.agent(in: ["node", "--no-warnings", "/opt/homebrew/bin/gemini", "-m", "codex"]) == "gemini"
                  && Front.agent(in: ["vim", "claude"]) == nil && Front.agent(in: ["/bin/zsh", "-l"]) == nil,
              "\(first.front?.folder ?? "none") \(first.front?.argv ?? [])")
        workspace.split(.right)
        let second = workspace.activeSession
        check("split right: two leaves in one tab",
              workspace.layout.root?.leaves.count == 2 && workspace.layout.splitTabs.count == 1 && second !== first)
        check("second shell opened, its pane on screen",
              await wait { second?.isAttached == true && second?.terminal.readScreenText() != nil })
        if let second { workspace.route(Data("pwd -P\n".utf8), from: second.id) }
        check("the new pane's shell is in the folder the first pane's was in",
              await wait { second?.screenLines.contains("/private/tmp") == true }, "first in \(first.cwd ?? "none")")
        var told: [String] = []
        workspace.notify = { told.append("\($1.title): \($1.body)") }
        workspace.noticeSettle = .milliseconds(1)
        first.titled("◐ Fix it")
        let working = first.agent == .working && first.title == "Fix it"
        first.titled("✳ Fix it")
        let waiting = first.agent == .waiting && first.title == "Fix it"
        let stopped = await wait { told == ["Fix it: Finished, and waiting for you."] }
        // The second pane has the keys: the first one's agent ringing the bell is asking, until its pane is come to.
        first.sink.output(data: Data([7]))
        let asking = await wait { first.agent == .asking }
        // And the user is told: that it stopped, of its bell, and what a notification of its own says (OSC 9).
        first.sink.output(data: Data("\u{1B}]9;Needs you\u{07}".utf8))
        let all = ["Fix it: Finished, and waiting for you.", "Fix it: Asks for you.", "Fix it: Needs you"]
        check("an agent in a pane without the keys that stops, rings or sends a notification is what the user is notified of",
              stopped ? await wait { told == all } : false, "\(told)")
        // The sidebar lists it under Needs You with what it said last, and the key for the next agent shows its pane.
        let needing = workspace.needing.map(\.id) == [first.id] && workspace.told[first.id]?.said == "Needs you"
        workspace.showNeeding()
        check("a pane the user was told of is under Needs You, with what its agent said, until it is come to",
              needing && workspace.needing.isEmpty && workspace.told.isEmpty && workspace.activeSession === first)
        if let second { workspace.reveal(second.id) }
        workspace.notify = nil
        first.titled("me@this-mac: ~/Documents/cms-lakuna")
        let folder = workspace.label(of: first) == "cms-lakuna"
        first.titled("me@this-mac:~")
        let tilde = workspace.label(of: first) == "~"
        first.titled("vim: /etc/hosts")
        check("a shell's own title is called by its folder, any other title as it is", folder && tilde && workspace.label(of: first) == "vim: /etc/hosts")
        first.titled("~/a b")
        check("an agent's mark is taken from the title: a spinner's frame is working, ✳ waiting, its bell in a pane without the keys asking, a shell's title none",
              working && waiting && asking && first.agent == nil && first.title == "~/a b",
              "working \(working), waiting \(waiting), asking \(asking)")

        workspace.closePane()
        check("close pane: one leaf left, still in a tab", workspace.layout.root?.leaves.count == 1 && workspace.layout.splitTabs.count == 1)
        workspace.closePane()
        check("close pane: no tabs or sessions left", workspace.layout.splitTabs.isEmpty && workspace.sessions.isEmpty)

        // Upstream `handleSessionClosed` for local shells: `exit` (status 0) closes the tab, a failing exit keeps it.
        for (command, clean) in [("exit", true), ("exit 3", false)] {
            workspace.newLocalTerminal()
            guard let shell = workspace.activeSession else { continue }
            let up = await wait { shell.isAttached && shell.terminal.readScreenText() != nil }
            workspace.route(Data("\(command)\n".utf8), from: shell.id)
            let gone = await wait { clean ? workspace.sessions[shell.id] == nil : shell.ended }
            check(clean ? "`exit` in a local shell closes its tab (upstream: a clean local exit ends the session)"
                        : "`exit 3` in a local shell keeps its tab, Session ended, so the failure can be read",
                  up && gone && (clean ? workspace.layout.splitTabs.isEmpty : workspace.sessions[shell.id] != nil), "")
            workspace.closeAll()
        }

        // A launch reopens the tabs of last time (`Workspace.reopen`): read back as a launch reads them, from JSON.
        workspace.newLocalTerminal()
        workspace.newLocalTerminal(.right)
        workspace.newLocalTerminal()
        let kept = workspace.tabs.first?.id, gone = workspace.activeSession?.id ?? ""
        let agent = workspace.tabs.first?.root.sessionIds.first ?? ""
        var saved = workspace.saved
        saved.panes[gone]?.hostID = "a-host-no-longer-saved"
        saved.panes[agent]?.path = "/private/tmp"
        saved.panes[agent]?.program = "stand-in"
        let read = (try? JSONEncoder().encode(saved)).flatMap { try? JSONDecoder().decode(SavedWorkspace.self, from: $0) }
        workspace.closeAll()
        if let read { workspace.reopen(read, resuming: ["stand-in": "echo resumed-in-$(pwd -P)"]) }
        let back = await wait { workspace.sessions.count == 2 && workspace.sessions.values.allSatisfy(\.isAttached) }
        check("a launch reopens the tabs of last time, each pane where it was, without the pane whose host is gone",
              back && workspace.tabs.map(\.id) == [kept] && workspace.layout.root?.leaves.count == 2 && workspace.sessions[gone] == nil,
              "tabs \(workspace.tabs.count), sessions \(workspace.sessions.count), panes \(workspace.layout.root?.leaves.count ?? 0)")
        check("a reopened local shell that had an agent is in its folder, typed what brings the agent back; the other is typed nothing",
              await wait { workspace.sessions[agent]?.screenLines.contains("resumed-in-/private/tmp") == true }
                  && !workspace.sessions.values.contains { $0.id != agent && $0.screenLines.contains { $0.contains("resumed-in") } })
        workspace.closeAll()

        // A pane that has never been on screen (a tab reopened at launch behind the one shown) has its terminal's
        // size all the same: a shell prints its first prompt for that grid. For none, zsh's stood rows down.
        workspace.newLocalTerminal()
        let unseen = workspace.activeSession
        workspace.newLocalTerminal()
        check("a pane not yet seen has its terminal's size", await wait { unseen?.grid != nil })
        workspace.closeAll()

        // A web pane's page goes with its pane: a video closed with it played on, unseen. A page that runs a script
        // stands in for one playing (a capture touches no network: 127.0.0.1 only, and nothing is fetched).
        var page = workspace.newWebPane().web
        weak var held = page
        let view = page?.view
        view?.loadHTMLString("<script>setInterval(() => document.title = String(Date.now()), 50)</script>",
                             baseURL: URL(string: "http://127.0.0.1:9/"))
        let running = await wait { page?.title.isEmpty == false }
        workspace.closePane()
        page = nil
        check("a web pane's page stops when its pane closes: its sound and scripts with it",
              running && workspace.sessions.isEmpty ? await wait { view?.url?.absoluteString == "about:blank" } : false,
              "running \(running), page let go of \(held == nil)")
        // A code editor on this Mac saves a file in place: a script keeps its mode, a link to it stays a link, and
        // the edit is in the file. Unsaved, it is marked; saved, it is not. A launch reopens it on its folder.
        let code = dataDir.appending(path: "editor")
        try? FileManager.default.createDirectory(at: code, withIntermediateDirectories: true)
        let script = code.appending(path: "deploy.sh")
        try? "#!/bin/sh\necho deploy\n".write(to: script, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path(percentEncoded: false))
        try? FileManager.default.createSymbolicLink(atPath: code.appending(path: "run").path(percentEncoded: false), withDestinationPath: "deploy.sh")
        try? FileManager.default.createDirectory(at: code.appending(path: "lib"), withIntermediateDirectories: true)
        try? "x\n".write(to: code.appending(path: "lib/util.sh"), atomically: true, encoding: .utf8)
        workspace.newEditorPane(from: nil, in: code.path(percentEncoded: false))
        let editor = workspace.activeSession?.editor
        var wrote = false, marked = false
        if let editor, await wait(until: { editor.rows.contains { $0.entry.name == "run" } }),
           let link = editor.rows.first(where: { $0.entry.name == "run" })?.entry {
            editor.open(link)
            if await wait(until: { editor.current != nil }), let path = editor.current, let file = editor.open[path] {
                file.text.replaceCharacters(in: NSRange(location: file.text.length, length: 0), with: "echo done\n")
                file.dirty = true
                marked = editor.unsaved == [path]
                editor.save()
                wrote = await wait { !file.dirty && (try? String(contentsOf: script, encoding: .utf8))?.hasSuffix("echo done\n") == true }
            }
        }
        let mode = (try? FileManager.default.attributesOfItem(atPath: script.path(percentEncoded: false))[.posixPermissions] as? Int) ?? 0
        let linked = (try? FileManager.default.destinationOfSymbolicLink(atPath: code.appending(path: "run").path(percentEncoded: false))) == "deploy.sh"
        check("a code editor saves a file in place: its mode kept, a link to it still a link, unsaved edits marked until then",
              wrote && marked && mode == 0o755 && linked, "saved \(wrote), marked \(marked), mode \(String(mode, radix: 8)), link \(linked)")
        let withEditor = workspace.saved
        workspace.closeAll()
        workspace.reopen(withEditor)
        check("a launch reopens a code editor on its folder",
              await wait { workspace.sessions.values.contains { $0.editor?.root.hasSuffix("/editor") == true && $0.editor?.listed.isEmpty == false } })
        await canvasTree(workspace, check)
        workspace.closeAll()
        await canvasFind(workspace, check)
        workspace.closeAll()
        await canvasChanges(workspace, check)
        workspace.closeAll()
        await canvasTabStrip(workspace, check)
        workspace.closeAll()
        await canvasGroupSheet(workspace, check)
        workspace.closeAll()
        await canvasSidebar(workspace, check)
        workspace.closeAll()
        await canvasHeaders(workspace, check)
        workspace.closeAll()
        await canvasFindBar(workspace, check)
        await canvasTransfers(check)
        workspace.closeAll()
        await canvasEditor(workspace, check)
        workspace.closeAll()
        await canvasSettings(workspace, check)
        workspace.closeAll()
        await canvasNewHost(workspace, check)
        workspace.closeAll()
        await canvasQuickConnect(workspace, check)
        workspace.closeAll()
        await canvasUnlock(workspace, check)
        workspace.closeAll()
        await canvasEditorSearch(workspace, check)
        workspace.closeAll()
        await canvasEditorFields(workspace, check)
        workspace.closeAll()
        await canvasEditHost(workspace, check)
        workspace.closeAll()
        await canvasHostEditor(workspace, check)
        workspace.closeAll()
        await canvasMarkdown(workspace, check)
        workspace.closeAll()
        await canvasConflict(workspace, check)
        workspace.closeAll()
        await canvasChrome(workspace, check)
        workspace.closeAll()
        await projects(workspace, dataDir, check)

        workspace.newWebPane(url: URL(string: "http://127.0.0.1:9/a"))
        let withPage = workspace.saved
        workspace.closeAll()
        workspace.reopen(withPage)
        check("a launch reopens a web pane at its address",
              withPage.panes.values.contains { $0.web == "http://127.0.0.1:9/a" } && workspace.sessions.values.contains { $0.web != nil })
        workspace.closeAll()

        await storage(workspace, check)
        await home(workspace, check)
        await keychain(workspace, check)
        await files(workspace, check)
        await keys(workspace, check)
        await titleBar(check)
        await blur(check)
        await strayClick(workspace, check)

        try? await Task.sleep(for: .milliseconds(300)) // lets both closes reach the core before exit
        try? FileManager.default.removeItem(at: dataDir)
        exit(failures == 0 ? 0 : 1)
    }

    /// A double click on the window's top strip (the content runs under the title bar there, so the app answers it
    /// itself): the screen filled, then the size given back; a traffic light's own double click is not answered.
    /// The handler is called as the app's event monitor calls it: a test run's own monitor drops mouse events, at
    /// times before that one sees them.
    /// Settings' Blur and Transparency: layers under the window's glass, as many and as solid as the settings say,
    /// and none of them there to be paid for when they say nothing.
    private static func blur(_ check: (String, Bool, String) -> Void) async {
        let name = "Blur is that many clear layers under the window's glass, the last as far in as what is left; Transparency is the window's colour under them; neither is there when not asked for"
        func find(_ view: NSView) -> WindowBackdrop.Layers? { (view as? WindowBackdrop.Layers) ?? view.subviews.lazy.compactMap(find).first }
        guard let layers = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" })?.contentView.flatMap(find) else {
            return check(name, false, "no layers under the window's glass")
        }
        let shown = { layers.soft.map { $0.isHidden ? 0 : Double($0.alphaValue) } }
        let none = shown().allSatisfy { $0 == 0 } && layers.fill.isHidden
        UserDefaults.standard.set(0.5, forKey: SettingsKey.blur)
        UserDefaults.standard.set(0.25, forKey: SettingsKey.transparency)
        defer { [SettingsKey.blur, SettingsKey.transparency].forEach(UserDefaults.standard.removeObject) }
        let half = (0..<Theme.blurLayers).map { min(max(0.5 * Double(Theme.blurLayers) - Double($0), 0), 1) }
        let some = await wait { shown() == half && !layers.fill.isHidden && abs(layers.fill.alphaValue - 0.75) < 0.01 }
        UserDefaults.standard.set(1.0, forKey: SettingsKey.blur)
        let all = await wait { shown().allSatisfy { $0 == 1 } }
        check(name, none && some && all, "none \(none), some \(some), all \(all), layers \(shown()), fill \(layers.fill.alphaValue)")
    }

    private static func titleBar(_ check: (String, Bool, String) -> Void) async {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue == "main" }) else {
            return check("a double click on the window's top strip", false, "no window")
        }
        /// A double click's second press at `x` of the strip (the middle for nil): answered, when it is on the bar.
        func doubleClick(x: CGFloat?) -> Bool {
            let press = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x ?? window.frame.width / 2, y: window.frame.height - 14),
                                           modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 2, pressure: 1)!
            guard let bar = AppDelegate.titleBar(under: press) else { return false }
            AppDelegate.titleBarDoubleClick(bar, wasZoomed: bar.isZoomed)
            return true
        }
        // At its own size on its screen: the drops before move it under the real pointer, and where that is the
        // system may have sized it to the screen already, with nothing left to fill.
        if let screen = window.screen?.visibleFrame {
            window.setFrame(NSRect(origin: CGPoint(x: screen.midX - Theme.window.width / 2, y: screen.midY - Theme.window.height / 2),
                                   size: Theme.window), display: true)
        }
        let size = window.frame.size
        let onButton = doubleClick(x: 60)
        let first = doubleClick(x: nil)
        let filled = await wait { window.isZoomed && window.frame.size != size }
        let second = doubleClick(x: nil)
        let back = await wait { !window.isZoomed && window.frame.size == size }
        // The system gave the size back at the first press: the double click must not fill the screen again.
        AppDelegate.titleBarDoubleClick(window, wasZoomed: true)
        let left = !window.isZoomed
        check("a double click on the window's top strip fills the screen and a second gives the size back; not on a traffic light",
              first && filled && second && back && left && !onButton,
              "answered \(first) \(second), filled \(filled), back \(back), left alone \(left), on a button \(onButton)"
                + (window.attachedSheet.map { ", a sheet is up: \(type(of: $0.contentView?.subviews.first ?? NSView()))" } ?? ""))

        // The app quit while it filled the screen, as the window is then found at the next launch: filled, with
        // nothing to go back to. It opens at the app's first size, and from filled a double click gives that size.
        // (Set to the screen's frame at once: every animated resize counts against the run's time.)
        guard let screen = window.screen?.visibleFrame else { return check("a window left filling the screen", false, "no screen") }
        let own = window.frame
        window.setFrame(screen, display: true)
        AppDelegate.unfilledFrame = nil
        let foundFilled = window.isZoomed
        AppDelegate.openAtOwnSize()
        let opened = !window.isZoomed && window.frame.size == Theme.window
        window.setFrame(screen, display: true)
        _ = doubleClick(x: nil)
        let given = await wait { !window.isZoomed && window.frame.size == Theme.window }
        window.setFrame(own, display: true)
        AppDelegate.unfilledFrame = nil
        check("a window left filling the screen opens at its own size, and a double click on a filled one always gives a size back",
              foundFilled && opened && given, "found filled \(foundFilled), opened \(opened), given \(given)")
    }

    /// Hosts and secrets through the same calls the hosts page makes, against `dataDir` set up by the launch path.
    private static func storage(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let core = workspace.core
        let error = { workspace.failure?.message ?? "" }
        func newID() -> String { UUID().uuidString.lowercased() }
        check("vault initialised at launch, unlocked in keychain mode",
              (try? await core.vaultStatus()) == .unlocked(mode: .keychain), "")

        let id = newID()
        guard let new = try? Connection(json: ["id": .string(id), "host": "smoke.invalid", "port": 22, "username": "root",
                                               "tags": [], "created_at": "", "updated_at": "", "clocks": [:]]),
              await workspace.perform("save", { try await workspace.save(new, HostSecrets(password: "smoke-pw")) }),
              let saved = workspace.connections.first(where: { $0.id == id })
        else { return check("new host saved and listed back", false, error()) }
        let stamp = saved.createdAt
        check("new host stamped as upstream connection_save: 40 clocks, created_at, updated_at at one chrono RFC 3339 time",
              saved.updatedAt == stamp && saved.deletedAt == nil
                  && saved.clocks == Dictionary(uniqueKeysWithValues: Workspace.connectionClocks.map { ($0, stamp) })
                  && stamp.wholeMatch(of: /\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{3}|\.\d{6}|\.\d{9})?\+00:00/) != nil, stamp)
        check("password stored under password:<id>", (try? core.secretGet(key: "password:\(id)")) == "smoke-pw", "")

        try? await Task.sleep(for: .milliseconds(5)) // the edit's clock must read later than the create's
        var edit = saved
        edit.host = "edited.smoke.invalid"
        await workspace.perform("edit") { try await workspace.save(edit, HostSecrets()) }
        let edited = workspace.connections.first { $0.id == id }
        let clock = edited?.clocks["host"] ?? ""
        check("edit stamps only the edited field's clock; updated_at follows it, created_at stays",
              clock > stamp && edited?.updatedAt == clock && edited?.createdAt == stamp && edited?.clocks.count == 40
                  && edited?.clocks.filter { $0.key != "host" }.values.allSatisfy { $0 == stamp } == true, clock)
        check("connect resolves the stored login", (try? edited.map(workspace.login(for:))) == Login(username: "root", password: "smoke-pw"), "")

        var copy = edited ?? saved
        copy.id = newID()
        copy.clocks = [:]
        await workspace.perform("duplicate") { try await workspace.save(copy, HostSecrets(copyFrom: id)) }
        check("duplicate is a new host and copies the original's password (copyFrom)",
              (workspace.connections.first { $0.id == copy.id }?.createdAt ?? "") > clock
                  && (try? core.secretGet(key: "password:\(copy.id)")) == "smoke-pw", error())

        await workspace.perform("delete") { try await workspace.delete(edited ?? saved) }
        check("deleted host gone from the list, its copy kept",
              !workspace.connections.contains { $0.id == id } && workspace.connections.contains { $0.id == copy.id }, error())

        func folder(_ name: String, in parent: String?) -> Folder? {
            try? Folder(json: ["id": .string(newID()), "name": .string(name), "created_at": "", "updated_at": "",
                               "clocks": [:], "parent_folder_id": parent.map(JSONValue.string) ?? .null])
        }
        guard let outer = folder("Outer", in: nil), let inner = folder("Inner", in: outer.id) else {
            return check("folder delete cascades to its subfolder and the hosts filed in them", false, "")
        }
        var filed = workspace.connections.first { $0.id == copy.id } ?? copy
        filed.folderID = inner.id
        await workspace.perform("file") {
            try await workspace.save(outer)
            try await workspace.save(inner)
            try await workspace.save(filed, HostSecrets())
        }
        let wasFiled = workspace.folders.count == 2 && workspace.connections.first?.folderID == inner.id
        await workspace.perform("delete folder") { try await workspace.delete(outer) }
        check("folder delete cascades to its subfolder and the hosts filed in them",
              wasFiled && workspace.folders.isEmpty && workspace.connections.isEmpty, error())
        check("known hosts listed (none yet)", (try? await core.entityList(kind: .knownHosts)) == "[]", "")
    }

    /// Home and the workspaces: the hosts card's rows, a row's Open into a workspace and back with the session alive (a
    /// local shell standing in for the host's SSH session), and the New host sheet's Connect.
    private static func home(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let core = workspace.core
        let error = { workspace.failure?.message ?? "" }
        func newID() -> String { UUID().uuidString.lowercased() }
        let folderID = newID(), webID = newID(), dbID = newID()
        guard let folder = try? Folder(json: ["id": .string(folderID), "name": "Prod", "created_at": "", "updated_at": "", "clocks": [:]]),
              let web = try? Connection(json: ["id": .string(webID), "name": "prod-web-01", "host": "10.0.4.11", "port": 22, "username": "deploy",
                                               "tags": [], "created_at": "", "updated_at": "", "clocks": [:]]),
              let db = try? Connection(json: ["id": .string(dbID), "host": "db.smoke.invalid", "port": 2222, "username": "pg",
                                              "folder_id": .string(folderID), "tags": [], "created_at": "", "updated_at": "", "clocks": [:]]),
              await workspace.perform("save hosts", {
                  try await workspace.save(folder)
                  try await workspace.save(web, HostSecrets())
                  try await workspace.save(db, HostSecrets())
              })
        else { return check("Home: hosts saved", false, error()) }
        let groups = workspace.homeGroups()
        let listed = groups.map { "\($0.title ?? "-"): \($0.rows.map { "\($0.name) \($0.detail)" }.joined(separator: ", "))" }
        check("Home lists the saved hosts by folder (name and address), This Mac's local terminal last of the unfiled ones; typing filters them",
              workspace.shown == nil && listed == ["-: prod-web-01 10.0.4.11, Local terminal This Mac", "Prod: db.smoke.invalid:2222 pg"]
                  && workspace.homeGroups(matching: "web").flatMap(\.rows).map(\.id) == [webID],
              listed.joined(separator: " | "))
        await workspace.perform("group") {
            if let web = workspace.connections.first(where: { $0.id == webID }) { try await workspace.newGroup("Edge", with: web) }
        }
        let edge = workspace.homeGroups().first { $0.title == "Edge" }
        await workspace.perform("ungroup") { if let folder = edge?.folder { try await workspace.deleteGroup(folder) } }
        check("Home's groups: a host moves into a new group; deleting the group keeps the host, in no group",
              edge?.rows.map(\.id) == [webID] && !workspace.folders.contains { $0.name == "Edge" && $0.deletedAt == nil }
                  && workspace.homeGroups().first { $0.title == nil }?.rows.contains { $0.id == webID } == true
                  && workspace.connections.contains { $0.id == webID },
              error())

        // The update check, against a release written to a temp file: a newer one is offered, the same one is not.
        let feed = dataDir.appending(path: "latest.json")
        let page = "https://github.com/soltz/soltz/releases/tag/v9.4.0"
        try? Data(#"{"tag_name":"v9.4.0","html_url":"\#(page)","body":"notes"}"#.utf8).write(to: feed)
        let newer = await workspace.updates.check(repo: "soltz/soltz", feed: feed, current: "9.3.12")
        let offered = workspace.updates.available?.version == "9.4.0"
        let same = await workspace.updates.check(repo: "soltz/soltz", feed: feed, current: "9.4.0")
        // A feed pointing anywhere but the repository's own pages is not offered.
        let elsewhere = await workspace.updates.check(repo: "other/app", feed: feed, current: "9.3.12")
        check("an update check offers a newer release and its page, nothing when this build is the newest, and never a page outside the repository",
              newer == .newer(.init(tagName: "v9.4.0", htmlUrl: URL(string: page)!)) && offered
                  && same == .current && elsewhere == .failed("The release has no download page.") && workspace.updates.available == nil,
              "\(newer) \(same) \(elsewhere)")

        // A row's Open: This Mac's starts a local shell in its workspace; a host with a live session returns to it.
        workspace.open(Workspace.thisMac)
        guard let local = workspace.activeSession else { return check("opening This Mac enters its workspace", false, "") }
        let opened = workspace.shown == Workspace.thisMac && local.args == nil
        workspace.newLocalTerminal()
        guard let stand = workspace.activeSession, await wait(until: { stand.isAttached && local.isAttached }) else {
            return check("opening a host enters its workspace", false, "no shell")
        }
        // A program in the terminal setting the clipboard (OSC 52): asked about, Don't Allow the default, and refused
        // it leaves the clipboard as it was. (Were it ever obeyed here, the clipboard is put back.)
        let board = NSPasteboard.general
        let (before, held) = (board.changeCount, board.string(forType: .string))
        func buttons(_ view: NSView) -> [NSButton] { (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons) }
        let sheet = { NSApp.windows.compactMap(\.attachedSheet).first }
        stand.terminal.feed(Data("\u{1B}]52;c;\(Data("soltz-smoke-clipboard".utf8).base64EncodedString())\u{07}".utf8))
        // The alert is up once it has its default button. That is asked of the panel, not read from the buttons' keys:
        // a default button has Return only while its panel is the key window, which a test run's never needs to be.
        let askedClipboard = await wait { sheet()?.defaultButtonCell != nil }
        let choices: [NSButton] = (sheet()?.contentView).map(buttons) ?? []
        let refusing = [sheet()?.defaultButtonCell?.title].compactMap { $0 }
        if let panel = sheet() { panel.sheetParent?.endSheet(panel, returnCode: .alertFirstButtonReturn) }
        let closed = await wait { sheet() == nil }
        check("a terminal program's clipboard write (OSC 52) is asked about, Don’t Allow the default; refused, the clipboard is untouched",
              askedClipboard && refusing == ["Don’t Allow"] && choices.contains { $0.title == "Allow" } && closed && board.changeCount == before,
              "asked \(askedClipboard), buttons \(choices.map(\.title)), default \(refusing), clipboard \(board.changeCount == before ? "untouched" : "CHANGED")")
        if board.changeCount != before {
            board.clearContents()
            if let held { board.setString(held, forType: .string) }
        }
        stand.hostID = webID
        workspace.show(nil)
        workspace.open(webID)
        let entered = workspace.shown == webID && workspace.activeSession === stand && workspace.tabs(of: webID).count == 1
            && workspace.tabs.count == 2
        workspace.show(Workspace.thisMac)
        let switched = workspace.shown == Workspace.thisMac && workspace.activeSession === local
            && workspace.tabs(of: webID).count == 1 && workspace.tabs(of: Workspace.thisMac).count == 1
        workspace.show(nil)
        check("opening a row shows its host's tab: This Mac's starts a local shell; a host with a live session returns to it; every host's tabs are in the one strip",
              opened && entered && workspace.liveState(webID) == true && workspace.liveState(dbID) == nil, "")
        check("another host's tab shows with both hosts' sessions still alive",
              switched && workspace.shown == nil && workspace.sessions[stand.id]?.isAttached == true && workspace.sessions[local.id] != nil
                  && !stand.ended && workspace.homeGroups().flatMap(\.rows).count == 3, "")
        // A session dragged from the sidebar onto a pane: a drop the system itself makes (`SystemDrop`), right of the
        // middle of the pane's terminal (which takes dropped text for itself).
        workspace.show(Workspace.thisMac)
        try? await Task.sleep(for: .milliseconds(300))
        // Those on screen: another tab's panes stay in the window, their terminals hidden.
        func terminals(_ view: NSView) -> [NSView] {
            view.isHidden ? [] : (view.registeredDraggedTypes.contains(.string) ? [view] : []) + view.subviews.flatMap(terminals)
        }
        let main = NSApp.windows.first { $0.identifier?.rawValue == "main" }
        func onTerminal() -> NSPoint? {
            main?.contentView.map(terminals)?.first.map { $0.convert(CGPoint(x: $0.bounds.midX + $0.bounds.width / 4, y: $0.bounds.midY), to: nil) }
        }
        var taken = false, clicks = false
        if let main, let point = onTerminal() {
            taken = await SystemDrop.send(Dragged(kind: .session, id: local.id), at: point, in: main)
            // What takes the drop lies over the terminal: a click there still has to reach it.
            clicks = main.contentView?.superview?.hitTest(point).map { !terminals($0).isEmpty } == true
        }
        let landed = await wait(2) { workspace.layout.root?.leaves.count == 2 }
        check("a sidebar session dropped on a terminal pane is taken by the pane, not by the terminal as text, and opens a new pane beside it in the same tab",
              taken && clicks && landed && workspace.layout.root?.sessionIds.first == local.id && workspace.dropTarget == nil && workspace.tabs.count == 2
                  && workspace.shown == Workspace.thisMac && workspace.activeSession !== local,
              "taken \(taken), a click reaches the terminal \(clicks), tabs \(workspace.tabs.count), panes \(workspace.layout.root?.leaves.count ?? 0) (the pointer has to be under the top quarter of the screen)")
        if let pane = workspace.activeSession, pane !== local { workspace.close(pane.id) }

        // Files from Finder, as the system drops them: a folder at a terminal pane's edge is an editor on it beside the
        // pane; a file in its middle is the terminal's own (its path pasted); a file on the strip is an editor's tab.
        let finder = FileManager.default.temporaryDirectory.appending(path: "soltz-smoke-drop-\(UUID().uuidString)")
        let droppedFile = finder.appending(path: "dropped.txt")
        try? FileManager.default.createDirectory(at: finder, withIntermediateDirectories: true)
        try? Data("dropped\n".utf8).write(to: droppedFile)
        defer { try? FileManager.default.removeItem(at: finder) }
        try? await Task.sleep(for: .milliseconds(300))
        var atEdge = false, inMiddle = false
        if let main, let term = main.contentView.map(terminals)?.first {
            atEdge = await SystemDrop.send(files: [finder], at: term.convert(CGPoint(x: term.bounds.maxX - 4, y: term.bounds.midY), to: nil), in: main)
        }
        let beside = await wait(2) { workspace.layout.root?.leaves.count == 2 && workspace.activeSession?.editor != nil }
        let besideRoot = workspace.activeSession?.editor.map { ($0.root as NSString).lastPathComponent }
        check("a folder from Finder dropped at a terminal pane's edge opens an editor on it beside the pane",
              atEdge && beside && besideRoot == finder.lastPathComponent && workspace.layout.root?.sessionIds.first == local.id,
              "taken \(atEdge), panes \(workspace.layout.root?.leaves.count ?? 0), editor on \(besideRoot ?? "none")")
        if let pane = workspace.activeSession, pane !== local { workspace.close(pane.id) }
        try? await Task.sleep(for: .milliseconds(300))
        if let main, let term = main.contentView.map(terminals)?.first {
            inMiddle = await SystemDrop.send(files: [droppedFile], at: term.convert(CGPoint(x: term.bounds.midX, y: term.bounds.midY), to: nil), in: main)
        }
        let pasted = await wait(2) { local.terminal.readScreenText()?.contains("dropped.txt") == true }
        check("a file from Finder dropped in a terminal's middle is handed on to the terminal, which types its path, and opens no pane",
              inMiddle && pasted && workspace.layout.root?.leaves.count == 1, "taken \(inMiddle), typed \(pasted)")
        local.send(Data([0x15])) // the line typed is cleared again
        let stripTabs = workspace.tabs.count
        var onStrip = false
        if let main, let height = main.contentView?.bounds.height, workspace.plusFrame != .zero {
            // On the strip's "+": what takes files lies over the whole bar (`FileDrop`), its buttons under it.
            onStrip = await SystemDrop.send(files: [droppedFile], at: NSPoint(x: workspace.plusFrame.midX, y: height - workspace.plusFrame.midY), in: main)
        }
        let fileTab = workspace.activeSession
        let shownFile = await wait(2) { fileTab?.editor?.tabs.contains { $0.hasSuffix("/dropped.txt") } == true }
        check("a file from Finder dropped on the strip is a new tab: an editor on its folder with the file open",
              onStrip && shownFile && workspace.tabs.count == stripTabs + 1, "tabs \(workspace.tabs.count)")
        if let fileTab, fileTab !== local { workspace.close(fileTab.id) }
        // A folder in no repository dropped on the sidebar is kept as a project all the same, with no git.
        let plain = finder.appending(path: "plain")
        try? FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let plainAsked = workspace.addProjects([plain])
        let plainKept = await wait(2) {
            plainAsked && workspace.pinned.contains { $0.hasSuffix("/plain") }
                && workspace.projects.values.contains { $0.root.hasSuffix("/plain") && !$0.isRepository && $0.branch == nil }
        }
        check("a folder in no git repository dropped on the sidebar is kept as a project, with no branch", plainKept, "kept \(workspace.pinned)")
        workspace.pinned.removeAll { $0.hasSuffix("/plain") }
        // A folder in a repository dropped on the sidebar is a project of This Mac, kept there.
        _ = await GitRunner.local.run(["init", "-q"], finder.path(percentEncoded: false))
        let asked = workspace.addProjects([droppedFile])
        let kept = await wait(2) { asked && workspace.pinned.contains { $0.hasSuffix("/" + finder.lastPathComponent) } }
        check("a folder from Finder dropped on the sidebar is kept as This Mac's project, a file as its folder's", kept, "kept \(workspace.pinned)")
        workspace.pinned.removeAll { $0.hasSuffix("/" + finder.lastPathComponent) }
        workspace.show(Workspace.thisMac)
        try? await Task.sleep(for: .milliseconds(300))

        check("the same row dropped on the tabs opens a new tab",
              workspace.dropped(Dragged(kind: .session, id: local.id), before: nil) && workspace.tabs.count == 3 && workspace.layout.root?.leaves.count == 1, "")
        let strip = workspace.tabs.map(\.id)
        let first = strip.count == 3 && workspace.dropped(Dragged(kind: .tab, id: strip[2]), before: strip[0])
            && workspace.tabs.map(\.id) == [strip[2], strip[0], strip[1]]
        check("a tab dragged onto another takes its place in the strip, hosts mixed; dropped at the strip's end it goes last",
              first && workspace.dropped(Dragged(kind: .tab, id: strip[2]), before: nil) && workspace.tabs.map(\.id) == strip, "")
        // A tab from the strip dropped on the pane on screen (the new tab's): it joins it, and leaves the strip.
        try? await Task.sleep(for: .milliseconds(300))
        var joined = false
        if let main, let point = onTerminal(), let tab = workspace.tabs.first(where: { $0.root.sessionIds == [local.id] }) {
            joined = await SystemDrop.send(Dragged(kind: .tab, id: tab.id), at: point, in: main)
        }
        check("a tab dropped on a pane joins it as a pane and leaves the strip; the tab on screen cannot be dropped on itself",
              joined && workspace.tabs.count == 2 && workspace.layout.root?.sessionIds.contains(local.id) == true && workspace.layout.root?.leaves.count == 2
                  && workspace.layout.activeSplitTabId.map { !workspace.lands(Dragged(kind: .tab, id: $0), on: local.id) } == true,
              "taken \(joined), tabs \(workspace.tabs.count), panes \(workspace.layout.root?.leaves.count ?? 0)")
        // A pane dragged by its header onto another moves there; floated, it is over the panel, listed under
        // its host all the same, until it is brought back.
        var moved = false
        let panes = workspace.layout.root?.sessionIds ?? []
        if let main, panes.count == 2, let point = onTerminal() {
            // The point is in the first pane's terminal; the second pane is dropped on its right half.
            moved = await SystemDrop.send(Dragged(kind: .pane, id: panes[1]), at: point, in: main)
        }
        check("a pane dropped on another moves beside it, and cannot be dropped on itself",
              moved && workspace.layout.root?.leaves.count == 2 && workspace.tabs.count == 2 && !workspace.lands(Dragged(kind: .pane, id: panes[0]), on: panes[0]),
              "taken \(moved), panes \(workspace.layout.root?.leaves.count ?? 0)")
        workspace.float(local.id)
        try? await Task.sleep(for: .milliseconds(300))
        let floats = workspace.floating == [local.id] && workspace.layout.root?.leaves.count == 1 && workspace.sessions(of: Workspace.thisMac).contains { $0 === local }
            && !local.ended && main?.contentView.map(terminals)?.count == 2
        // Minimized, its card gives way to a capsule and its terminal leaves the screen; a click's action brings both back.
        workspace.setMinimized(local.id, true)
        try? await Task.sleep(for: .milliseconds(300))
        let capsule = workspace.minimized == [local.id] && workspace.floating == [local.id] && main?.contentView.map(terminals)?.count == 1
        workspace.setMinimized(local.id, false)
        try? await Task.sleep(for: .milliseconds(300))
        check("a floating pane minimizes to a capsule and comes back to its card, still open",
              capsule && workspace.minimized.isEmpty && main?.contentView.map(terminals)?.count == 2 && !local.ended, "minimized \(capsule)")
        // Its header dropped on the middle of the pane left in the tab (the larger terminal's): they change places.
        let stayed = workspace.layout.root?.sessionIds.first ?? ""
        var swapped = false
        if let main, let large = main.contentView.map(terminals)?.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) {
            swapped = await SystemDrop.send(Dragged(kind: .pane, id: local.id), at: large.convert(CGPoint(x: large.bounds.midX, y: large.bounds.midY), to: nil), in: main)
        }
        check("a floating pane dropped on the middle of a pane takes its place, and that pane floats in its stead",
              swapped && workspace.layout.root?.sessionIds == [local.id] && workspace.floating == [stayed], "taken \(swapped), floating \(workspace.floating.count)")
        workspace.restore(stayed)
        check("a floated pane leaves its tab for a card over the panel, its terminal still on screen and its session listed; it comes back as a pane",
              floats && workspace.floating.isEmpty && workspace.layout.root?.leaves.count == 2 && workspace.activeSession?.id == stayed, "floated \(floats)")
        workspace.closeAll()

        // The New host card's Connect: saved as the full editor saves a host, then connected (no login typed: the prompt).
        var form = NewHostForm()
        form.host = "ops@new.smoke.invalid:2200" // pasted whole: spread over the three fields
        form.spreadAddress()
        form.label = " New smoke "
        let saved = await workspace.create(form)
        check("New host's Connect stores the host (its label trimmed, a pasted address spread to host, user and port; persistent), then asks for its login",
              saved.map { $0.name == "New smoke" && $0.host == "new.smoke.invalid" && $0.port == 2200 && $0.username == "ops" && $0.persistSession == true
                  && $0.clocks.count == Workspace.connectionClocks.count } == true
                  && workspace.connectForm?.connection?.id == saved?.id && workspace.connectForm?.save == true,
              error())
        workspace.connectForm = nil
        await workspace.perform("delete hosts") {
            for row in workspace.connections where [webID, dbID, saved?.id].contains(row.id) { try await workspace.delete(row) }
            try await workspace.delete(folder)
        }
    }

    /// Keys, identities and connect arguments through the calls the keychain and hosts pages make.
    /// Secrets are compared, never printed.
    private static func keychain(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let core = workspace.core
        let error = { workspace.failure?.message ?? "" }
        func newID() -> String { UUID().uuidString.lowercased() }
        func row(_ fields: JSONObject) -> JSONObject {
            fields.merging(["id": .string(newID()), "created_at": "", "updated_at": "", "clocks": [:]]) { given, _ in given }
        }

        // Keychain: generate, save, derive, identity.
        let keyID = newID()
        guard let pair = try? await workspace.keyOperations.generate(KeyGenOptions(keyType: "ed25519")),
              let key = try? SshKey(json: row(["id": .string(keyID), "name": "Smoke key", "key_type": "ED25519"])),
              await workspace.perform("save key", { try await workspace.save(key, KeySecrets(privateKey: pair.privateKey, publicKey: pair.publicKey)) }),
              let savedKey = workspace.keys.first(where: { $0.id == keyID })
        else { return check("ed25519 key generated by the core and saved", false, error()) }
        check("ed25519 key generated by the core, saved as upstream key_save stamps it (5 clocks), both halves in key:<id>:…",
              savedKey.clocks.keys.sorted() == Workspace.keyClocks.sorted() && Set(savedKey.clocks.values) == [savedKey.createdAt]
                  && pair.privateKey.contains("BEGIN OPENSSH PRIVATE KEY")
                  && (try? core.secretGet(key: "key:\(keyID):private")) == pair.privateKey
                  && (try? core.secretGet(key: "key:\(keyID):public")) == pair.publicKey,
              "public key type \(pair.publicKey.split(separator: " ").first ?? "?")")

        await workspace.perform("clear public half") { try await workspace.save(savedKey, KeySecrets(publicKey: "")) }
        let cleared = (try? core.secretGet(key: "key:\(keyID):public")) == nil
        let derived = try? await workspace.keyOperations.publicKey(savedKey)
        check("public key derived from the stored private half by the core (ensurePublicKey) and stored again",
              cleared && derived?.split(separator: " ").prefix(2) == pair.publicKey.split(separator: " ").prefix(2)
                  && (try? core.secretGet(key: "key:\(keyID):public")) == derived, "")

        let identityID = newID()
        guard let identity = try? Identity(json: row(["id": .string(identityID), "name": "Smoke identity", "username": "deploy",
                                                      "key_id": .string(keyID), "tags": []])),
              await workspace.perform("save identity", { try await workspace.save(identity, IdentitySecrets(password: "smoke-identity-pw")) }),
              let savedIdentity = workspace.identities.first(where: { $0.id == identityID })
        else { return check("identity using the key saved", false, error()) }
        check("identity using the key saved as upstream identity_save stamps it (6 clocks), password in identity:<id>:password",
              savedIdentity.clocks.keys.sorted() == Workspace.identityClocks.sorted() && savedIdentity.keyID == keyID
                  && (try? core.secretGet(key: "identity:\(identityID):password")) == "smoke-identity-pw", "")

        // Connect arguments for a host behind a jump host and a SOCKS5 proxy, logging in with the identity.
        let jumpID = newID(), hostID = newID(), envID = newID()
        guard let jump = try? Connection(json: row(["id": .string(jumpID), "host": "jump.smoke.invalid", "port": 2222,
                                                     "username": "hop", "tags": []])),
              let host = try? Connection(json: row([
                  "id": .string(hostID), "host": "target.smoke.invalid", "port": 22, "username": "ignored", "tags": [],
                  "identity_id": .string(identityID), "jump_hosts": [["id": .string(newID()), "connection_id": .string(jumpID)]],
                  "proxy": ["mode": "socks5", "host": "proxy.smoke.invalid", "username": "proxyuser"], "keepalive_preset": "fast",
                  "env_vars": [["id": .string(envID), "key": "LANG", "value": "smoke-env-value"]], "pre_command": " echo hi ",
              ])),
              await workspace.perform("save hosts", {
                  try await workspace.save(jump, HostSecrets(password: "smoke-jump-pw"))
                  try await workspace.save(host, HostSecrets(proxyPassword: "smoke-proxy-pw"))
              }),
              let saved = workspace.connections.first(where: { $0.id == hostID }),
              let args = try? workspace.connectArgs(for: saved, login: workspace.login(for: saved))
        else { return check("connect arguments resolved for a host with a jump host and a proxy", false, error()) }
        let soltzKeys: Set = [
            "sessionId", "host", "port", "username", "password", "privateKey", "passphrase", "connectionId", "jumpHosts", "envVars",
            "agentForwarding", "legacyAlgorithms", "preCommand", "autoForward", "shellIntegration", "keepaliveIntervalSecs",
            "keepaliveMax", "persist", "detachedTtlSecs", "restore", "attachOnly", "cols", "rows", "initialCwd", "proxy", "knock",
            "terminalColors",
        ]
        let hop = args["jumpHosts"]?.array?.first, proxy = args["proxy"]
        func keys(_ value: JSONValue?) -> [String] { if case .object(let o)? = value { o.keys.sorted() } else { [] } }
        // The variable's value is in the vault, not in the host's row on disk; the row in memory has it.
        let onDisk = (try? String(contentsOf: dataDir.appending(path: "connections.json"), encoding: .utf8)) ?? "?"
        check("a host's environment variable value and its pre-command are kept in the vault, not in connections.json",
              !onDisk.contains("smoke-env-value") && onDisk.contains("LANG") && !onDisk.contains("echo hi")
                  && (try? core.secretGet(key: Workspace.envKey(hostID, envID))) == "smoke-env-value"
                  && (try? core.secretGet(key: "command:\(hostID):pre"))?.contains("echo hi") == true && saved.preCommand?.contains("echo hi") == true, "")
        check("connect arguments: upstream's 27 ssh_connect keys, soltz- session id, the identity's login (its key alone, never the password beside it), keepalive fast 2/2, persist, 24 h TTL",
              Set(args.keys) == soltzKeys && args["sessionId"]?.string?.hasPrefix("soltz-") == true
                  && args["username"] == "deploy" && args["privateKey"]?.string == pair.privateKey
                  && args["password"] == .null && args["passphrase"] == .null
                  && args["keepaliveIntervalSecs"] == 2 && args["keepaliveMax"] == 2 && args["persist"] == true
                  && args["shellIntegration"] == true && args["detachedTtlSecs"] == 86400 && args["attachOnly"] == .null
                  && args["envVars"] == [["LANG", "smoke-env-value"]] && args["preCommand"] == "echo hi" && args["knock"] == .null
                  && args["autoForward"] == false,
              "keys \(Set(args.keys).symmetricDifference(soltzKeys).sorted())")
        check("jump host resolved from its saved connection: {host, port, username, password} and its own legacyAlgorithms",
              keys(hop) == ["host", "legacyAlgorithms", "password", "port", "username"] && hop?["legacyAlgorithms"] == false
                  && hop?["host"] == "jump.smoke.invalid" && hop?["port"] == 2222
                  && hop?["username"] == "hop" && hop?["password"]?.string == "smoke-jump-pw", "\(keys(hop))")
        check("proxy resolved as upstream resolveProxy: socks5, default port 1080, username, proxy_password:<id>",
              keys(proxy) == ["host", "kind", "password", "port", "username"] && proxy?["kind"] == "socks5"
                  && proxy?["port"] == 1080 && proxy?["password"]?.string == "smoke-proxy-pw", "\(keys(proxy))")

        // A coded core error shows upstream's en text: connection refused by this machine's port 1 (no server involved).
        var refused = ConnectForm()
        (refused.host, refused.port, refused.username, refused.password) = ("127.0.0.1", 1, "smoke", "x")
        let probe = TerminalSession(title: "probe", font: workspace.font)
        do {
            try await workspace.connectSsh(probe, workspace.connectArgs(for: refused.target(), login: refused.login(key: nil)))
            check("refused connect shows upstream's connection-refused text", false, "it connected")
        } catch {
            check("refused connect shows upstream's connection-refused text", describe(error) == ErrorCode.connectionRefused.text, describe(error))
        }
        probe.close()

        await workspace.perform("delete key") { try await workspace.delete(savedKey) }
        check("deleted key is a tombstone; its secrets stay, as in upstream",
              !workspace.keys.contains { $0.id == keyID } && (try? core.secretGet(key: "key:\(keyID):private")) == pair.privateKey, error())
    }

    /// The Files page local ↔ local on two temp folders, copies through the app's queue, a conflict answered Skip then
    /// Replace, and a delete through the pane's provider into the Trash (that one item is removed again).
    private static func files(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        print("[INFO] no SSH server is available to the smoke run: no remote (SFTP) file operation runs here")
        let fm = FileManager.default
        let root = dataDir.appending(path: "files").path(percentEncoded: false)
        let left = root + "/left", right = root + "/right"
        func put(_ path: String, _ data: Data) throws {
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try data.write(to: URL(filePath: path))
        }
        func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
        do {
            try put(left + "/hello.txt", Data("hello".utf8))
            try put(left + "/tree/sub/deep.txt", Data("deep".utf8))
            try put(left + "/tree/data.bin", Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 7) }))
            try fm.createDirectory(atPath: right, withIntermediateDirectories: true)
        } catch {
            return check("Files: temp folders set up", false, "\(error)")
        }

        // A files pane on This Mac stands in for a host's (the app opens them on hosts only): a local session has
        // This Mac's files for its own.
        workspace.newLocalTerminal()
        defer { workspace.closeAll() }
        if let pane = workspace.activeSession {
            pane.filesPath = left
            pane.showsFiles = true
        }
        check("a files pane lists its folder's 2 items, in a tab like a terminal's",
              await wait { tables().contains { $0.numberOfRows == 2 } } && workspace.shown == Workspace.thisMac
                  && workspace.activeSession.map(workspace.label(of:)) == "left",
              tables().map { "\($0.numberOfRows) rows" }.joined(separator: ", "))

        // A sidebar row dropped on the files pane's list (an AppKit table, which takes dropped files for itself)
        // opens a pane beside it as it does over a terminal; that pane is closed again for what follows.
        let filesPane = workspace.activeSession, tabCount = workspace.tabs.count
        var onList = false
        if let main = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }), let table = tables().first(where: { $0.numberOfRows == 2 })?.view {
            onList = await SystemDrop.send(Dragged(kind: .host, id: Workspace.thisMac), at: table.convert(CGPoint(x: table.bounds.midX, y: table.bounds.midY), to: nil), in: main)
        }
        let newPane = await wait(2) { workspace.layout.root?.leaves.count == 2 }
        check("a sidebar row dropped on a files pane's list is taken by the pane and opens a pane beside it",
              onList && newPane && workspace.tabs.count == tabCount && workspace.activeSession !== filesPane, "taken \(onList)")
        if let pane = workspace.activeSession, pane !== filesPane { workspace.close(pane.id) }

        let queue = workspace.transfers, local = workspace.fileProvider(for: nil)
        guard let listed = try? await local.list(left), let file = listed.first(where: { $0.name == "hello.txt" }),
              let tree = listed.first(where: { $0.name == "tree" })
        else { return check("left folder listed by the pane's provider", false, "") }
        queue.enqueue([file, tree], from: local, to: local, into: right)
        let rows = { queue.transfers.filter { $0.label == "hello.txt" || $0.label == "tree" } }
        let copied = await wait { rows().count == 2 && rows().allSatisfy(\.settled) }
        check("a file and a folder tree copied through the app's queue: both rows done, contents equal",
              copied && rows().allSatisfy { $0.status == .done }
                  && fm.contentsEqual(atPath: left + "/hello.txt", andPath: right + "/hello.txt")
                  && fm.contentsEqual(atPath: left + "/tree", andPath: right + "/tree"),
              rows().map { "\($0.label) \($0.status)" }.joined(separator: ", "))

        try? Data("hello v2".utf8).write(to: URL(filePath: left + "/hello.txt"))
        queue.enqueue([file], from: local, to: local, into: right)
        check("copying onto an existing file asks first, the conflict sheet on screen",
              await wait { queue.conflicts.count == 1 && NSApp.windows.contains { $0.attachedSheet != nil } }, "")
        if let pending = queue.conflicts.first { queue.resolveConflict(pending.id, .skip) }
        check("Skip leaves the existing file alone and drops the row",
              await wait { queue.conflicts.isEmpty && rows().count == 2 } && text(right + "/hello.txt") == "hello",
              text(right + "/hello.txt") ?? "missing")

        queue.enqueue([file], from: local, to: local, into: right)
        _ = await wait { queue.conflicts.count == 1 }
        if let pending = queue.conflicts.first { queue.resolveConflict(pending.id, .overwrite) }
        check("Replace copies over it: row done, new content",
              await wait { queue.transfers.first?.status == .done } && text(right + "/hello.txt") == "hello v2",
              "\(queue.transfers.first.map { "\($0.status)" } ?? "no row")")

        let name = "soltz-smoke-trash-\(UUID().uuidString).txt"
        let doomed = left + "/" + name
        let trashed = fm.homeDirectoryForCurrentUser.appending(path: ".Trash/\(name)").path(percentEncoded: false)
        try? Data("trash me".utf8).write(to: URL(filePath: doomed))
        let deleted: Bool
        do {
            try await local.delete(doomed) // what the pane's Move to Trash runs
            deleted = true
        } catch {
            deleted = false
        }
        let inTrash = text(trashed) == "trash me"
        try? fm.removeItem(atPath: trashed)
        check("Move to Trash through the pane's provider: gone from its folder, in the Trash; that Trash item removed",
              deleted && !fm.fileExists(atPath: doomed) && inTrash && !fm.fileExists(atPath: trashed), trashed)
        if let shown = tables().first(where: { $0.view is CanvasView }) {
            await canvasFiles(shown, workspace, left, check)
            await canvasFileCards(shown, workspace, left, check)
        } else {
            check("the canvas Files list: on screen", false, "\(tables().map { type(of: $0.view) })")
        }
    }

    /// A user's click on the window during a test run, as one dismissed an e2e alert mid-check: a click on the alert's
    /// button, through the app's event queue, is dropped and the alert stays.
    private static func strayClick(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        workspace.failure = Failure(title: "Smoke", message: "stray click")
        defer { workspace.failure = nil }
        func buttons(_ view: NSView) -> [NSButton] { ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons) }
        guard await wait(until: { NSApp.windows.contains { $0.attachedSheet != nil } }),
              let sheet = NSApp.windows.lazy.compactMap(\.attachedSheet).first,
              let button = sheet.contentView.flatMap({ buttons($0).first })
        else { return check("a stray click on an alert during a test run is dropped", false, "no alert on screen") }
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: sheet.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                .map { NSApp.postEvent($0, atStart: false) }
        }
        // A click is handled within a frame or two; half a second without the alert going is the answer.
        let dismissed = await wait(0.5) { workspace.failure == nil || sheet.sheetParent == nil }
        check("a stray click on an alert's button during a test run is dropped: the alert and its error stay",
              !dismissed, "button “\(button.title)”")
    }

    /// An editor's tabs, keys and what is written under it; then a shell's project, its review, the comments typed
    /// back to it, and a page on the port it listens on. In a repository made in the run's own folder.
    private static func projects(_ workspace: Workspace, _ dataDir: URL, _ check: (String, Bool, String) -> Void) async {
        let folder = dataDir.appending(path: "project"), git = GitRunner.local
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.path(percentEncoded: false)
        for name in ["a.txt", "b.txt"] { try? "first\n".write(to: folder.appending(path: name), atomically: true, encoding: .utf8) }
        guard await git.run(["init", "-q", "-b", "work"], path) != nil, await git.run(["add", "."], path) != nil,
              await git.run(["-c", "user.name=Soltz", "-c", "user.email=smoke@soltz.invalid", "commit", "-qm", "First"], path) != nil
        else { return check("a repository made for the projects' checks", false, "no git") }

        workspace.newEditorPane(from: nil, in: path)
        guard let page = workspace.activeSession?.editor, await wait(until: { page.changes != nil && !page.listed.isEmpty }) else {
            return check("an editor on the repository", false, "")
        }
        let a = page.root + "/a.txt", b = page.root + "/b.txt"
        page.open(a, keep: true)
        _ = await wait { page.current == a }
        page.open(b, keep: true)
        _ = await wait { page.current == b }
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code).map(page.takes) ?? false
        }
        let stepped = key(String(NSEvent.SpecialKey.leftArrow.unicodeScalar), 123, [.command, .option, .numericPad, .function]) && page.current == a
        let wrapped = page.wrapsNow && key("z", 6, .option) && !page.wrapsNow && key("z", 6, .option) && page.wrapsNow
        let beside = key("\\", 42, .command) && page.columns == [a, b] && page.current == b
        let alone = key("|", 42, [.command, .shift]) && page.columns == [b]
        page.move(b, to: a)
        let moved = page.tabs == [b, a]
        check("an editor's keys: ⌥⌘← to the tab before, ⌥Z wraps or not, ⌘\\ puts the file used before beside this one, ⇧⌘\\ shows it alone; a tab moved takes another's place",
              stepped && wrapped && beside && alone && moved, "stepped \(stepped), wrapped \(wrapped), beside \(beside), alone \(alone), moved \(moved)")

        // The search: a file by its name, a line by its text; the line found is where the cursor goes.
        try? "one\ntwo\nneedle here\n".write(to: folder.appending(path: "c.txt"), atomically: true, encoding: .utf8)
        page.beginSearch()
        _ = await wait(1) { false } // the names are read
        page.look(for: "c.t")
        let named = page.search?.files == ["c.txt"]
        page.endSearch()
        page.beginFind()
        page.find("NEEDLE")
        let lined = await wait { page.finding.files.map(\.path) == ["c.txt"] && page.finding.files.first?.rows.map(\.hit) == [false, false, true] }
        page.finding.matchesCase = true
        page.find()
        let cased = await wait { page.finding.files.isEmpty && !page.finding.looking }
        page.finding.matchesCase = false
        page.find()
        _ = await wait { page.finding.hits.count == 1 }
        page.openFound()
        let c = page.root + "/c.txt"
        let landed = await wait { !page.showsFind && page.current == c && page.open[c]?.controller?.cursorPositions.first?.start.line == 3 }
        check("the editor opens a file by its name, finds a line by its text with the lines round it, in any case unless asked, and opens the file at that line",
              lined && named && cased && landed, "lined \(lined), named \(named), cased \(cased), landed \(landed)")
        page.close(c)
        try? FileManager.default.removeItem(at: folder.appending(path: "c.txt"))

        // A new text has no file until ⌘S names it: a new file of the folder, never over one that is there.
        page.newFile()
        let blank = page.current.flatMap { page.open[$0] }
        blank?.text.replaceCharacters(in: NSRange(location: 0, length: 0), with: "new\n")
        page.save()
        let unnamed = blank?.untitled == true && page.naming != nil
        await page.saveNew(as: "a.txt")
        let refused = page.current == blank?.path && page.problem != nil
        await page.saveNew(as: "../out.txt")
        let inside = page.current == blank?.path
        await page.saveNew(as: "d.txt")
        let d = page.root + "/d.txt"
        let made = await wait { page.current == d && page.open[d]?.dirty == false && (try? String(contentsOfFile: d, encoding: .utf8)) == "new\n" }
        let own = workspace.activeSession.map { workspace.newChoices(from: $0, .right).map(\.title) } == ["Terminal", "New File", "Open File…", "Web"]
        check("a new file in the editor is a text with no file until ⌘S names it, in the folder and over nothing; an editor's new is a file, not another editor",
              unnamed && refused && inside && made && own && (try? String(contentsOfFile: a, encoding: .utf8)) == "first\n" && page.tabs == [b, d, a], // after the tab shown
              "unnamed \(unnamed), refused \(refused), inside \(inside), made \(made), own \(own), tabs \(page.tabs.map { ($0 as NSString).lastPathComponent })")
        page.close(d)
        try? FileManager.default.removeItem(atPath: d)

        // Written under the editor, as an agent writes: a file with no edit of the user's takes the new text, one
        // with edits keeps them.
        try? "theirs\n".write(to: URL(filePath: a), atomically: true, encoding: .utf8)
        if let mine = page.open[b] {
            mine.text.replaceCharacters(in: NSRange(location: 0, length: mine.text.length), with: "mine\n")
            mine.dirty = true
        }
        try? "theirs too\n".write(to: URL(filePath: b), atomically: true, encoding: .utf8)
        await page.refresh()
        let taken = page.open[a]?.text.string == "theirs\n" && page.open[a]?.dirty == false
        let kept = page.open[b]?.text.string == "mine\n" && page.open[b]?.dirty == true && page.open[b]?.disk == "first\n"
        let counted = await wait { page.changes?.count == 2 } // git's word comes in after the files are read
        check("a file changed on disk is read again in the editor; one with unsaved edits keeps them, and knows the disk has other text",
              taken && kept && counted, "taken \(taken), kept \(kept), changes \(page.changes?.count ?? -1)")
        page.open[b]?.dirty = false // nothing to ask about as it closes

        let saved = workspace.saved
        workspace.closeAll()
        workspace.reopen(saved)
        check("a launch reopens an editor's files in their tabs, the one shown shown",
              await wait { workspace.sessions.values.contains { $0.editor?.tabs == [b, a] && $0.editor?.current == b } }, "")
        workspace.closeAll()

        // A shell in the repository: its project, with the branch and what changed, under This Mac.
        let shell = workspace.newLocalTerminal(in: path)
        guard await wait(until: { shell.isAttached && shell.terminal.readScreenText() != nil }) else { return check("a shell in the repository", false, "") }
        workspace.refreshProject(of: shell, cooldown: .zero)
        let found = await wait { workspace.project(of: shell).map { $0.branch == "work" && $0.changed == 2 } == true }
        let project = workspace.project(of: shell)
        let listed = workspace.projects(of: Workspace.thisMac).map(\.name) == ["project"]
        project.map { workspace.pin($0, true) }
        check("a shell in a git repository is in that project, with its branch and how many files changed",
              found && listed, "found \(found), listed \(listed) \(workspace.projects(of: Workspace.thisMac).map(\.name)), branch \(project?.branch ?? "none"), changed \(project?.changed ?? -1)")

        // The sidebar's search finds a host by what it holds too: a project's name, a session's.
        shell.name = "deploy logs"
        let searched = ["project", "deploy", "nowhere"].map { workspace.homeGroups(matching: $0).flatMap(\.rows).map(\.id) }
        shell.name = nil
        check("the sidebar's search finds a host by a project or a session under it", searched == [[Workspace.thisMac], [Workspace.thisMac], []], "\(searched)")

        // What a new pane is to be is asked, the same from the strip, a pane and the sidebar: here a terminal, in a
        // pane at the shell's right.
        let choices = workspace.newChoices(from: shell, .right)
        choices.first?.run()
        let started = workspace.activeSession
        // In its project as it is made, not at the end of the host's rows until git answers (`knownProject`).
        let placed = started?.project != nil && started?.project == shell.project
        let asked = choices.map(\.title) == ["Terminal", "Editor", "Web"] && started !== shell && workspace.layout.root?.leaves.count == 2
        let inProject = workspace.newChoices(in: project).map(\.title) == ["Terminal", "Editor", "Web"]
        check("a new pane asks what it is to be: a terminal, an editor or a page; the terminal opens in a pane beside the one asked from, in its project at once",
              asked && inProject && placed, "asked \(choices.map(\.title)), project \(started?.project ?? "none") against \(shell.project ?? "none")")
        started.map { workspace.close($0.id) }

        // Its changes beside it, and a comment on a line typed back into it.
        workspace.review(shell)
        let review = workspace.activeSession, changes = review?.editor
        let reviewing = review !== shell && changes?.reviewed == shell.id && changes?.showsChanges == true
            && workspace.layout.root?.leaves.count == 2
        _ = await wait { changes?.changes?.count == 2 }
        changes?.comment(on: a, line: 0)
        if changes?.comments.isEmpty == false { changes?.comments[0].text = "Say why" }
        changes?.sendComments()
        let typed = await wait { shell.screenLines.contains { $0.contains("a.txt:1: Say why") } }
        check("Review opens the project's changes beside the pane, and a comment on a line is typed into that pane's terminal, not run",
              reviewing && typed && changes?.comments.isEmpty == true, "reviewing \(reviewing), typed \(typed)")
        workspace.route(Data([3]), from: shell.id) // ⌃C: the line is let go

        // A program in the shell listens on a port of this Mac: the pane knows, and a page opens on it.
        let port = Int.random(in: 42000..<48000)
        workspace.route(Data("nc -l 127.0.0.1 \(port)\n".utf8), from: shell.id)
        var heard = false
        for _ in 0..<20 where !heard {
            workspace.refreshProject(of: shell, cooldown: .zero)
            heard = await wait(1) { shell.ports == [port] }
        }
        workspace.preview(port, beside: shell)
        let page2 = workspace.activeSession?.web?.url?.absoluteString
        check("a port a pane's program listens on is the pane's, and its preview is a page on it beside the pane",
              heard && page2?.hasPrefix("http://localhost:\(port)") == true && project.map(workspace.ports(of:)) == [port], "ports \(shell.ports), page \(page2 ?? "none")")
        workspace.closeAll()
        // Kept by hand, the project is listed with no tab in it; let go, it is gone.
        let pinned = workspace.projects(of: Workspace.thisMac).map(\.name) == ["project"]
        project.map { workspace.pin($0, false) }
        check("a project kept in the sidebar stays with no tab in it, and goes when it is let go",
              pinned && workspace.projects(of: Workspace.thisMac).isEmpty, "pinned \(pinned), listed \(workspace.projects(of: Workspace.thisMac).map { "\($0.name) \($0.root)" })")
    }

    /// ⇧⌘ with an arrow and ⇧⌘+, each key handed to the menu bar as the app's key monitor hands it.
    private static func keys(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        guard let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }), let content = window.contentView else {
            return check("⇧⌘ with an arrow opens a pane on that side", false, "no window")
        }
        func press(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
            // A test run is not the active app, whose menus the system brings up to date before a key: done here.
            for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] { menu.delegate?.menuNeedsUpdate?(menu) }
            return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window.windowNumber, context: nil, characters: characters,
                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code).map(workspace.handleKey) ?? false
        }
        func arrow(_ key: NSEvent.SpecialKey, _ code: UInt16) -> Bool {
            press(String(key.unicodeScalar), code, [.command, .shift, .numericPad, .function])
        }
        var wrong: [String] = []
        let arrows: [(String, NSEvent.SpecialKey, UInt16, (CGRect, CGRect) -> Bool)] = [
            ("right", .rightArrow, 124, { $0.minX >= $1.maxX }), ("left", .leftArrow, 123, { $0.maxX <= $1.minX }),
            ("above", .upArrow, 126, { $0.maxY <= $1.minY }), ("below", .downArrow, 125, { $0.minY >= $1.maxY }),
        ]
        for (name, key, code, placed) in arrows {
            workspace.closeAll()
            workspace.newLocalTerminal()
            let first = workspace.activeSession
            let taken = arrow(key, code)
            _ = await wait { workspace.layout.root?.leaves.count == 2 } // a menu's action runs a moment after its key
            let frames = workspace.layout.root.map { PaneLayout($0, in: CGRect(x: 0, y: 0, width: 100, height: 100)).panes } ?? []
            func frame(_ session: TerminalSession?) -> CGRect? { frames.first { $0.leaf.sessionId == session?.id }?.frame }
            if let new = frame(workspace.activeSession), let old = frame(first), taken, frames.count == 2, placed(new, old) { continue }
            wrong.append(name)
        }
        check("⇧⌘ with an arrow opens a pane on that side of the active one: right, left, above, below", wrong.isEmpty,
              wrong.joined(separator: ", "))
        // In a text field the chord is the field's: the text is selected to the start of its line, no pane opens.
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 20))
        text.string = "soltz"
        content.addSubview(text)
        window.makeFirstResponder(text)
        let panes = workspace.layout.root?.leaves.count
        let typed = arrow(.leftArrow, 123)
        check("⇧⌘← in a text field selects to the start of the line and opens no pane",
              typed && text.selectedRange() == NSRange(location: 0, length: 5) && workspace.layout.root?.leaves.count == panes,
              "selection \(text.selectedRange())")
        text.removeFromSuperview()
        // ⇧⌘+ asks what "+" asks, in a menu: closed here as soon as it opens, as nothing can answer it.
        nonisolated(unsafe) var asked: [[String]] = []
        let watch = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            // A turn later: a menu told to close as it opens stays open.
            RunLoop.main.perform(inModes: [.eventTracking, .common]) {
                MainActor.assumeIsolated {
                    guard let menu else { return }
                    asked.append(menu.items.map(\.title))
                    menu.cancelTrackingWithoutAnimation()
                }
            }
        }
        let plus = press("+", 24, [.command, .shift]), plain = press("=", 24, .command)
        NotificationCenter.default.removeObserver(watch)
        let tabs = workspace.layout.splitTabs.count
        let menu = workspace.newTabMenu()
        menu.performActionForItem(at: 0)
        check("⇧⌘+ asks what “+” asks, on This Mac a terminal, an editor or a page; ⌘= does not; Terminal opens a tab",
              plus && !plain && asked == [["Terminal", "", "Editor", "Web"]] && menu.items.allSatisfy { $0.isEnabled || $0.isSeparatorItem }
                  && workspace.layout.splitTabs.count == tabs + 1,
              "asked \(asked), ⌘= taken: \(plain), “+” at \(workspace.plusFrame)")
        workspace.closeAll()
        check("⇧⌘+ with no tab on screen opens a local terminal", press("+", 24, [.command, .shift]) && workspace.layout.splitTabs.count == 1, "")
        workspace.closeAll()
        // ⌘ and a number: that tab of the strip, ⌘9 the last; typed with the keys in a terminal, as they mostly are.
        for _ in 0..<3 { workspace.newLocalTerminal() }
        let strip = workspace.tabs.map(\.id)
        let second = press("2", 19, .command)
        let onSecond = await wait { workspace.layout.activeSplitTabId == strip[1] }
        let last = press("9", 25, .command)
        let onLast = await wait { workspace.layout.activeSplitTabId == strip.last }
        check("⌘2 shows the strip's second tab and ⌘9 its last, from a terminal with the keys",
              strip.count == 3 && second && onSecond && last && onLast,
              "taken \(second) \(last), on second \(onSecond), on last \(onLast)")
        workspace.closeAll()
    }

    private static func tables() -> [ShownList] { ShownList.all() }

    private static func wait(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}

extension Smoke {
    /// The editor's tree on the canvas (`EditorTreeCanvas`), clicked as the mouse clicks it: one click looks at a file, a
    /// second keeps it, ⌥ opens it beside, a click opens and closes a folder; the pointer's row is its path's tooltip;
    /// VoiceOver reads the rows.
    static func canvasTree(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        guard let editor = workspace.sessions.values.first(where: { $0.editor?.root.hasSuffix("/editor") == true })?.editor,
              let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) else {
            return check("the canvas tree: an editor is open", false, "")
        }
        func canvases(_ view: NSView) -> [CanvasView] { (view as? CanvasView).map { [$0] } ?? view.subviews.flatMap(canvases) }
        // The tree's canvas: other surfaces (the sidebar, Find) may be canvases with a list at their root as well.
        func tree() -> CanvasView? {
            window.contentView.map(canvases)?.first { canvas in
                guard !canvas.isHiddenOrHasHiddenAncestor, let list = canvas.root as? ListElement, list.rowCount > 0 else { return false }
                return list.accessibilityLabel(0) == editor.rows.first?.entry.name
            }
        }
        guard await wait(until: { tree() != nil }),
              let canvas = tree(),
              let list = canvas.root as? ListElement,
              await wait(until: { list.rowCount == editor.rows.count && editor.rows.contains { $0.entry.name == "deploy.sh" } }) else {
            return check("the canvas tree: drawn on a canvas, its rows the editor's", false, "")
        }
        func click(_ name: String, count: Int = 1, flags: NSEvent.ModifierFlags = []) {
            guard let index = editor.rows.firstIndex(where: { $0.entry.name == name }) else { return }
            let point = canvas.convert(CGPoint(x: list.rect(ofRow: index).midX, y: list.rect(ofRow: index).midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: count, pressure: 1) else { continue }
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
        }
        let deploy = editor.root + "/deploy.sh", lib = editor.root + "/lib"
        click("deploy.sh")
        let looked = await wait { editor.current == deploy && editor.passing == deploy }
        click("deploy.sh", count: 2)
        let kept = await wait { editor.current == deploy && editor.passing != deploy }
        click("lib")
        let opened = await wait { editor.expanded.contains(lib) && editor.rows.contains { $0.entry.name == "util.sh" } && list.rowCount == editor.rows.count }
        click("lib")
        let closed = await wait { !editor.expanded.contains(lib) && list.rowCount == editor.rows.count }
        click("run", flags: .option)
        let beside = await wait { editor.columns.count == 2 }
        // The row under the pointer is lit, and a file with edits not saved has its dot: each changes its row's pixels.
        func ink(_ image: CGImage?, _ rect: CGRect) -> Int {
            guard let image, let data = image.dataProvider?.data as Data? else { return -1 }
            var total = 0
            for y in Int(rect.minY * 2)..<Int(rect.maxY * 2) where y >= 0 && y < image.height {
                for x in Int(rect.minX * 2)..<Int(rect.maxX * 2) where x >= 0 && x < image.width { total += Int(data[y * image.bytesPerRow + x * 4 + 3]) }
            }
            return total
        }
        var lit = false, dotted = false, inks: [Int] = []
        // A row not shown: the file shown has the tint in place of the pointer's light.
        if let index = editor.rows.firstIndex(where: { $0.entry.name == "lib" }) {
            let row = list.rect(ofRow: index)
            let plain = ink(canvas.image(scale: 2), row)
            list.hover(at: CGPoint(x: row.midX, y: row.midY))
            let hovered = ink(canvas.image(scale: 2), row)
            list.hover(at: nil)
            lit = hovered > plain
            inks += [plain, hovered]
        }
        if let index = editor.rows.firstIndex(where: { $0.entry.name == "deploy.sh" }), let file = editor.open[deploy] {
            let row = list.rect(ofRow: index)
            try? await Task.sleep(for: .milliseconds(500)) // the tree has taken what the clicks changed (the file shown)
            let clean = ink(canvas.image(scale: 2), row)
            file.dirty = true
            dotted = await wait { ink(canvas.image(scale: 2), row) > clean }
            inks += [clean, ink(canvas.image(scale: 2), row)]
            file.dirty = false
        }
        let readable = canvas.accessibilityChildren()?.compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() } ?? []
        if let index = editor.rows.firstIndex(where: { $0.entry.name == "deploy.sh" }) {
            list.hover(at: CGPoint(x: list.rect(ofRow: index).midX, y: list.rect(ofRow: index).midY))
        }
        let tip = canvas.toolTip
        list.hover(at: nil)
        check("the canvas tree: one click looks, a second keeps, ⌥ opens beside, a folder opens and closes; the pointer's row is lit and its path the tip; a file with edits has its dot; VoiceOver reads the rows",
              looked && kept && opened && closed && beside && lit && dotted && readable.contains("deploy.sh") && readable.contains("lib") && tip == deploy,
              "looked \(looked), kept \(kept), opened \(opened), closed \(closed), beside \(beside), lit \(lit), dot \(dotted), ink \(inks), read \(readable), tip \(tip ?? "none")")
    }
}

/// A list on screen, an AppKit table or one on the canvas (a selectable `ListElement`): what the checks count and drop on.
struct ShownList {
    let view: NSView
    let numberOfRows: Int

    @MainActor static func all() -> [ShownList] {
        func walk(_ view: NSView) -> [ShownList] {
            var found: [ShownList] = []
            if let table = view as? NSTableView { found.append(ShownList(view: table, numberOfRows: table.numberOfRows)) }
            if let canvas = view as? CanvasView, let list = canvas.root as? ListElement, list.selectable {
                found.append(ShownList(view: canvas, numberOfRows: list.rowCount))
            }
            return found + view.subviews.flatMap(walk)
        }
        return NSApp.windows.compactMap(\.contentView).flatMap(walk)
    }
}

extension Smoke {
    /// The Files pane's list on the canvas, used as a user uses it: a double click opens a folder and
    /// ⌘↑ goes back up; typing a name's first letter goes to it; its menu is the pane's; Rename types over the row and
    /// renames the file; a drag carries each row selected.
    static func canvasFiles(_ shown: ShownList, _ workspace: Workspace, _ folder: String, _ check: (String, Bool, String) -> Void) async {
        guard let canvas = shown.view as? CanvasView, let list = canvas.root as? ListElement, let window = canvas.window,
              let pane = workspace.activeSession else { return check("the canvas Files list: on screen", false, "") }
        func index(_ name: String) -> Int? { (0..<list.rowCount).first { list.typeSelectLabel($0) == name } }
        func point(_ row: Int) -> CGPoint { canvas.convert(CGPoint(x: list.rect(ofRow: row).midX, y: list.rect(ofRow: row).midY), to: nil) }
        func click(_ name: String, count: Int = 1) {
            guard let row = index(name) else { return }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point(row), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                     context: nil, eventNumber: 0, clickCount: count, pressure: 1) else { continue }
                if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
            }
        }
        func press(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
            canvas.keyDown(with: event)
        }
        window.makeFirstResponder(canvas)
        click("tree")
        click("tree", count: 2)
        let opened = await wait { pane.filesPath.hasSuffix("/tree") }
        _ = await wait { list.rowCount != shown.numberOfRows || pane.filesPath.hasSuffix("/tree") }
        press(String(UnicodeScalar(NSUpArrowFunctionKey)!), code: 126, flags: .command)
        let back = await wait { pane.filesPath == folder && index("hello.txt") != nil }
        press("h", code: 4)
        let typed = await wait { list.selection == index("hello.txt").map { IndexSet(integer: $0) } }
        // The tip across the row: the name, and over the modified column the date in full (its year).
        var tips = Set<String>()
        if let row = index("hello.txt") {
            let rect = list.rect(ofRow: row)
            for x in stride(from: rect.minX + 30, to: rect.maxX - 16, by: 8) {
                list.hover(at: CGPoint(x: x, y: rect.midY))
                if let tip = canvas.toolTip { tips.insert(tip) }
            }
            list.hover(at: nil)
        }
        let year = String(Calendar.current.component(.year, from: Date()))
        let readable = canvas.accessibilityChildren()?.compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() } ?? []
        // Below the rows: the folder's own menu, as the table's empty part had.
        var emptyMenu: [String] = []
        if let below = NSEvent.mouseEvent(with: .rightMouseDown, location: canvas.convert(CGPoint(x: 60, y: canvas.bounds.maxY - 8), to: nil), modifierFlags: [],
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
           let menu = canvas.menu(for: below) {
            menu.update()
            emptyMenu = menu.items.map(\.title).filter { !$0.isEmpty }
            NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu)
        }
        let tipped = tips.contains("hello.txt") && tips.contains { $0.contains(year) } && canvas.toolTip == nil
        let carried = list.dragItems?(IndexSet(0..<list.rowCount)).count ?? 0
        PaneDrag.starting = []
        var renamed = false, followed = false, menuItems: [String] = []
        if let row = index("hello.txt"), let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point(row), modifierFlags: [], timestamp: 0,
                                                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
           let menu = canvas.menu(for: event) {
            menu.update()
            menuItems = menu.items.map(\.title)
            if let rename = menu.items.firstIndex(where: { $0.title == "Rename" }) {
                menu.performActionForItem(at: rename)
                if await wait(until: { canvas.isEditing }), let field = canvas.subviews.compactMap({ $0 as? NSTextField }).first {
                    // The field follows a scroll, as the table's did: the list pulled a little, it moves with its row.
                    let (fieldBefore, offsetBefore) = (field.frame.minY, list.offset)
                    func pull(_ dy: Int32) {
                        guard let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) else { return }
                        wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                        wheel.setIntegerValueField(.scrollWheelEventScrollPhase, value: 2)
                        if let event = NSEvent(cgEvent: wheel) { _ = list.scroll(at: CGPoint(x: list.frame.midX, y: list.frame.midY), event: event) }
                    }
                    pull(-12)
                    followed = list.offset != offsetBefore && abs((fieldBefore - field.frame.minY) - (list.offset - offsetBefore)) < 0.5
                    pull(12) // back where it was
                    field.stringValue = "hello-renamed.txt"
                    canvas.endEditing(commit: true)
                    renamed = await wait { FileManager.default.fileExists(atPath: folder + "/hello-renamed.txt") && index("hello-renamed.txt") != nil }
                }
            }
            NotificationCenter.default.post(name: NSMenu.didEndTrackingNotification, object: menu) // closed: its row's outline goes
        }
        check("the canvas Files list: a double click opens a folder and ⌘↑ goes back up; a letter goes to its name; the menu is the pane's; Rename renames over the row; a drag carries the rows; the tip is the name, or the date in full over its column; VoiceOver reads the rows; the empty part has the folder's menu",
              opened && back && typed && renamed && followed && tipped && readable.contains("hello.txt") && !emptyMenu.isEmpty && !emptyMenu.contains("Rename") && carried == shown.numberOfRows && menuItems.contains("Rename"),
              "opened \(opened), back \(back), typed \(typed), tips \(tips.sorted()), read \(readable.prefix(4)), below \(emptyMenu.prefix(4)), renamed \(renamed), followed \(followed), carried \(carried) of \(shown.numberOfRows), menu \(menuItems.prefix(6))")
    }
}

/// A drop as the system makes it. A real drag follows the pointer, which a test run cannot move: so the window is
/// moved to put the point under the pointer, a dragging session is begun there, and the button is "let go" by a posted
/// event. The pasteboard is as SwiftUI writes a `Transferable`: a file promise, with the value's data beside it.
@MainActor
final class SystemDrop: NSObject, NSDraggingSource, @preconcurrency NSFilePromiseProviderDelegate {
    private final class Promise: NSFilePromiseProvider {
        var data = Data()
        override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] { super.writableTypes(for: pasteboard) + [Dragged.pasteboardType] }
        override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
            type == Dragged.pasteboardType ? data : super.pasteboardPropertyList(forType: type)
        }
    }

    private var ended: NSDragOperation?

    func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_: NSDraggingSession, endedAt _: NSPoint, operation: NSDragOperation) { ended = operation }
    func filePromiseProvider(_: NSFilePromiseProvider, fileNameForType _: String) -> String { "dragged" }
    func filePromiseProvider(_: NSFilePromiseProvider, writePromiseTo _: URL, completionHandler: @escaping ((any Error)?) -> Void) { completionHandler(nil) }

    static func send(_ drag: Dragged, at point: NSPoint, in window: NSWindow) async -> Bool {
        guard let data = try? JSONEncoder().encode(drag) else { return false }
        return await send(at: point, in: window) { source in
            let item = Promise(fileType: Dragged.pasteboardType.rawValue, delegate: source)
            item.data = data
            return [item]
        }
    }

    /// Files dropped as Finder drops them: their URLs.
    static func send(files: [URL], at point: NSPoint, in window: NSWindow) async -> Bool {
        await send(at: point, in: window) { _ in files.map { $0 as NSURL } }
    }

    /// True when a view took the drop. Tried again when the pointer was moved off meanwhile.
    static func send(at point: NSPoint, in window: NSWindow, items: (SystemDrop) -> [any NSPasteboardWriting]) async -> Bool {
        guard let view = window.contentView else { return false }
        func mouse(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)
        }
        let level = window.level
        defer { window.level = level }
        window.level = .floating
        for _ in 0..<3 {
            let pointer = NSEvent.mouseLocation
            window.setFrameOrigin(NSPoint(x: pointer.x - point.x, y: pointer.y - point.y))
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(300))
            let source = SystemDrop()
            let dragged = items(source).map { item in
                let dragged = NSDraggingItem(pasteboardWriter: item)
                dragged.setDraggingFrame(NSRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16), contents: NSImage(size: NSSize(width: 16, height: 16)))
                return dragged
            }
            guard let down = mouse(.leftMouseDragged), let up = mouse(.leftMouseUp) else { return false }
            view.beginDraggingSession(with: dragged, event: down, source: source)
            try? await Task.sleep(for: .milliseconds(300))
            NSApp.postEvent(up, atStart: false)
            for _ in 0..<40 where source.ended == nil { try? await Task.sleep(for: .milliseconds(50)) }
            if source.ended?.isEmpty == false { return true }
        }
        return false
    }
}
#endif
