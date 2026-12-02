// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Foundation
import SoltzCore
import SoltzHostsUI
import SoltzModel
import SwiftUI

// Test harness: compiled only into SoltzTest.app (SOLTZ_HARNESS, scripts/bundle-app.sh). See Harness.swift.
#if SOLTZ_HARNESS

/// `--snapshot <dir>`: renders each screen of the real window to `<dir>/<screen>.png` from a temp data directory with
/// sample data (local shells stand in for remote panes), then exits.
/// The window is made key for each capture, so they show the active state.
@MainActor
enum Snapshot {
    static let requested = CommandLine.arguments.contains("--snapshot")
    static let output: URL = {
        let args = CommandLine.arguments
        let dir = args.firstIndex(of: "--snapshot").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "snapshots"
        return URL(filePath: dir, relativeTo: URL(filePath: FileManager.default.currentDirectoryPath))
    }()
    /// Removed when it exits.
    static let dataDir = FileManager.default.temporaryDirectory.appending(path: "soltz-snapshot-\(UUID().uuidString)")

    nonisolated static func startWatchdog() {
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 150) // the captures, and the half minute the window server is measured for
            print("[FAIL] watchdog: snapshot run did not finish within 150 s")
            exit(1)
        }
    }

    static func run(_ workspace: Workspace) async -> Never {
        setenv("SHELL", "/bin/sh", 1)
        let fm = FileManager.default
        try? fm.createDirectory(at: output, withIntermediateDirectories: true)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.attachedSheet == nil && $0.identifier?.rawValue == "main" }) else {
            print("[FAIL] no window to render")
            exit(1)
        }
        window.setContentSize(Theme.window)
        // The stand-in draws once before the first capture needs it.
        behind.setFrame(window.frame, display: true)
        behind.order(.below, relativeTo: window.windowNumber)
        try? await Task.sleep(for: .milliseconds(500))
        behind.orderOut(nil)

        func host(_ name: String, _ address: String) -> Connection? {
            try? Connection(json: ["id": .string(UUID().uuidString.lowercased()), "name": .string(name), "host": .string(address),
                                   "port": 22, "username": "deploy", "tags": [], "created_at": "", "updated_at": "", "clocks": [:]])
        }
        let hosts = [host("prod-web-01", "10.0.4.11"), host("prod-db-01", "10.0.4.20"), host("nas", "nas.local")].compactMap { $0 }
        await workspace.perform("seed") {
            for host in hosts { try await workspace.save(host, HostSecrets()) }
            for host in hosts.reversed() { try await workspace.markUsed(host.id) } // the mockup's order: last used first
        }
        let web = hosts[0].id
        await workspace.perform("seed") { try await workspace.newGroup("Production", with: hosts[0]) }
        if let group = workspace.folders.first(where: { $0.name == "Production" }) {
            await workspace.perform("seed") { try await workspace.move(hosts[1], toGroup: group.id) }
        }

        // SOLTZ_SCROLL=1: no captures, only how each kind of pane keeps up with a scroll (`scrolls`), in half a minute.
        if ProcessInfo.processInfo.environment["SOLTZ_SCROLL"] != nil {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await scrolls(workspace, window)
            exit(0)
        }
        // 1. Home, light and dark.
        NSApp.appearance = NSAppearance(named: .aqua)
        await save("home-light", window)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await save("home-dark", window)
        // Settings' Blur at its most, then Transparency most of the way to solid: the stand-in's shapes go, then its colour.
        UserDefaults.standard.set(1.0, forKey: SettingsKey.blur)
        await save("home-blur", window)
        UserDefaults.standard.set(0.5, forKey: SettingsKey.blur) // a layer and a half
        await save("home-blur-half", window)
        UserDefaults.standard.removeObject(forKey: SettingsKey.blur)
        UserDefaults.standard.set(0.3, forKey: SettingsKey.transparency)
        await save("home-solid", window)
        NSApp.appearance = NSAppearance(named: .aqua)
        await save("home-solid-light", window)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        UserDefaults.standard.removeObject(forKey: SettingsKey.transparency)
        // An update on offer in Home's footer.
        let feed = dataDir.appending(path: "latest.json")
        try? Data(#"{"tag_name":"v0.2.0","html_url":"https://github.com/soltz/soltz/releases/tag/v0.2.0"}"#.utf8).write(to: feed)
        await workspace.updates.check(repo: "soltz/soltz", feed: feed, current: "0.1.0")
        await save("home-update", window)
        await workspace.updates.check(repo: "soltz/soltz", feed: feed, current: "0.2.0")
        // A host dragged over the group, and the chip that follows the pointer (a drag itself cannot be staged).
        workspace.dropTarget = workspace.folders.first { $0.name == "Production" }?.id
        await save("home-drop", window)
        workspace.dropTarget = nil
        let chip = ImageRenderer(content: DragChip(title: "prod-web-01", systemImage: "server.rack").environment(\.colorScheme, .dark))
        chip.scale = 2
        if let image = chip.cgImage { write("drag-chip", image) }

        // 2. New host, with a bastion to jump through.
        if let bastion = host("bastion", "bastion.example.net") {
            await workspace.perform("seed") { try await workspace.save(bastion, HostSecrets()) }
            var form = NewHostForm()
            (form.host, form.user) = ("10.0.4.11", "deploy")
            await film("new-host-opening", window) { workspace.newHost = form }
            await save("new-host", window, wait: 1.2)
            await film("new-host-closing", window) { workspace.newHost = nil }
            try? await Task.sleep(for: .milliseconds(600))
            workspace.editing = workspace.connections.first { $0.id == web } ?? hosts[0]
            await save("host-editor", window, wait: 1.2)
            workspace.editing = nil
            try? await Task.sleep(for: .milliseconds(600))
            // Both cards with the switch on Key: the same rows, a new host's file to choose, a stored one to replace.
            form.useKey = true
            workspace.newHost = form
            await save("new-host-key", window, wait: 1.2)
            workspace.newHost = nil
            try? await Task.sleep(for: .milliseconds(600))
            // A host with a key of its own (made here by the core, never a real one): Edit names it.
            var keyHost = workspace.connections.first { $0.id == web } ?? hosts[0] // as filed in its group
            keyHost.authType = .key
            if let made = try? await workspace.core.generateSshKeypair(
                optionsJson: #"{"keyType":"ed25519","curve":null,"bits":null,"passphrase":null,"cipher":null,"rounds":null}"#),
               let key = (try? JSONDecoder().decode([String: String].self, from: Data(made.utf8)))?["private_key"] {
                await workspace.perform("seed") { try await workspace.save(keyHost, HostSecrets(privateKey: key)) }
            }
            workspace.editing = workspace.connections.first { $0.id == keyHost.id } ?? keyHost
            await save("host-editor-key", window, wait: 1.2)
            workspace.editing = nil
            try? await Task.sleep(for: .milliseconds(600))
            workspace.naming = GroupNaming(host: hosts[2])
            await save("new-group", window, wait: 1.2)
            NSApp.appearance = NSAppearance(named: .aqua)
            await save("new-group-light", window)
            NSApp.appearance = NSAppearance(named: .darkAqua)
            workspace.naming = nil
            try? await Task.sleep(for: .milliseconds(600))
            workspace.showingSettings = true
            await save("settings", window, wait: 1.2)
            // With agents let in: the card at its tallest.
            UserDefaults.standard.set(true, forKey: SettingsKey.agents)
            await save("settings-agents", window)
            UserDefaults.standard.set(false, forKey: SettingsKey.agents)
            workspace.showingSettings = false
            await workspace.perform("seed") { try await workspace.delete(bastion) }
            try? await Task.sleep(for: .milliseconds(600))
        }

        // 3. The workspace: two panes stacked on the left, one tall on the right, a second tab; local shells stand in.
        var stands: [TerminalSession] = []
        func stand(_ title: String, _ cwd: String, _ text: String, _ placement: Placement) async {
            workspace.newLocalTerminal(placement)
            guard let session = workspace.activeSession else { return }
            stands.append(session)
            session.hostID = web
            session.titled(title)
            session.sink.event(name: "ssh-cwd", payloadJson: "\"\(cwd)\"")
            _ = await wait { session.isAttached }
            session.send(Data("PS1=''; clear; printf '\(text)'\n".utf8))
        }
        let logText = "deploy@prod-web-01 $ tail -f error.log\\n10:43:40 ERROR connect() failed while connecting to upstream\\n10:43:44 [info] upstream app-2:3000 healthy\\n"
        await stand("Logs", "/var/log/nginx", logText, .tab)
        let logs = stands.first
        await stand("◐ Rebuild the app image", "~/app", "deploy@prod-web-01 $ docker ps\\napp-1   Up 3 days\\nredis   Up 41 days\\n", .right)
        if let logs { workspace.activatePane(of: logs.id) }
        await stand("◐ Tune the upstream timeouts", "~", "deploy@prod-web-01 $ uptime\\n10:44 up 41 days, load average: 0.42\\n⏺ \\033[2mRead nginx.conf, 2 files · 15s\\033[0m\\n\\033[90m# proxy_read_timeout 60s -> 90s\\033[0m\\n5h ▱▱▱▱▱▱▱▱▱▱ 1%% 7d ▰▰▰▱▱▱▱▱▱▱ 26%%\\n", .below)
        let first = workspace.layout.activeSplitTabId
        await stand("✳ Review the deploy script", "~", "deploy@prod-web-01 $ \\n", .tab)
        // Which agent each is: its glyph is its mark. The first is left unknown, and keeps the sparkle.
        for (session, program) in zip(stands.dropFirst(2), ["claude", "codex"]) { session.program = program }
        if let first { workspace.layout.renameSplitTab(first, "deploy") }
        if stands.count > 1 { stands[1].sink.output(data: Data([7])) } // its agent asks, in a pane without the keys
        // The active pane reads as a connected persistent session in the bottom bar.
        if let logs {
            logs.args = ["sessionId": "snapshot-logs", "connectionId": .string(web), "persist": true]
            logs.sink.event(name: "ssh-mux-mode", payloadJson: #"{"control":true,"tmux":true}"#)
            workspace.show(nil)
            workspace.show(web)
            if let first { workspace.activate(first) }
            workspace.activatePane(of: logs.id)
        }
        // Under the host, a session another device has open on it.
        workspace.live[web] = [LiveSession(sessionId: "soltz-elsewhere", clients: 1, created: UInt64(Date.now.timeIntervalSince1970) - 7200,
                                           cwd: "/srv/releases")]
        // What a pane's agent did is a click from its header: the files it changed, the page its program serves.
        if stands.count > 2 {
            let app = Project(host: web, root: "/home/deploy/app")
            (app.branch, app.changed, app.added, app.removed, app.isRepository) = ("main", 12, 2154, 251, true)
            workspace.projects[app.id] = app
            try? await Task.sleep(for: .milliseconds(800)) // what was asked of the pane as it got the keys has answered
            (stands[2].projectAsked, stands[2].project, stands[2].ports) = (.now, app.root, [3000])
        }
        await save("workspace", window, wait: 1.5)
        // What an agent's mark at work costs the window server, beside the same window standing still: twice each.
        if stands.count > 3 {
            var shares: [String] = []
            for _ in 0..<2 {
                for (name, glyph) in [("a mark at work", "◐"), ("still", "✳")] {
                    stands[3].titled("\(glyph) Review the deploy script")
                    try? await Task.sleep(for: .seconds(1))
                    if let share = await windowServer(over: 4) { shares.append("\(name) \(share)") }
                }
            }
            print("[INFO] window server, % of a core: \(shares.joined(separator: ", "))")
        }
        // A host closed over the session that has the keys: the pill is on the host, not on the first row.
        UserDefaults.standard.set(web, forKey: "homeCollapsedGroups")
        await save("host-closed", window)
        UserDefaults.standard.removeObject(forKey: "homeCollapsedGroups")
        try? await Task.sleep(for: .milliseconds(400))
        // A session's row while it is named.
        workspace.renaming = logs?.id
        await save("session-renaming", window)
        workspace.renaming = nil
        // The same in light: the terminals' palette and the cards follow the app's appearance together.
        NSApp.appearance = NSAppearance(named: .aqua)
        await save("workspace-light", window)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // Selected text: the system's selection colour, the text still in its own.
        logs?.terminal.selectAll()
        await save("selection", window)
        // Find in its history (⌘F): the bar over the pane's corner, the newest of two matches selected.
        if let logs {
            workspace.showFind()
            workspace.find("upstream", in: logs)
            await save("find", window)
            print("[INFO] find: \(logs.find.map { "\($0.place.current ?? 0) of \($0.place.total)" } ?? "not open")")
            workspace.endFind(logs)
        }
        // A click in that pane drops the selection again (sent in-process, as `stageFileDrag` does).
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: 300, y: window.frame.height - 200), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map(window.sendEvent)
        }
        workspace.dropTarget = workspace.tabs.last.map { Workspace.key($0.id) }
        await save("tab-drop", window)
        workspace.dropTarget = nil
        // The two host-key questions, staged on a stand-in session: a host seen for the first time, then a changed key.
        if let logs {
            let fingerprint = "SHA256:nThbg6kXUpJWGl7E1IGOCspRomTxdCARLviKw6E5SY8"
            for (name, stored) in [("host-key-first", [HostKeyConflict.Stored]()),
                                   ("host-key-changed", [.init(fingerprint: "SHA256:jAyTmXIo9Ew0jUu3GJbGyXqQIrQyGgZBbNdQ4SoYZ7c")])] {
                logs.conflict = HostKeyConflict(sessionId: "snapshot", host: "10.0.4.11", port: 22, newFingerprint: fingerprint, storedEntries: stored)
                await save(name, window, wait: 1.2)
                // The window server gives an app no picture of a system alert, so what it says is read from it instead.
                if let alert = window.attachedSheet, let content = alert.contentView {
                    func all<V: NSView>(_ type: V.Type, in view: NSView) -> [V] { (view as? V).map { [$0] } ?? view.subviews.flatMap { all(type, in: $0) } }
                    let texts = all(NSTextField.self, in: content).map(\.stringValue).filter { !$0.isEmpty }
                    let buttons = all(NSButton.self, in: content)
                    print("[INFO] \(name): alert says \(texts)")
                    print("[INFO] \(name): buttons \(buttons.map(\.title)), Return presses \(buttons.filter { $0.keyEquivalent == "\r" }.map(\.title))")
                } else { print("[FAIL] \(name): the alert is not shown") }
                logs.conflict = nil
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
        // A saved host's login prompt: its address is shown, not editable.
        workspace.connectForm = ConnectForm(hosts[2])
        await save("login", window, wait: 1.2)
        workspace.connectForm = nil
        try? await Task.sleep(for: .milliseconds(600))
        // How the main thread keeps up with the app's motion, with the terminals quiet and then with one printing.
        for printing in [false, true] {
            if printing { logs?.send(Data("while :; do date; sleep 0.02; done\n".utf8)) }
            let note = printing ? " while a terminal prints" : ""
            await pace("a pane maximizing\(note)") { workspace.toggleMaximize() }
            await pace("a pane restored\(note)") { workspace.toggleMaximize() }
            await pace("another tab\(note)") { workspace.selectTab(offset: 1) }
            await pace("the tab before\(note)") { workspace.selectTab(offset: -1) }
            await pace("a card opening\(note)") { workspace.newHost = NewHostForm() }
            await pace("a card closing\(note)") { workspace.newHost = nil }
            if printing { logs?.send(Data("\u{3}clear; printf '\(logText)'\n".utf8)) } // as it stood, for the films after
        }
        await film("pane-maximizing", window) { workspace.toggleMaximize() }
        await film("sidebar-hiding", window) { workspace.setSidebar(hidden: true) }
        await save("sidebar-hidden", window)
        workspace.setSidebar(hidden: false)
        workspace.toggleMaximize()
        // A floating pane: it leaves the split for a card over the panel's corner; minimized, a capsule there.
        if let pane = workspace.activeSession {
            try? await Task.sleep(for: .milliseconds(400))
            await film("pane-floating", window) { workspace.float(pane.id) }
            await save("floating", window)
            await film("float-minimizing", window) { workspace.setMinimized(pane.id, true) }
            await save("floating-minimized", window)
            workspace.restore(pane.id)
            try? await Task.sleep(for: .milliseconds(400))
        }

        // 4. A files tab: a host's files in a pane. A local session on a temp folder shaped like the mockup's stands
        // in for the host's.
        let root = dataDir.appending(path: "files")
        let www = root.appending(path: "var/www")
        for dir in ["releases", "shared"] { try? fm.createDirectory(at: www.appending(path: dir), withIntermediateDirectories: true) }
        sparse(www.appending(path: "db-dump-1123.sql.gz"), gigabytes: 2.6)
        try? Data(repeating: 46, count: 148_000).write(to: www.appending(path: "deploy.log"))
        workspace.newLocalTerminal()
        let filesTab = workspace.layout.activeSplitTabId
        if let pane = workspace.activeSession, await wait(until: { pane.isAttached }) {
            stands.append(pane)
            pane.hostID = web
            pane.filesPath = www.path(percentEncoded: false)
            pane.showsFiles = true
        }
        if let first, let filesTab {
            workspace.activate(first)
            try? await Task.sleep(for: .milliseconds(500))
            await film("tab-to-files", window) { workspace.activate(filesTab) }
        }
        // A copy under way, for the Transfers card (cancelled once captured; the temp folder goes at exit).
        let incoming = root.appending(path: "incoming")
        try? fm.createDirectory(at: incoming, withIntermediateDirectories: true)
        if let dump = try? await workspace.localFiles.list(www.path(percentEncoded: false)).first(where: { $0.name.hasPrefix("db-dump") }) {
            workspace.transfers.enqueue([dump], from: workspace.localFiles, to: workspace.localFiles, into: incoming.path(percentEncoded: false))
        }
        await save("files", window, wait: 1.5)
        NSApp.appearance = NSAppearance(named: .aqua)
        await save("files-light", window)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        workspace.transfers.cancelAll()
        stageFileDrag(window)
        try? await Task.sleep(for: .milliseconds(300))

        // 5. A sidebar row dragged onto a pane: the half its pane would take is lit, and it opens there (This Mac's
        // here, beside prod-web-01's).
        if let first {
            workspace.activate(first)
            let under = workspace.activeSession?.id ?? ""
            (workspace.dropTarget, workspace.dropSide) = (Workspace.panel + under, .right)
            await save("pane-drop", window)
            workspace.dropTarget = nil
            await film("drop-to-pane", window) { workspace.openPane(for: Dragged(kind: .host, id: Workspace.thisMac), beside: under, .right) }
            if let guest = workspace.activeSession, await wait(until: { guest.isAttached }) {
                guest.send(Data("PS1=''; clear; printf 'me@this-mac ~ $ uname\\nDarwin\\n'\n".utf8))
            }
            await save("tabs-of-hosts", window)
        }

        // 6. Many panes: columns of a width, and no more than have room (the fourth opens a tab of its own).
        workspace.newLocalTerminal()
        for _ in 0..<3 { workspace.newLocalTerminal(.right) }
        if let last = workspace.tabs.dropLast().last { workspace.activate(last.id) }
        await save("panes-many", window, wait: 1.5)

        // 6b. Web panes: a page as a dev server shows one (written here: a capture touches no network), and beside it
        // one still blank, which is glass until an address is typed.
        let page = workspace.newWebPane().web
        page?.view.loadHTMLString("""
            <html><head><title>Lakuna CMS</title><style>body{font:15px -apple-system;margin:40px;color:#222;background:#fafafa}
            h1{font-size:28px}code{background:#eee;padding:2px 6px;border-radius:4px}</style></head>
            <body><h1>Lakuna CMS</h1><p>Development server on <code>localhost:3000</code>.</p>
            <p>Edit <code>src/pages/index.tsx</code> and save to reload.</p></body></html>
            """, baseURL: URL(string: "http://localhost:3000/"))
        workspace.newWebPane(.right)
        await save("web", window, wait: 1.5)

        // 6c. A code editor on a folder in git (made here, in the run's temporary folder): the tree with what changed
        // marked, a Swift file changed since its commit open, then its diff against that commit.
        let repo = dataDir.appending(path: "lakuna-cms")
        try? fm.createDirectory(at: repo.appending(path: "Sources"), withIntermediateDirectories: true)
        let pages = repo.appending(path: "Sources/Pages.swift")
        try? """
            import Foundation

            /// The pages of the site, read from its API.
            struct Pages {
                let base: URL

                func all() async throws -> [Page] {
                    try await fetch(base.appending(path: "pages"))
                }
            }

            """.write(to: pages, atomically: true, encoding: .utf8)
        try? """
            # Lakuna CMS

            The site's content, edited on the server: pages are read from the API once, kept until the site says they changed, and shown **newest first**. A line as long as this one wraps at the pane's edge, in the file and in its preview.

            ## Tasks

            - [x] Read the pages from `base`
            - [ ] Keep them in a [cache](Sources/PageCache.swift)
              1. until the site says they changed

            > Nothing is written to the server from here.

            ```swift
            let pages = try await Pages(base: site, cache: PageCache()).all()
            ```

            | Path | Method | Returns |
            |------|--------|---------|
            | `/pages` | GET | every page |
            | `/pages/:id` | GET | ~~a draft~~ one page |

            """.write(to: repo.appending(path: "README.md"), atomically: true, encoding: .utf8)
        try? "{\n  \"name\": \"lakuna-cms\",\n  \"private\": true\n}\n".write(to: repo.appending(path: "package.json"), atomically: true, encoding: .utf8)
        let git = repo.path(percentEncoded: false)
        _ = await GitRunner.local.run(["init", "-q"], git)
        _ = await GitRunner.local.run(["add", "."], git)
        _ = await GitRunner.local.run(["-c", "user.name=Soltz", "-c", "user.email=snapshot@soltz.invalid", "commit", "-qm", "First"], git)
        try? """
            import Foundation

            /// The pages of the site, read from its API, newest first.
            struct Pages {
                let base: URL
                let cache: PageCache

                func all() async throws -> [Page] {
                    if let kept = cache.pages { return kept }
                    let pages = try await fetch(base.appending(path: "pages"))
                    return pages.sorted { $0.updated > $1.updated }
                }
            }

            """.write(to: pages, atomically: true, encoding: .utf8)
        try? "/// Pages read once, kept until the site says they changed.\nfinal class PageCache {\n    var pages: [Page]?\n}\n"
            .write(to: repo.appending(path: "Sources/PageCache.swift"), atomically: true, encoding: .utf8)
        // The agent that asks is over the hosts, with what it said: the sidebar's Needs You.
        if let asking = workspace.sessions.values.first(where: { $0.agent == .asking }) { workspace.tell(of: asking, "Deploy to production? [y/N]") }
        workspace.newEditorPane(from: nil, in: git)
        if let editor = workspace.activeSession?.editor, await wait(until: { editor.changes != nil && !editor.listed.isEmpty }),
           let sources = editor.rows.first(where: { $0.entry.name == "Sources" })?.entry {
            editor.toggle(sources)
            if await wait(until: { editor.rows.contains { $0.entry.name == "Pages.swift" } }),
               let file = editor.rows.first(where: { $0.entry.name == "Pages.swift" })?.entry {
                editor.open(file)
                _ = await wait { editor.current != nil }
            }
            await save("editor", window, wait: 1.5)
            // Every changed file side by side, the old text and the new, the changed words marked.
            editor.showChanges(true)
            _ = await wait { editor.diffs.count == editor.changes?.count }
            await save("editor-changes", window, wait: 0.8)
            // A comment on a line of the new text, for the agent that wrote it; the sidebar has the editor under its
            // project by now, with its branch and how many files changed.
            if let changed = editor.changes?.keys.first(where: { $0.hasSuffix("Pages.swift") }) {
                editor.comment(on: changed, line: 9)
                editor.comments[0].text = "Sort before caching, so the kept pages are in order too."
                await save("editor-comment", window, wait: 0.8)
                editor.comments = []
            }
            // A Markdown file in a tab of its own, its long line wrapped, then as it reads.
            if let readme = editor.rows.first(where: { $0.entry.name == "README.md" })?.entry {
                editor.open(readme, keep: true)
                _ = await wait { editor.current == readme.path }
                await save("editor-markdown", window, wait: 1.2)
                editor.open[readme.path]?.previewed = true
                await save("editor-preview", window, wait: 0.8)
                // Two files in sight: the code beside the page that tells of it.
                if let code = editor.changes?.keys.first(where: { $0.hasSuffix("Pages.swift") }) {
                    editor.open(code, beside: true)
                    _ = await wait { editor.current == code }
                    await save("editor-split", window, wait: 1.2)
                    // ⌘D three times on a word: each place it is, a cursor to type at.
                    if let view = editor.open[code]?.view {
                        var ranges = [(view.textStorage.string as NSString).range(of: "pages")]
                        for _ in 0..<2 { ranges = EditorPage.selectingNext(in: view.textStorage.string as NSString, ranges) }
                        view.selectionManager.setSelectedRanges(ranges)
                        view.needsDisplay = true
                    }
                    // The quick open over the bar: the files named so. And a new text's tab.
                    editor.newFile()
                    editor.show(code)
                    editor.beginSearch()
                    _ = await wait(1) { false }
                    editor.look(for: "page")
                    await save("editor-search", window, wait: 1.0)
                    editor.endSearch()
                    // The Find view: each file's lines that have the text, with the lines round them.
                    editor.beginFind()
                    editor.find("pages")
                    _ = await wait { !editor.finding.hits.isEmpty }
                    editor.stepFind(1)
                    await save("editor-find", window, wait: 1.0)
                    editor.endFind()
                }
            }
        }
        // One language inside another: a Vue file's template, its TypeScript and its SCSS, each coloured as itself.
        let storefront = dataDir.appending(path: "storefront")
        try? FileManager.default.createDirectory(at: storefront, withIntermediateDirectories: true)
        try? """
            <template>
              <button :class="{ active: count > 0 }" @click="count++">Clicked {{ count }} times</button>
            </template>

            <script setup lang="ts">
            import { ref } from 'vue'
            const count = ref<number>(0)
            function reset(): void { count.value = 0 }
            </script>

            <style scoped lang="scss">
            $accent: #e5c07b;
            button { color: $accent; &.active { font-weight: 600; } }
            </style>

            """.write(to: storefront.appending(path: "Counter.vue"), atomically: true, encoding: .utf8)
        workspace.newEditorPane(from: nil, in: storefront.path(percentEncoded: false))
        if let editor = workspace.activeSession?.editor, await wait(until: { editor.rows.contains { $0.entry.name == "Counter.vue" } }),
           let file = editor.rows.first(where: { $0.entry.name == "Counter.vue" })?.entry {
            editor.open(file)
            _ = await wait { editor.current != nil }
            await save("editor-web", window, wait: 1.5)
        }

        // 7. More tabs than fit: shells called by their folders, titles shortened, the strip fading where it scrolls.
        for folder in ["cms-lakuna", "frontend-lakuna-new", "api-lakuna", "infrastructure", "design-tokens", "docs", "mobile", "billing-service"] {
            workspace.newLocalTerminal()
            workspace.activeSession?.titled("me@this-mac:~/Documents/Development/\(folder)")
        }
        workspace.activeSession?.titled("◐ Editable session titles and MCP")
        await save("tabs-few-fit", window)
        for folder in ["checkout", "search", "notifications", "reports", "auth"] {
            workspace.newLocalTerminal()
            workspace.activeSession?.titled("me@this-mac:~/Documents/Development/\(folder)")
        }
        if let middle = workspace.tabs.dropLast(6).last { workspace.activate(middle.id) }
        await save("tabs-many", window, wait: 1)

        stands.forEach { $0.args = nil } // they close as the local shells they are
        workspace.closeAll()
        try? await Task.sleep(for: .milliseconds(300))
        try? fm.removeItem(at: dataDir)
        print("[INFO] snapshots in \(output.standardizedFileURL.path(percentEncoded: false))")
        exit(0)
    }

    /// Starts a drag of the first two file rows with in-process mouse events (the test run's input block only stops
    /// events from the queue's front door) and saves the chip it is given. The drag carries nothing: `staged`.
    private static func stageFileDrag(_ window: NSWindow) {
        func tables(_ view: NSView) -> [NSTableView] { (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables) }
        guard let table = window.contentView.map(tables)?.first(where: { $0.numberOfRows > 1 }) else {
            return print("[FAIL] file-drag: no file list in the window")
        }
        table.selectRowIndexes([0, 1], byExtendingSelection: false)
        let row = table.rect(ofRow: 0)
        let start = table.convert(CGPoint(x: row.minX + 60, y: row.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, _ dx: CGFloat) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: start.x + dx, y: start.y), modifierFlags: [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        DragImages.staged = true
        defer { DragImages.staged = false }
        // The table's own tracking loop reads the queued events once the mouse is "down": through the window, or
        // straight to the table if a row's own view keeps the click.
        for send in [window.sendEvent, table.mouseDown(with:)] where DragImages.last == nil {
            for dx in stride(from: 6.0, through: 36, by: 6) { mouse(.leftMouseDragged, dx).map { NSApp.postEvent($0, atStart: false) } }
            mouse(.leftMouseUp, 36).map { NSApp.postEvent($0, atStart: false) }
            mouse(.leftMouseDown, 0).map(send)
        }
        guard let image = DragImages.last?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return print("[FAIL] file-drag: no chip; \(DragImages.note.isEmpty ? "no drag began" : DragImages.note); list is \(type(of: table)), "
                + "click lands on \(window.contentView?.hitTest(start).map { String(describing: type(of: $0)) } ?? "nothing")")
        }
        write("file-drag-chip", image)
        print("[INFO] file-drag: \(DragImages.note)")
    }

    /// Captures the window (and its sheet) once SwiftUI has settled, as the window server composites it, active: alone
    /// to `<output>/<name>.png`, and over the busy stand-in to `<output>/<name>-live.png`, which shows how much the
    /// backdrop blurs. An app may capture its own windows without Screen Recording permission.
    private static func save(_ name: String, _ window: NSWindow, wait seconds: Double = 0.8) async {
        try? await Task.sleep(for: .seconds(seconds))
        await focus(window)
        try? await Task.sleep(for: .milliseconds(300))
        capture(name, window, over: nil)
        capture("\(name)-live", window, over: behind)
        describe(name, window)
    }

    /// The window (or its sheet) key, so captures show the active state. Cooperative `activate()` is refused while the
    /// user works in another app; this developer mode insists.
    private static func focus(_ window: NSWindow) async {
        let front = window.attachedSheet ?? window
        // The first activation request may only bring the app forward; the window turns key on a later one.
        for _ in 0..<(cannotFocus ? 1 : 3) where !front.isKeyWindow {
            NSApp.activate(ignoringOtherApps: true)
            front.makeKeyAndOrderFront(nil)
            _ = await wait(cannotFocus ? 0.3 : 3) { front.isKeyWindow }
        }
        guard !front.isKeyWindow else { return }
        // A locked screen never gives it: said once, and not waited for again, so the run still ends in time.
        if !cannotFocus { print("[INFO] the window does not turn key (is the screen locked?); captures show it inactive") }
        cannotFocus = true
    }

    private static var cannotFocus = false

    /// The stand-in for the desktop behind the window: a borderless window of colourful stripes and text, ordered
    /// directly behind it. (A capture of one's own windows cannot include anyone else's.)
    private static let behind: NSWindow = {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = Stripes()
        return window
    }()

    private final class Stripes: NSView {
        override func draw(_: NSRect) {
            // shortcut: fixed colours, for this test pattern only; the app itself uses semantic styles.
            let colours: [NSColor] = [.systemPink, .systemOrange, .systemYellow, .systemGreen, .systemTeal, .systemBlue, .systemPurple]
            for (i, x) in stride(from: -bounds.height, to: bounds.width, by: 70).enumerated() {
                let stripe = NSBezierPath()
                stripe.move(to: NSPoint(x: x, y: 0))
                stripe.line(to: NSPoint(x: x + 70, y: 0))
                stripe.line(to: NSPoint(x: x + 70 + bounds.height, y: bounds.height))
                stripe.line(to: NSPoint(x: x + bounds.height, y: bounds.height))
                colours[i % colours.count].setFill()
                stripe.fill()
            }
            let text = NSAttributedString(string: "Behind the window — Soltz 0123456789", attributes: [
                .font: NSFont.systemFont(ofSize: 34, weight: .heavy), .foregroundColor: NSColor.black])
            for y in stride(from: 20.0, to: bounds.height, by: 90) { text.draw(at: NSPoint(x: 30 + y.truncatingRemainder(dividingBy: 180), y: y)) }
        }
    }

    /// What the window's backdrop and appearance really are, as evidence beside the pictures.
    private static func describe(_ name: String, _ window: NSWindow) {
        func effects(_ view: NSView) -> [String] {
            let own: [String] = if let effect = view as? NSVisualEffectView {
                ["NSVisualEffectView \(effect.blendingMode == .behindWindow ? "behind-window" : "within-window") material \(effect.material.rawValue)"]
            } else if let glass = view as? NSGlassEffectView {
                ["NSGlassEffectView style \(glass.style == .clear ? "clear" : "regular")"]
            } else { [] }
            return own + view.subviews.flatMap(effects)
        }
        // Whether the window server gives the window its own edges and empty glass (a see-through window can let
        // clicks fall through there, and then it cannot be resized or dragged).
        let f = window.frame
        let points = ["left": NSPoint(x: f.minX + 2, y: f.midY), "right": NSPoint(x: f.maxX - 2, y: f.midY), "bottom": NSPoint(x: f.midX, y: f.minY + 2),
                      "top": NSPoint(x: f.midX, y: f.maxY - 2), "inside": NSPoint(x: f.minX + 40, y: f.minY + 40)]
        let hits = points.sorted { $0.key < $1.key }.map { "\($0.key) \(NSWindow.windowNumber(at: $0.value, belowWindowWithWindowNumber: 0) == window.windowNumber)" }
        print("[INFO] \(name): takes clicks at " + hits.joined(separator: ", "))
        print("[INFO] \(name): resizable \(window.styleMask.contains(.resizable)), size \(Int(window.frame.width))x\(Int(window.frame.height)), min \(Int(window.contentMinSize.width))x\(Int(window.contentMinSize.height)), max \(window.contentMaxSize.width)x\(window.contentMaxSize.height)")
        print("[INFO] \(name): window opaque \(window.isOpaque), key \((window.attachedSheet ?? window).isKeyWindow), appearance \(window.appearance?.name.rawValue ?? "inherited") "
            + "(effective \(window.effectiveAppearance.name.rawValue)); " + (window.contentView?.superview.map(effects) ?? []).prefix(3).joined(separator: ", "))
    }

    // shortcut: `CGWindowListCreateImageFromArray` is obsoleted in the macOS 15+ SDK (ScreenCaptureKit replaces it, but
    // needs the permission even for one's own windows), so this developer-only mode looks the C symbol up at run time.
    private static func capture(_ name: String, _ window: NSWindow, over stand: NSWindow?) {
        if let stand {
            stand.setFrame(window.frame, display: true)
            stand.order(.below, relativeTo: window.windowNumber)
        }
        defer { stand?.orderOut(nil) }
        guard let image = shot(window, over: stand) else { return print("[FAIL] \(name): the window server returned no image") }
        write(name, image)
    }

    /// The window, its sheet and the stand-in as the window server composites them now.
    private static func shot(_ window: NSWindow, over stand: NSWindow?) -> CGImage? {
        typealias Capture = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
        // Front to back: the sheet (attached, or still opening), its window, the stand-in.
        // An alert's panel too: it is a sheet of another class.
        var sheets = NSApp.windows.filter { $0.isVisible && $0.className.contains("SheetPresentationWindow") }
        if let alert = window.attachedSheet, !sheets.contains(alert) { sheets.insert(alert, at: 0) }
        let windows = sheets + [window] + (stand.map { [$0] } ?? [])
        let ids = windows.map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
        guard let array = ids.withUnsafeBufferPointer({ CFArrayCreate(nil, UnsafeMutablePointer(mutating: $0.baseAddress), $0.count, nil) })
        else { return nil }
        // kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution
        let image = unsafeBitCast(symbol, to: Capture.self)(.null, array, 1 << 0 | 1 << 3)?.takeRetainedValue()
        return image.flatMap { $0.width > 1 ? $0 : nil }
    }

    /// `<name>.png`: the frames of the window right after `change` (a popup opening or closing), side by side, to see
    /// a transition a still capture cannot show.
    private static func film(_ name: String, _ window: NSWindow, frames: Int = 12, change: () -> Void) async {
        behind.setFrame(window.frame, display: true)
        behind.order(.below, relativeTo: window.windowNumber)
        try? await Task.sleep(for: .milliseconds(300))
        change()
        var shots: [CGImage] = []
        for _ in 0..<frames {
            if let image = shot(window, over: behind) { shots.append(image) }
            try? await Task.sleep(for: .milliseconds(15))
        }
        behind.orderOut(nil)
        guard let first = shots.first else { return print("[FAIL] \(name): no frames") }
        let columns = 4, width = first.width / 3, height = first.height / 3
        let rows = (shots.count + columns - 1) / columns
        guard let context = CGContext(data: nil, width: width * columns, height: height * rows, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(NSColor.systemPurple.cgColor) // a flat colour behind, so glass and grey read apart
        context.fill(CGRect(x: 0, y: 0, width: width * columns, height: height * rows))
        for (i, image) in shots.enumerated() {
            context.draw(image, in: CGRect(x: (i % columns) * width, y: (rows - 1 - i / columns) * height, width: width, height: height))
        }
        if let sheet = context.makeImage() { write(name, sheet) }
    }

    /// The window server's share of a processor over `seconds`, as `top` has it: what this window costs to put on
    /// screen is spent there, not in the app. A mark that faded at the display's rate cost a third of a core for as
    /// long as an agent worked, while the app itself used a fiftieth. Every other window's work is in the number too:
    /// read it beside the same window standing still.
    private static func windowServer(over seconds: Int) async -> Double? {
        await Task.detached {
            let top = Process(), out = Pipe()
            top.executableURL = URL(filePath: "/usr/bin/top")
            top.arguments = ["-l", "2", "-s", "\(seconds)", "-stats", "command,cpu"] // the first sample is since boot
            top.standardOutput = out
            guard (try? top.run()) != nil else { return nil }
            let lines = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
            return lines.last { $0.hasPrefix("WindowServer") }?.split(separator: " ").last.flatMap { Double($0) }
        }.value
    }

    /// How the main thread kept up with a transition: each pass of its run loop in the half second after `change`. A
    /// pass longer than a frame of the display is a frame the motion did not get.
    private static func pace(_ name: String, over milliseconds: Int = 500, change: () -> Void) async {
        let frame = 1000 / Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
        var began = CFAbsoluteTimeGetCurrent(), passes: [Double] = []
        let stages = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, stages, true, 0) { _, stage in
            if stage == .afterWaiting { began = CFAbsoluteTimeGetCurrent() } else { passes.append((CFAbsoluteTimeGetCurrent() - began) * 1000) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        change()
        try? await Task.sleep(for: .milliseconds(milliseconds))
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        // In the order they came, the ones that did any work: a slow start reads apart from frames that are all slow.
        let work = passes.filter { $0 >= 1 }.prefix(24).map { String(Int($0.rounded())) }.joined(separator: " ")
        print("[INFO] pace of \(name): \(passes.count { $0 > frame }) passes over a frame (\(String(format: "%.1f", frame)) ms), "
            + "busy \(Int(passes.reduce(0, +))) of \(milliseconds) ms; in order, ms: \(work)")
    }

    /// What marks a scroll of `scrolling`'s making, and how late each came to the app, in ms.
    private static let mark: Int64 = 0x50_17_2
    private static var late: [Double] = []

    /// A scroll this run made itself, which the run's block on input lets through (`AppDelegate`).
    static func made(_ event: NSEvent) -> Bool {
        guard event.type == .scrollWheel, event.cgEvent?.getIntegerValueField(.eventSourceUserData) == mark else { return false }
        late.append((ProcessInfo.processInfo.systemUptime - event.timestamp) * 1000)
        return true
    }

    /// The CPU this process has used, in ms.
    private static var spent: Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000 + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
    }

    /// How the app keeps up with two fingers scrolling the pane on screen at `across` of the panes' width, and what
    /// it costs: two seconds of a trackpad's events at the display's rate, `step` points each, with their phases, made
    /// on a thread of their own as the system's come whatever the app does. The main thread's passes, how late the
    /// events came, the CPU the app used and the window server's share of a core meanwhile, and the CPU of the two
    /// seconds after: nothing a scroll starts may go on once it is over.
    private static func scrolling(_ name: String, _ window: NSWindow, step: Int32 = -30, across: CGFloat = 0.65, phased: Bool = true) async {
        guard let content = window.contentView else { return }
        let rate = window.screen?.maximumFramesPerSecond ?? 60
        let point = CGPoint(x: Theme.sidebarWidth + (content.bounds.width - Theme.sidebarWidth) * across, y: content.bounds.height / 2)
        let hit = content.superview?.hitTest(point).map { String(describing: type(of: $0)) } ?? "nothing"
        // An event made here is for no window and nowhere in one; the two are told it as the window server tells them.
        typealias Place = @convention(c) (CGEvent, CGPoint) -> Void
        let place = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map { unsafeBitCast($0, to: Place.self) }
        let (number, inWindow, count) = (Int64(window.windowNumber), CGPoint(x: point.x, y: content.bounds.height - point.y), rate * 2)
        // Unseen (the screen locked, the window covered), nothing is drawn and the numbers would be of nothing.
        guard window.occlusionState.contains(.visible) else { return print("[FAIL] scrolling \(name): the window is not on screen") }
        late = []
        let before = spent
        async let server = windowServer(over: 2)
        await pace("scrolling \(name) (over \(hit))", over: 2300) {
            Thread.detachNewThread {
                let began = Date()
                for index in 0..<count {
                    let stamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
                    DispatchQueue.main.async {
                        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: step, wheel2: 0, wheel3: 0) else { return }
                        event.timestamp = stamp
                        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                        if phased { event.setIntegerValueField(.scrollWheelEventScrollPhase, value: index == 0 ? 1 : index == count - 1 ? 4 : 2) }
                        event.setIntegerValueField(.eventSourceUserData, value: mark)
                        if let field = CGEventField(rawValue: 51) { event.setIntegerValueField(field, value: number) }
                        place?(event, inWindow)
                        NSEvent(cgEvent: event).map { NSApp.postEvent($0, atStart: false) }
                    }
                    Thread.sleep(until: began.addingTimeInterval(Double(index + 1) / Double(rate))) // by the clock: a sleep of a frame each is longer
                }
            }
        }
        let used = spent - before
        let share = await server
        let sorted = late.sorted()
        try? await Task.sleep(for: .milliseconds(500)) // what the scroll left to settle has
        let resting = spent
        try? await Task.sleep(for: .seconds(2))
        print("[INFO] scrolling \(name): \(late.count) of \(count) events came, late by \(String(format: "%.1f", sorted.isEmpty ? 0 : sorted[sorted.count / 2])) ms "
            + "at the middle and \(String(format: "%.1f", sorted.last ?? 0)) at the most; \(Int(used)) ms of CPU, the window server at "
            + "\(share.map { String(format: "%.0f", $0) } ?? "?")%; \(Int(spent - resting)) ms of CPU in the 2 s after")
    }

    /// Each kind of pane with more in it than it shows, scrolled.
    private static func scrolls(_ workspace: Workspace, _ window: NSWindow) async {
        let fm = FileManager.default
        let folder = dataDir.appending(path: "scrolled")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        func code(_ note: String) -> String {
            "struct Steps {\n" + (1...3000).map { "    func step\($0)(_ pages: [Page]) -> [Page] { pages.filter { $0.id != \($0) && $0.updated >= .now } } // \($0 % 3 == 0 ? note : "line") \($0)" }
                .joined(separator: "\n") + "\n}\n"
        }
        let steps = folder.appending(path: "Steps.swift")
        try? code("line").write(to: steps, atomically: true, encoding: .utf8)
        try? (1...600).map { "## Part \($0)\n\nThe pages are read **once** and kept until the site says they changed, `newest first`.\n\n- [x] read\n- [ ] keep\n" }
            .joined(separator: "\n").write(to: folder.appending(path: "README.md"), atomically: true, encoding: .utf8)
        for index in 1...400 { try? Data().write(to: folder.appending(path: "file-\(index).txt")) }
        let path = folder.path(percentEncoded: false)
        _ = await GitRunner.local.run(["init", "-q"], path)
        _ = await GitRunner.local.run(["add", "."], path)
        _ = await GitRunner.local.run(["-c", "user.name=Soltz", "-c", "user.email=snapshot@soltz.invalid", "commit", "-qm", "First"], path)
        try? code("changed").write(to: steps, atomically: true, encoding: .utf8) // a line in three, changed
        await focus(window)

        let shell = workspace.newLocalTerminal(.tab)
        _ = await wait { shell.isAttached }
        shell.send(Data("PS1=''; clear; i=0; while [ $i -lt 4000 ]; do i=$((i+1)); printf '\\033[3%dm%05d\\033[0m deploy -> app-%d != healthy => \\033[2mretrying the upstream after its timeout, as the rest of a long line does\\033[0m\\n' $((i%7+1)) $i $i; done\n".utf8))
        try? await Task.sleep(for: .seconds(3))
        let drawn = shell.terminal.framesDrawn
        await scrolling("a terminal", window, step: 30)
        print("[INFO] scrolling a terminal: \(shell.terminal.framesDrawn - drawn) frames drawn")

        workspace.newEditorPane(from: nil, in: path)
        if let editor = workspace.activeSession?.editor, await wait(until: { editor.changes != nil && !editor.listed.isEmpty }),
           let file = editor.rows.first(where: { $0.entry.name == "Steps.swift" })?.entry {
            editor.open(file)
            _ = await wait { editor.current != nil }
            try? await Task.sleep(for: .seconds(2))
            await scrolling("an editor", window, phased: false) // an AppKit scroll view follows a gesture by itself, off the queue
            print("[INFO] scrolling an editor: got to \(Int(editor.open[file.path]?.view?.enclosingScrollView?.documentVisibleRect.minY ?? -1)) points down")
            await scrolling("an editor's tree", window, across: 0.1)
            if let readme = editor.rows.first(where: { $0.entry.name == "README.md" })?.entry {
                editor.open(readme, keep: true)
                _ = await wait { editor.current == readme.path }
                editor.open[readme.path]?.previewed = true
                try? await Task.sleep(for: .seconds(2))
                await scrolling("a Markdown preview", window)
            }
            editor.showChanges(true)
            _ = await wait(8) { editor.diffs.count == editor.changes?.count }
            try? await Task.sleep(for: .seconds(2))
            await scrolling("the Changes view", window)
            editor.showChanges(false)
            editor.beginFind()
            editor.find("pages")
            _ = await wait(8) { !editor.finding.hits.isEmpty }
            try? await Task.sleep(for: .seconds(2))
            await scrolling("the Find view", window)
            editor.endFind()
        }

        let files = workspace.newLocalTerminal(.tab)
        if await wait(until: { files.isAttached }) {
            (files.filesPath, files.showsFiles) = (path, true)
            try? await Task.sleep(for: .seconds(2))
            await scrolling("a files pane", window, phased: false)
        }

        let page = workspace.newWebPane().web
        page?.view.loadHTMLString("<html><body style='font:15px -apple-system'>" + (1...2000).map { "<p>Line \($0) of a long page</p>" }.joined() + "</body></html>", baseURL: nil)
        try? await Task.sleep(for: .seconds(2))
        await scrolling("a web pane", window)
        print("[INFO] scrolling a web pane: got to \((try? await page?.view.evaluateJavaScript("window.scrollY")) ?? "nowhere") points down")
        workspace.closeAll()
        try? await Task.sleep(for: .milliseconds(300))
        try? fm.removeItem(at: dataDir)
    }

    private static func write(_ name: String, _ image: CGImage) {
        let url = output.appending(path: "\(name).png")
        do {
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
            print("[INFO] wrote \(url.standardizedFileURL.path(percentEncoded: false))")
        } catch {
            print("[FAIL] \(name): \(error.localizedDescription)")
        }
    }

    private static func sparse(_ url: URL, gigabytes: Double) {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else { return }
        try? handle.truncate(atOffset: UInt64(gigabytes * 1_073_741_824))
        try? handle.close()
    }

    private static func wait(_ seconds: Double = 4, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
