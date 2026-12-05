// SPDX-License-Identifier: AGPL-3.0-only
import SoltzFilesUI
import SwiftUI

extension Workspace {
    /// Upstream "Open in SFTP" (src/stores/uiStore.ts:360), as a tab: the session's host's files, at the session's
    /// directory, as upstream's terminal file panel follows it (followCwd), else at its home
    /// (`sftp_canonicalize(".")`, SFTPPage.tsx:148). A local session has none: Finder shows This Mac's.
    func showFiles(for session: TerminalSession?) {
        guard let session, session.args != nil else { return }
        duplicate(session, .tab, files: true)
    }

    /// An SSH session's files, made once; This Mac for nil, a local session or one already closed.
    func fileProvider(for sessionID: String?) -> any FileProvider {
        guard let sessionID, let session = sessions[sessionID], let coreID = session.args?["sessionId"]?.string else { return localFiles }
        if let provider = fileProviders[sessionID] { return provider }
        let provider = SftpFileProvider(core: core, sessionID: coreID, name: fileLabel(session))
        fileProviders[sessionID] = provider
        return provider
    }

    /// How the panes and the queue name a session's host: its saved name, else user@host.
    func fileLabel(_ session: TerminalSession) -> String {
        if let hostID = session.hostID, let name = hostNames[hostID], !name.isEmpty { return name }
        if let name = connections.first(where: { $0.id == session.hostID })?.name, !name.isEmpty { return name }
        return "\(session.args?["username"]?.string ?? "")@\(session.args?["host"]?.string ?? "")"
    }

    /// Where a files pane's Download puts what it copies from the host.
    static var downloads: String {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path(percentEncoded: false)
    }
}

extension FilesStyle {
    /// The file panes and the transfers card in the app's type, metrics and motion.
    @MainActor static var soltz: FilesStyle {
        var style = FilesStyle(row: Theme.chromeRegular, detail: Theme.caption, title: Theme.bodyStrong, cardRadius: Theme.paneRadius,
                               gap: Theme.paneGap, fieldHeight: Theme.buttonHeight, fieldRadius: Theme.rowPill / 2 - 4, motion: Theme.motion)
        style.glass = false // the pane's card is `PaneCard`'s
        return style
    }
}

/// A session's pane on its host's files: one pane of upstream's SFTP page (src/components/filetransfer/SFTPPage.tsx),
/// the remote one. This Mac's side is Finder: files dropped from it are copied to the folder shown, Download copies
/// the selection to the Downloads folder, and a file opened is edited on this Mac and saved back. Dragging between
/// two files panes copies from one host to the other. Every copy goes through the app's queue (the transfers card).
struct FilesPane: View {
    let session: TerminalSession
    @Environment(Workspace.self) private var workspace
    @ViewState private var reload = 0

    var body: some View {
        @Bindable var session = session
        let offline = session.ended || !session.isAttached || workspace.sessions[session.id] == nil
        Group {
            // (A session closed a moment ago is no longer the workspace's: its fading pane must not show This Mac's files.)
            if offline {
                // The card a pane is, empty: the pane's state (connecting, disconnected, ended) shows over it.
                VStack(spacing: 0) {
                    offlineHeader
                    Color.clear
                }
                .transition(.opacity)
            } else {
                let host = workspace.fileProvider(for: session.id), queue = workspace.transfers
                FilePaneView(provider: host, path: $session.filesPath, reloadID: reload,
                             transferTitle: { $0 == 1 ? "Download" : "Download \($0) Items" },
                             onTransfer: { queue.enqueue($0, from: host, to: workspace.localFiles, into: Workspace.downloads) },
                             onEdit: { items, app in
                                 for item in items { queue.edit(item, on: host) { FilePaneView.open($0, with: app) } }
                             },
                             onEditor: { workspace.edit($0.map(\.path), from: session) },
                             onReceive: { items, source, folder in
                                 queue.enqueue(items, from: source, to: host, into: folder) { reload += 1 }
                             },
                             cards: .soltz) // its Search and Permissions popups: cards on the canvas
                    // Its header on the canvas has the title and the pane's buttons from here (`FilesHeaderBridge`).
                    .environment(\.filesHeaderParts, FilesHeaderBridge.parts(session, workspace))
                    .transition(.opacity)
            }
        }
        .animation(Theme.motion, value: offline)
    }

    /// The offline card's header: its title and buttons 14 in, 10 from the end, a row of 20 from 10 down (where the
    /// SwiftUI row had them), around the canvas header's own 12 and 4 in its 30.
    private var offlineHeader: some View {
        let label = workspace.fileLabel(session)
        let floating = workspace.floating.contains(session.id)
        return HeaderCanvas(shows: HeaderShows(lead: .icon(TerminalSession.filesSymbol), title: label, chip: TerminalSession.filesSymbol,
                                               floating: floating, isSplit: !floating && workspace.layout.root?.isSplit == true,
                                               maximized: workspace.layout.maximizedPaneId != nil, help: "\(label) · SFTP"),
                            hidden: false, session: session, workspace: workspace)
            .frame(height: Theme.paneHeader)
            .padding(.leading, 2).padding(.trailing, 6).padding(.top, 5)
    }
}
