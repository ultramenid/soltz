# Soltz

Native macOS 27+ SSH client: terminal and file transfer only. SwiftUI app in `App/`, Rust core in `core/`,
Swift packages in `Packages/`.

## Layout: a sidebar, panes and one strip of tabs

- **Sidebar** (`HomeView`): a tree. Groups are folders of hosts; each host holds its open tabs as a folder holds
  files (`Workspace.sessionRows(of:)`): one row a tab, and a tab of several panes shows its icon as a stack of
  cards (`Theme.stackMost`). Both close and open from their chevron, and from a click on their row; a host's row
  shows its tab as well. A host's chevron lies over its row, not in it (`HostRowView`): in the row a click on it
  would be the row's too, and close what it opened. A closed host stands for the session in it that has the keys:
  the pill is on its row (`mark`), and that session stays the selection though it is among no rows.
  A row has one tap gesture, and tells a second click by the event's count (`NSApp.currentEvent?.clickCount`): no
  `onTapGesture(count: 2)` beside it. A host's second click connects it if it has no tab (`Workspace.open`), a
  session's names it.
- **The sidebar hides** (`Workspace.sidebarHidden`, `setSidebar`): the button before the window's title, View › Hide
  Sidebar (⌘B), or two fingers swept to the left in the window's left half, over the sidebar or the panes beside
  it, and to the right there to bring it back (`sweep`, `Theme.sidebarSweep`; a scroll monitor beside the key
  monitor; not over the tabs, which scroll sideways themselves). Hidden, it is still in the window, off its left edge, so it comes back as it
  was left; the panes have its place.
- **Main panel**: the panes of the tab on screen (`Workspace.shown` is its host; none shows a hint), and under them
  the one strip of tabs, every host's together. Tabs change places by dragging; a closed tab's neighbour shows.
- **A session shows its terminal or its host's files** (`TerminalSession.showsFiles`, `FilesPane`): Files is a kind of
  tab, not a page. "+" asks which. A files pane is the host only; This Mac's side is Finder (drop in to upload,
  Download, open to edit and save back). The shell is open under a files pane too, unseen: the files use its
  connection. So a files session is not kept in a multiplexer and runs no pre or post command (`forFiles`), and its
  shell exiting by itself reconnects it instead of closing the tab.
- **A session live on a host but not open here is listed under it, dimmed** (`Workspace.liveRows(of:)`, `LiveRow`,
  `liveRow`): another device's, or one this Mac left running. The host itself is asked (`Session.liveSessions`:
  tmux's own list, else GNU screen's) over a connected session of it, after a connect, after a close and when the
  app comes to the front; nothing is synced. A Quick Connect host's are under This Mac, named by `user@host`. A
  click, or Return on the row, joins it in a tab (`Workspace.join`, `forAttaching`): attach only, no pre-command.
  "End Session" in the row's menu ends it without opening it. Every terminal pane is a tmux session of its own;
  a files pane is none.
- **Closing a terminal ends its session on the host**, for every device that has it open
  (`TerminalSession.close`: `endLiveSession` before the core's own close, which would leave a session another
  client is attached to). A dropped one is ended over another connection of that host, if there is one
  (`Workspace.end`); otherwise it stays until its TTL and is listed as live. Quitting closes nothing: the sessions
  are what the next launch reopens.
- **A launch reopens the tabs of last time** (`Workspace.saved`, `reopen`; `workspace.json` in the data folder,
  written when the app is left and when it quits, no secret in it): each pane where it was, a terminal attached to
  the session it was (its tab goes if that has ended), a files pane on its folder, a local shell new in the folder it was
  in. One that had an agent in front is typed what starts that agent where it left off (`Front.resumes`, by the
  agent's name: the file names the agent, never a command; Settings' "Reopen Agents", `SettingsKey.resume`, turns it
  off). Where the agent has ids, the pane comes back to the conversation it had, not the folder's latest
  (`Front.conversation`, `Front.resume`: Claude Code's `~/.claude/sessions/<pid>.json`, typed as `claude --resume`
  and the id; Antigravity's `presence/<id>.lock` that its process holds open, typed as `agy --conversation` and the
  id. Only a UUID's own letters are ever typed of an id). An Antigravity started with
  `--dangerously-skip-permissions` comes back with it (`Front.unasked`, a yes or no in the file); one started
  without never gets it. The folder and the agent are the system's word for the process in front in the pane's terminal
  (`Session.foreground` in the core, `Front`, `TerminalSession.front`), not the shell's: a shell tells where it is
  only at a prompt, so under `cd there && agent` the terminal still has the folder of before. A Quick Connect pane is
  not reopened: its login is in no vault.
- **The device typed on has the session at its own size** (`take_size_command`, `resize-window`): on attaching, on
  a resize, and on the first key after three seconds without one. Other devices on that session mirror it. Check
  such a change against a real tmux: `window-size latest` does nothing for control clients, and tmux prints a tab
  in a format as `_`.
- **A host or a session dragged from the sidebar is new work on that host.** On a pane it opens a new pane on the
  side of it the pointer is nearest (`Workspace.openPane(for:beside:_:)`; the half it would take is lit while
  dragging), so a tab can hold panes of several hosts. On the strip, or on the panel while it is empty, it opens a
  new tab (`Workspace.openTab(for:)`).
- **A tab dragged from the strip is that tab.** On another tab it changes places; on a pane of the tab on screen it
  joins it: its panes move in beside that one and it leaves the strip.
- **A pane dragged by its header is that pane** (`Dragged.Kind.pane`): on a side of another pane it moves beside it,
  on its middle the two change places (`Workspace.swap`), on the strip it becomes a tab of its own.
- **Panes split the same way share the length equally** (`PaneNode.splitting`; dividers of other runs stay where
  they were put), and no split leaves a pane under `Theme.paneLeast`: the new pane opens in a tab of its own
  instead (`Workspace.place`). Under `Theme.paneNarrow` a pane's header keeps Maximize, Float and Close only.
- **A drag held over a tab brings that tab on screen** (`Theme.springLoad`), so the drop can go on to one of its panes.
- **From the keyboard**: ⇧⌘ with an arrow opens a new pane on that side of the active one (the Shell menu; ⌘D and
  ⇧⌘D stay for right and below), and ⇧⌘+ asks what "+" asks (`Workspace.askNewTab`: an AppKit menu over "+", as a
  SwiftUI `Menu` cannot be opened by code). A text field keeps ⇧⌘ with an arrow for its selection (`handleKey`).
- **When a drag does nothing, read what it did**: `log show --last 10m --predicate 'subsystem == "app.soltz"'`
  (`Workspace.drags`: kinds and outcomes, no names).
- **A new pane or tab opens in the folder of the one it was opened from**: an SSH session by `initialCwd`, a local
  shell by `openLocalShell`'s `cwd` (`Workspace.duplicate`, `newLocalTerminal(_:in:)`), which is where the process in
  front in the pane is (`TerminalSession.front`).
- **An agent in a shell shows as a mark, not as the glyph in its title** (`TerminalSession.titled`, `agent`,
  `AgentMark`): a spinner's frame before the title is working, `✳` waiting; the terminal's bell or notification in a
  pane without the keys is asking, until that pane has them (`SoltzTerminalModel.onAttention`). On the pane's header,
  its tab and its sidebar row.
- **The user is notified of an agent that stops or calls** (`Notices.swift`, `Workspace.watchAgent`, `notice`): the
  system's notification when its title's mark leaves working and stays off it for `noticeSettle`, and at once for
  its bell or a notification of its own (OSC 9, OSC 777: `SoltzTerminalModel.onCall`, with what it says), unless the
  app is in front with the keys in that pane. A pane has one at a time, by its session's id; a click shows the pane.
  The Dock icon's badge is how many panes the user was told of and has not come to since (`Workspace.noticed`,
  `settleNotices`): a pane leaves the count when it gets the keys with the app in front, when its notification is
  clicked, or when it closes.
  A shell's bell with no agent in it (no mark, none in front) is none. No test run asks to notify
  (`Workspace.notify` is nil there, and a test's own).
- **A session has the name the user gives it** (`TerminalSession.name`, `Workspace.rename`, `label(of:)`): a double
  click on its sidebar row, or Rename in the row's menu, turns the title into a field (`Workspace.renaming`). The
  name is this Mac's (`workspace.json`), shown on the row, the tab and the pane; a blank one gives the session back
  the title its shell sets.
- **A shell's own title is called by its folder** (`TerminalSession.titleFolder`, `Workspace.label(of:)`):
  `user@host:~/a/b` is `b` on the row, the tab and the pane; a remote one's tab has its host before it, as a files
  tab has. Any other title is shown as it is.
- **Tabs that do not fit the strip shorten their titles first** (`Theme.tabTitle`, `tabTitleShort`; the tab shown
  keeps its full title), then scroll, fading at an end tabs are hidden beyond (`BottomBar.hidden`, `Theme.tabFade`).
  The strip has the bar's width before the empty end has it (`layoutPriority`).
- **A floated pane** (`Workspace.float`, `floating`, `FloatingPanes`) is out of its tab, in a small card over the
  corner of the main panel whatever tab is on screen, its session live and still listed under its host. Its button,
  or its header dragged onto a pane or the strip, brings it back. **Minimized** (`setMinimized`), the card is a
  capsule in that corner; a click on it, or on its row in the sidebar, brings the card back.

## Design: one glass, everywhere

The sidebar's hosts card is the reference. Every page and popup uses the same two layers and nothing else:

1. **Window** — `WindowBackdrop()` (`App/Sources/Soltz/ContentView.swift`): untinted regular Liquid Glass over the
   desktop. Never tint or darken it per page. Under the glass, in the window, are Settings' Blur and Transparency
   (`WindowBackdrop.Layers`, `SettingsKey.blur`, `transparency`), which every glass over them has, the cards' too:
   - **Transparency** is the window's own background colour, as solid as the setting says. A tint on the glass
     changes its colour and keeps all of the desktop.
   - **Blur** is clear glass, up to `Theme.blurLayers` of it: glass blurs what glass under it shows, and clear
     glass does it without darkening. It is not free: each layer is one more pass over the whole window, and in a
     large window on a busy Mac two cost a sixth of the frames, four a third. Nothing else works: no variant of
     the glass blurs more, and a blur behind the window (`CGSSetWindowBackgroundBlurRadius`, a behind-window
     `NSVisualEffectView`, in this window or in a child window under it) never reaches the glass on screen, though
     the window server is paid for it; captures paint such a blur as a flat fill, and prove nothing about it.
   `home-blur`, `home-blur-half` and `home-solid` are the captures. The Settings card fits the window it opens in
   (`Theme.window`) without scrolling: a row added there has to find its height in the card.
2. **Card** — `.glassEffect(.regular, in: .rect(cornerRadius:, style: .continuous))` on the window glass.
   Popups use `Theme.cardRadius`; the sidebar and the terminal and file panes use `Theme.paneRadius`.

Rules:

- **No painted surfaces.** No fixed colours, gradients, opaque fills or custom materials for backgrounds. Use
  system semantic styles (`.primary`, `.secondary`, `.fill.quaternary`, `Color(nsColor: .controlColor)`). The one
  exception is the scrim behind a popup (`Theme.scrim`, drawn by `SheetCard`): the window steps back so the card
  reads as the thing to answer.
- **No theme system, one appearance.** Settings picks System, Light or Dark (`AppearanceSetting`), applied to the
  whole app in one place (`NSApp.appearance`, set in `ContentView`). Never set a colour scheme or appearance on a
  page, window or view: that is how the sidebar, the terminals and the file panes fell out of step.
- **Popups are sheets with `.glassSheet()`** (`Theme.swift`). Do not give a sheet its own background: glass inside a
  sheet's window renders as a flat grey panel. `SheetCards` makes every SwiftUI sheet clear and the main window draws
  the card under it (`SheetCard`). Alerts and confirmation dialogs stay the system's, but anything that asks for typing is a card
  (`GroupSheet`), not an alert with a text field. The system's grey panel and dimming are hidden as they are
  created (see `SheetCards.init`); hiding them any later flickers. The dimming a popup has is ours: it fades in and
  out with the card.
- **A popup's title is in the card** (`Theme.title`, top left), not a navigation or title bar. No new windows:
  Settings is a card too (`SettingsSheet`).
- **Type and spacing come from `Theme`** (`title`, `body`, `chrome`, `caption`, the card and sheet metrics). Do not
  write font sizes or paddings inline when a `Theme` value exists.
- **Buttons**: `Pill` for capsule buttons; `Pill(prominent: true)` for the one main action (Connect, Done, "+").
- **Drag and drop**: what is dragged shows as a `DragChip` (icon and name; a drag image is a still picture, so it is
  the one surface that is not glass). Where it would land gets the tint outline (`dropOutline`), a tint mark
  between tabs, or, for the half of a pane a new pane would take, the outline over a faint tint (`Theme.dropFill`). Files drag as the system's own rows. What the app itself drags (a host, a session, a tab) carries a
  type of its own (`Dragged`), never text: a terminal pastes dropped text into its shell. And over a pane the
  drop is taken by an AppKit view lying on top of it (`PaneDrop`): AppKit offers a drag to the frontmost view that
  asks for a type it carries and to no other, the file list asks for files, and SwiftUI's drag of anything carries
  a promise of a file. Test a drop with `SystemDrop` (Smoke.swift), a drop the system itself makes; a call into a
  view's dragging methods proves nothing about which view is offered the drag.
- **Motion**: one spring, `Theme.motion` (settles quickly, no bounce), and one entrance, `Theme.arrival` (fade from
  just under size). Pages, panes, cards, tabs and selection use them; no other durations or curves. Never animate
  something that follows the pointer (divider drags). `Theme.motion` is nil under Reduce Motion and in test runs.
- **Motion must not cost the main thread a frame.** SwiftUI steps an animation on the main thread, so what it has
  to do per frame is kept to moving and fading layers:
  - What holds a terminal or a file list arrives by fading only (`Theme.paneArrival`): a scale gave the AppKit view
    a new size on every frame.
  - A terminal keeps its size while its pane glides (maximize, split, close) and takes the new one when the pane
    has stood still (`ClickObserving.Host.setFrameSize`); what follows the pointer still resizes it live.
  - Every tab's panes stay in the window, the other tabs' unseen (`PaneTreeView`, `PaneFrame.hidden`): changing tab
    is a fade, not panes built and taken down. An unseen pane's terminal draws nothing (`SoltzTerminalModel.isShown`),
    is hidden from AppKit and has no `PaneDrop`: AppKit offers a drag to a view whatever SwiftUI shows of it. It
    is given its first size all the same (`Host.setFrameSize`): a shell started in a pane not yet seen, as in a
    tab reopened at launch, prints for that grid. For none, zsh's first prompt stood rows down once the tab was
    shown.
  - Text does not change weight or colour inside an animation (`.animation(nil, value:)`, as on `TabChip`): SwiftUI
    draws such text again on the CPU for every frame and waits on the window server each time.
  - What animates for as long as a state lasts runs in Core Animation (`Breathing`, the agent mark), and the
    system's slide of a sheet is skipped (`SheetCards.init`): the sheet is clear, so only the wait was seen.
- **Form inputs**: a grouped `Form`'s own rows (`TextField("Label", text:, prompt:)`): label left, value typed at
  the right, no box. Never `.roundedBorder`: it paints a black box on the glass.
- **Text boxes** (`TextEditor`): `.scrollContentBackground(.hidden)` plus `.background(.fill.quaternary, in: ...)`.

- **Terminal text is read on glass**, which is lighter than the dark palette's background: dimmed text keeps three
  quarters of its colour (`faint-opacity`, `SoltzTerminalModel.faint`), the dark palette's grey is lighter than
  Afterglow's (`darkGrey`), and a pane without the keys is dimmed no further than `Theme.paneUnfocused`, 0.7: the
  two dimmings multiply. Not `minimum-contrast`: with a clear background Ghostty measures against black, turns what
  fails pure white, and in light turns all text white. The workspace capture has dimmed and grey lines to look at.

## Checking a visual change

Always look at real captures, in dark mode, before calling a UI change done:

```sh
SOLTZ_HARNESS=1 sh scripts/bundle-app.sh
build/test.noindex/SoltzTest.app/Contents/MacOS/Soltz --snapshot "$PWD/build/snapshots"   # absolute path
```

Read the `*-live.png` files (window over a colourful stand-in desktop). A new page or popup gets a capture in
`Snapshot.swift`. `new-host-opening.png`, `new-host-closing.png`, `pane-maximizing.png`, `tab-to-files.png`, `drop-to-pane.png`, `pane-floating.png` and `float-minimizing.png` are
frame-by-frame films of a transition: no frame may show a grey panel, the scrim at full strength before its card, or
a jump (that is a flicker on screen). Film a new transition with `film(...)` in `Snapshot.swift`.

The same run prints how each motion kept its pace (`[INFO] pace of …`, `pace(...)` in `Snapshot.swift`): the main
thread's passes in the half second after the change, in order, in ms. One longer than a frame of the display (8.3 ms
at 120 Hz) is a frame the motion did not get: a run of them is a stutter, a long first one a late start.

## Tests

```sh
sh scripts/test-all.sh                          # every package
(cd core/crates/soltz-core && cargo test)       # Rust core
build/test.noindex/SoltzTest.app/Contents/MacOS/Soltz --smoke  # app, temp data, in-memory keychain
sh scripts/e2e.sh                               # app against a throwaway sshd on 127.0.0.1
```

`--smoke`, `--e2e` and `--snapshot` exist only in `build/test.noindex/SoltzTest.app` (`SOLTZ_HARNESS=1 sh scripts/bundle-app.sh`);
`build/Soltz.app`, the app people run, is built without them (`Harness.swift`).

No Xcode here (Command Line Tools only): `swift test` in `App/` needs
`-Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`.

Tests never touch real data: not `~/Library/Application Support/Soltz`, the login keychain, `~/.ssh`, or any host
other than 127.0.0.1.

## Signing and icon

`scripts/bundle-app.sh` signs ad hoc, so the Keychain asks for the vault key ("soltz") once after every rebuild;
"Always Allow" lasts until the next one. Only an Apple-issued certificate (Developer ID) stops that: macOS ties a
Keychain item to the build's hash otherwise, and a self-signed certificate was tried and is asked just the same.
The user chose to keep the key in the Keychain and accept the prompt.

The app icon is `App/Icon/AppIcon.icns` (`scripts/make-icon.sh`); the layered `AppIcon.icon` is used only where full
Xcode is installed.

## Agents

`Agents.swift`: while Settings' "Use Connected Hosts" is on (`SettingsKey.agents`, off by default), the app is a
Model Context Protocol server on a Unix socket, `mcp.sock` in the data folder (`Workspace.serveAgents`). One JSON-RPC
message a line, which is MCP's stdio framing, so the command an agent is given is `nc -U <socket>`. Two tools:
`list_hosts`, and `run_command`, which runs over a session that is connected (`Session.run` in the core: an exec
channel beside the shell, a time limit, stdout kept to 256 KB). Both eras of the protocol are answered: `initialize`,
and 2026-07-28's `server/discover` with the version in each request's `_meta`.

Check a change with `sh scripts/e2e.sh` (its Agents step sends a tool call through `nc -U` to the throwaway sshd).

## Updates

`Updates.swift` asks GitHub for the newest release of the repository named in Info.plist's `SoltzUpdateRepo`
("owner/repo", set in `scripts/bundle-app.sh`; empty turns the check off) and compares its tag (`v0.2.0`) with
`CFBundleShortVersionString`. It only tells and links to the download page; nothing is installed by the app. To
release: raise the version in `bundle-app.sh`, publish a GitHub release tagged `v<version>` with the app attached.

The repository is `ultramenid/soltz`. The app is attached as a zip made with `ditto`, which keeps the signature
(`zip` does not), from a clean clone of the tagged commit:

```sh
ditto -c -k --keepParent build/Soltz.app build/Soltz-<version>.zip
gh release create v<version> build/Soltz-<version>.zip --repo ultramenid/soltz --generate-notes
```

## Security rules

These came out of a security audit; keep them when changing the code they cover.

- **Host keys**: an unknown or changed key is always asked about (`verify_or_prompt`, `hostKeyAlert`); nothing pins a
  key silently. Cancel is the default button of every trust question. An answer names the fingerprint it is for.
- **Names from a host** (file names, the working directory from OSC 7) are checked before they reach a path or a shell
  (`is_plain_name` in the core, `Paths.isPlainName` in `TransferQueue`, the control-character filters in `client.rs`,
  `parse_live_sessions` for the session names a host lists).
- **Secrets**: saved logins, env-variable values, notes and pre/post commands live in the vault only
  (`sealingEnv` / `withEnv` in `Storage.swift`; the host's row on disk carries none of them); a connected session of a saved host keeps
  none in `TerminalSession.args` (`currentArgs` reads them again). A key login never carries the password too.
  Nothing secret goes to logs, UserDefaults, or is typed into a remote shell.
- **Clipboard**: a terminal program asks before writing it; reading it is refused (`SoltzTerminalModel.confirm`).
- **Test harnesses** (`--smoke`, `--e2e`, `--snapshot`) are never in `build/Soltz.app`.
- **Channels**: every channel a server tries to open that was not asked for is refused (`refuse` in `client.rs`).
- **Agents**: off unless the user turns it on. A Unix socket of mode 600, never a TCP port (a web page reaches
  those). An agent's command goes only to a host with a session connected now: the server opens no connection,
  answers no host-key question and reads nothing from the vault. No command or output of it is logged.
- **Build**: hardened runtime, `--locked` cargo builds, the terminal engine pinned by commit and by the hash of its
  library (`ghostty_sha256` in `scripts/bundle-app.sh`; update it only together with the package pin).
