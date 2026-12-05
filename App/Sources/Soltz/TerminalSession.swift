// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Observation
import os
import SoltzCore
import SoltzModel
import SoltzTerminal

/// Terminal font settings, as stored by the Settings scene.
struct TerminalFont: Equatable {
    var family = ""
    var size = Theme.terminalSize
    var lineHeight = Theme.terminalLineHeight
}

/// One shell: a core `Session` bridged both ways to the terminal that shows it.
///
/// Threads: the core calls the sink on its own threads; output goes straight into the thread-safe
/// `feed`, everything else hops to the main actor. Ghostty calls `onInput` on its I/O thread, which
/// only enqueues into `input`; the workspace routes that on the main actor into each
/// target's outbox, and one detached task per session drains the outbox into the current core session,
/// in order. A Reconnect swaps that core session; the terminal and the outbox stay.
@MainActor @Observable
final class TerminalSession {
    enum Outgoing: Sendable {
        case data(Data)
        case resize(cols: UInt16, rows: UInt16)
    }

    /// The core session written to, and the terminal's last grid size; shared with the drain and `onResize`.
    struct Link {
        var session: Session?
        var size: (cols: UInt16, rows: UInt16)?
        var lastSentSize: (cols: UInt16, rows: UInt16)?
    }

    /// What the layout names it by; a launch reopens it under the id it had (`Workspace.reopen`).
    nonisolated let id: String
    /// What the user calls this pane by to an agent: its id's first letters, before its title on its header
    /// (`PaneHeader`) and taken for it by the panes' socket (`Workspace.localPane`). It is the pane's for good.
    // shortcut: two panes share four letters once in 65,536 pairs, and the socket then takes more of the id only; show the shortest prefix one pane alone has if that bites.
    nonisolated var shortID: String { String(id.prefix(4)).lowercased() }
    @ObservationIgnored let terminal: SoltzTerminalModel
    /// Keystrokes and terminal replies, for the workspace to route.
    @ObservationIgnored let input: AsyncStream<Data>
    var title: String
    /// Its find bar, while it is open (`FindBarCanvas`).
    var find: Find?
    struct Find {
        var text = ""
        /// Which match is selected (1 the newest), and how many there are.
        var place: (current: Int?, total: Int) = (nil, 0)
        /// Asked for again (⌘F): the field takes the keys back.
        var asked = 0
    }
    /// An agent in the shell, by the mark it puts before its title (`titled`): a spinner's frame while it works, `✳`
    /// while it waits to be told. The mark is not in `title`; `AgentMark` draws it. It is asking when it called for
    /// the user (`SoltzTerminalModel.onAttention`) and the user has not come to its pane since.
    var agent: Agent? { asks && marked != nil ? .asking : marked }
    enum Agent: String { case working, waiting, asking }
    private var marked: Agent?
    /// Which agent it is, by the name it is started with (`Front.agent`), read when its mark first shows: the program
    /// in front then is the one that set the title. Nil for one on a host, whose programs are the host's, and for one
    /// started some other way: its mark is the sparkle.
    var program: String?
    private var asks = false
    /// The agent stopped working, and the terminal's program called for the user (`SoltzTerminalModel.onCall`): what
    /// the user is notified of (`Workspace.watchAgent`).
    @ObservationIgnored var onStopped: (() -> Void)?
    @ObservationIgnored var onCall: ((String?) -> Void)?
    /// Its pane got the keys: the user has come to it.
    @ObservationIgnored var onSeen: (() -> Void)?
    /// It called since it last set to work: what it said then is not followed by a notice that it only stopped.
    @ObservationIgnored private(set) var called = false
    /// What the user named it in the sidebar (`Workspace.rename`); nil is called by `title`, which its shell sets.
    var name: String?
    /// The shell exited or the connection dropped (or never opened).
    private(set) var ended = false
    /// Ended by the transport rather than by the shell exiting: an SSH session offers Reconnect.
    private(set) var dropped = false
    /// The latest `ssh-step` while connecting.
    private(set) var step: String?
    /// The working directory: an SSH session's from `ssh-cwd`, a local shell's from the terminal (OSC 7).
    private(set) var cwd: String? {
        didSet { if cwd != oldValue { onMoved?() } }
    }
    /// The shell is in another folder: its project is asked again (`Workspace.refreshProject`).
    @ObservationIgnored var onMoved: (() -> Void)?
    /// The git repository the pane is in, by its top folder: its project (Projects.swift). Nil in none.
    var project: String?
    /// The TCP ports this Mac's programs in the pane listen on: a dev server to show a page of.
    var ports: [Int] = []
    @ObservationIgnored var projectAsked: ContinuousClock.Instant?
    /// A persistent SSH session's multiplexer once attached, from `ssh-mux-mode`: "tmux" or "screen".
    private(set) var muxMode: String?
    /// A changed host key waiting for the user's answer.
    var conflict: HostKeyConflict?
    /// A pane shows "Connecting…" until it is set.
    private(set) var isAttached = false
    /// SSH only: the `ssh_connect` arguments it was opened with, for Reconnect and Split.
    @ObservationIgnored var args: JSONObject?
    /// The saved host it was opened from, for its post-command on close.
    @ObservationIgnored var hostID: String?
    /// Its pane shows the host's files (FilesView.swift) instead of the terminal. The shell is open all the same: the
    /// files travel over its connection.
    var showsFiles = false
    /// The folder a files pane shows; empty opens the host's home.
    var filesPath = ""
    /// What marks a files session in the sidebar, on its tab and in its pane: a list in the frame the terminal's
    /// prompt is in, not the folder a group of hosts has.
    static let filesSymbol = "list.bullet.rectangle"
    /// Its pane is a web page on this Mac (WebPane.swift) instead of a terminal: no shell is behind it.
    private(set) var web: WebPage?
    static let webSymbol = "globe"
    /// Its pane is a code editor on `filesPath` (EditorPane.swift): this Mac's with no shell behind it, or, with
    /// `args`, its host's over a connection of its own, as a files pane's is (`showsFiles` is true for that one too).
    private(set) var editor: EditorPage?
    static let editorSymbol = "chevron.left.forwardslash.chevron.right"
    /// What marks it in the sidebar, on its tab and in its pane.
    var symbol: String {
        web != nil ? Self.webSymbol : editor != nil ? Self.editorSymbol : showsFiles ? Self.filesSymbol : "terminal"
    }

    /// A code editor in its pane. On this Mac it is open as a shell is once attached; a host's opens with its connection.
    func show(editor page: EditorPage) {
        editor = page
        if args == nil { isAttached = true }
    }

    /// A page in its pane, open as a shell is once attached; the page names it.
    func show(_ page: WebPage) {
        web = page
        isAttached = true
        page.onTitle = { [weak self] in self?.title = $0 }
    }
    /// The connect in flight; cancelling it cancels the connect.
    @ObservationIgnored var connectTask: Task<Void, Never>?
    /// It was connected once: a persistent session's Reconnect then only attaches (`attachOnly`).
    @ObservationIgnored private(set) var everConnected = false
    /// The automatic reconnect is running (Reconnect.swift), and what it waits for, if the pane says so.
    var autoReconnecting = false
    var reconnectWait: Backoff.Wait?
    /// Reconnect attempts made, automatic or not.
    @ObservationIgnored var reconnectAttempts = 0
    /// Why the last connect failed; nil after a cancel. The network coming back retries some (`Backoff.strandedByNetwork`).
    @ObservationIgnored var failure: (any Error)?
    /// The automatic reconnect's wait, which the pane's Reconnect and the network coming back cut short.
    @ObservationIgnored let waker = Waker()
    /// The core reported the channel closed (`Workspace.sessionClosed`); without it the pane just ends.
    @ObservationIgnored var onClosed: ((_ cleanExit: Bool) -> Void)?

    @ObservationIgnored private let link: OSAllocatedUnfairLock<Link>
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var draining = false
    @ObservationIgnored private let outgoing: AsyncStream<Outgoing>
    @ObservationIgnored private let outbox: AsyncStream<Outgoing>.Continuation
    @ObservationIgnored private let typed: AsyncStream<Data>.Continuation

    init(title: String, font: TerminalFont, id: String = UUID().uuidString) {
        self.id = id
        let (outgoing, outbox) = AsyncStream.makeStream(of: Outgoing.self)
        let (input, typed) = AsyncStream.makeStream(of: Data.self)
        let link = OSAllocatedUnfairLock(initialState: Link())
        self.outgoing = outgoing
        self.outbox = outbox
        self.input = input
        self.typed = typed
        self.link = link
        self.title = title
        terminal = SoltzTerminalModel(
            fontFamily: font.family.isEmpty ? nil : font.family, fontSize: font.size, lineHeight: font.lineHeight,
            onInput: { typed.yield($0) },
            onResize: { size in
                let cols = UInt16(clamping: size.columns), rows = UInt16(clamping: size.rows)
                link.withLock { $0.size = (cols, rows) }
                outbox.yield(.resize(cols: cols, rows: rows))
            }
        )
        terminal.onTitleChange = { [weak self] in self?.titled($0) }
        terminal.onAttention = { [weak self] next in
            guard let self else { return }
            if self.asks != next, !next || self.marked != nil { self.asks = next }
            if !next { self.onSeen?() }
        }
        terminal.onCall = { [weak self] in self?.call($0) }
        terminal.onWorkingDirectoryChange = { [weak self] next in
            guard let self, self.args == nil, self.cwd != next else { return }
            self.cwd = next
        }
    }

    /// What the terminal's program calls it. Each frame of an agent's spinner is a new title: only what changed is
    /// written, so the rows showing it are drawn again when the agent starts or stops, not every frame.
    func titled(_ raw: String) {
        var (agent, name) = (Agent?.none, raw)
        if let mark = raw.unicodeScalars.first, raw.dropFirst().first == " " {
            switch mark.value {
            case 0x25D0...0x25D3, 0x2800...0x28FF: agent = .working // ◐◓◑◒, braille
            case 0x2733: agent = .waiting // ✳
            default: break
            }
            if agent != nil { name = String(raw.dropFirst(2)) }
        }
        if marked != agent {
            let stopped = marked == .working
            if (marked == nil) != (agent == nil) { program = agent == nil ? nil : front?.agent }
            marked = agent
            if agent == .working { called = false }
            if stopped { onStopped?() }
        }
        if title != name { title = name }
    }

    /// The terminal's program called for the user: its bell (nil), or a notification and what it says.
    func call(_ said: String?) {
        called = true
        onCall?(said)
    }

    /// The folder a shell's own title ends in, `user@host:~/a/b`: `b`. Nil for any other title: an agent's, a
    /// program's, one the user's prompt makes up.
    var titleFolder: String? {
        guard let colon = title.firstIndex(of: ":"), title[..<colon].contains("@"), !title[..<colon].contains(" ") else { return nil }
        let path = title[title.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard path.hasPrefix("~") || path.hasPrefix("/") else { return nil }
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    /// The core session's id (`ssh_connect`'s `sessionId`).
    var coreID: String? { args?["sessionId"]?.string }

    /// What to hand the core when opening this session.
    var sink: any SessionSink { Sink(terminal: terminal, owner: self) }

    /// The terminal's grid, once it has been laid out.
    var size: (cols: UInt16, rows: UInt16)? { link.withLock { $0.size } }

    /// What is in front in a local shell's terminal: an agent, an editor, else the shell. Nil for an SSH session, whose
    /// programs are the host's, and before the shell is open.
    var front: Front? {
        guard args == nil else { return nil }
        return link.withLock { $0.session }?.foreground().flatMap { Front(pid: pid_t($0)) }
    }

    /// Takes the opened core session and starts writing to it. One that arrives after `close()` is closed at once.
    func attach(_ session: Session) {
        guard !isClosed else {
            Task { try? await session.close() }
            return
        }
        let displaced = link.withLock { state -> Session? in
            let previous = state.session
            state.session = session
            state.lastSentSize = nil
            return previous
        }
        if let displaced { Task { try? await displaced.close() } }
        if !isAttached { isAttached = true }
        everConnected = true
        if ended { ended = false }
        if dropped { dropped = false }
        if step != nil { step = nil }
        failure = nil
        guard !draining else { return }
        draining = true
        let outgoing = outgoing, link = link
        Task.detached {
            for await op in outgoing {
                guard let session = link.withLock({ $0.session }) else { continue }
                switch op {
                case .data(let data): try? await session.write(data: data)
                case .resize(let cols, let rows):
                    // A size the terminal has already left, or already sent to this session, is not worth a round trip.
                    let shouldSend = link.withLock { state -> Bool in
                        guard state.size.map({ $0 == (cols, rows) }) ?? true else { return false }
                        if let last = state.lastSentSize, last == (cols, rows) { return false }
                        state.lastSentSize = (cols, rows)
                        return true
                    }
                    guard shouldSend else { continue }
                    try? await session.resize(cols: cols, rows: rows)
                }
            }
        }
    }

    /// Before a Reconnect: back to connecting, handing back the dropped core session to disconnect.
    func restart() -> Session? {
        if ended { ended = false }
        if dropped { dropped = false }
        if isAttached { isAttached = false }
        failure = nil
        if muxMode != nil { muxMode = nil }
        return link.withLock { link in
            defer {
                link.session = nil
                link.lastSentSize = nil
            }
            return link.session
        }
    }

    /// The core session while connected: what the host is asked over (`Workspace.refreshLive`).
    var coreSession: Session? { link.withLock { $0.session } }

    /// Answers the changed-host-key question, if one is waiting.
    func answer(_ action: HostKeyAction, via core: Core) {
        guard let conflict else { return }
        self.conflict = nil
        Task { await core.resolveHostKey(sessionId: conflict.sessionId, fingerprint: conflict.newFingerprint ?? "", action: action) }
    }

    func send(_ data: Data) {
        if !ended { outbox.yield(.data(data)) }
    }

    func setFont(_ font: TerminalFont) {
        terminal.setFont(family: font.family.isEmpty ? nil : font.family, size: font.size, lineHeight: font.lineHeight)
    }

    /// The shell or connection ended by itself (or never opened); `dropped` when the transport did.
    func end(dropped: Bool = true) {
        if !ended { ended = true }
        if self.dropped != dropped { self.dropped = dropped }
        if step != nil { step = nil }
    }

    /// Ends the core session (its sink then gets no `closed`) and both streams, and cancels a connect in flight.
    /// A live SSH session ends as upstream closes its tab (`ssh_disconnect`, src/stores/sessionStore.ts:826):
    /// `postCommand` first, then its tmux session killed. A dropped one is only closed, so its tmux session stays
    /// detached until the TTL, as in upstream (`Workspace.end` ends it over another connection of the host, if there
    /// is one). Closing ends the session for every device that has it open: the core's own close leaves one another
    /// client is attached to, so it is ended first. The task ends once the host has answered.
    @discardableResult
    func close(postCommand: String? = nil) -> Task<Void, Never> {
        isClosed = true
        web?.close()
        connectTask?.cancel()
        outbox.finish()
        typed.finish()
        terminal.close()
        let session = link.withLock { link in
            defer {
                link.session = nil
                link.lastSentSize = nil
            }
            return link.session
        }
        let live = args != nil && !ended
        let persistent = args?["persist"] == true ? coreID : nil
        return Task {
            guard let session else { return }
            guard live else {
                try? await session.close()
                return
            }
            if let persistent { _ = try? await session.endLiveSession(sessionId: persistent) }
            _ = try? await session.disconnect(postCommand: postCommand, killPersistent: true, attached: true)
        }
    }

    /// Screen and scrollback as trimmed lines.
    /// The terminal's grid, once it has been laid out.
    var grid: (cols: UInt16, rows: UInt16)? { link.withLock { $0.size } }

    var screenLines: [String] {
        (terminal.readScreenText() ?? "").split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    fileprivate func closed(cleanExit: Bool) {
        if let onClosed { onClosed(cleanExit) } else { end(dropped: !cleanExit) }
    }

    fileprivate func handle(_ name: String, _ payload: String) {
        switch name {
        case "ssh-step":
            let next = Self.decode(SshStep.self, payload)?.step
            if step != next { step = next }
        case "ssh-host-key-conflict":
            let next = Self.decode(HostKeyConflict.self, payload)
            if conflict != next { conflict = next }
        case "ssh-cwd":
            if let next = Self.decode(String.self, payload), cwd != next { cwd = next }
        case "ssh-mux-mode":
            let next = Self.decode(MuxMode.self, payload).map { $0.tmux ? "tmux" : "screen" }
            if muxMode != next { muxMode = next }
        default: break
        }
    }

    private nonisolated static let snakeDecoder = LockedSnakeDecoder()

    /// An event payload; the core writes its fields in snake case.
    nonisolated static func decode<T: Decodable>(_ type: T.Type, _ payload: String) -> T? {
        snakeDecoder.decode(type, from: Data(payload.utf8))
    }
}

private final class LockedSnakeDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    func decode<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        lock.lock()
        defer { lock.unlock() }
        return try? decoder.decode(type, from: data)
    }
}

struct SshStep: Decodable { let step: String }

/// The `ssh-mux-mode` payload: `{control, tmux}`; not tmux is GNU screen.
struct MuxMode: Decodable { let tmux: Bool }

/// The `ssh-host-key-conflict` payload: a host's key to decide on, seen for the first time or changed. Only the
/// session id is required: without it the connection could never be answered and would wait forever.
struct HostKeyConflict: Decodable, Equatable {
    struct Stored: Decodable, Equatable { let fingerprint: String }

    let sessionId: String
    let host: String?
    let port: Int?
    let newFingerprint: String?
    /// The keys trusted for this host until now; empty when it is seen for the first time.
    let storedEntries: [Stored]?

    /// Only when the core says so: a payload without the list is treated as a changed key, the stricter question.
    var isFirstSight: Bool { storedEntries?.isEmpty == true }
}

/// Called by the core on its own threads.
private final class Sink: SessionSink {
    weak let terminal: SoltzTerminalModel?
    weak let owner: TerminalSession?

    init(terminal: SoltzTerminalModel, owner: TerminalSession) {
        self.terminal = terminal
        self.owner = owner
    }

    func output(data: Data) {
        terminal?.feed(data)
    }

    func closed(cleanExit: Bool) {
        Task { @MainActor [owner] in owner?.closed(cleanExit: cleanExit) }
    }

    func event(name: String, payloadJson: String) {
        Task { @MainActor [owner] in owner?.handle(name, payloadJson) }
    }
}

/// A core or vault error's own message (they describe themselves as their Swift case otherwise).
func describe(_ error: any Error) -> String {
    switch error {
    case CoreError.Coded(let code, let message): code.text ?? message
    case CoreError.Failed(let message), VaultError.WrongKey(let message), VaultError.Failed(let message): message
    case VaultError.Locked: "The vault is locked."
    default: error.localizedDescription
    }
}
