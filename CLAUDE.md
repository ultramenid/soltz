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
  ⌘1 to ⌘8 show that tab of the strip, ⌘9 the last (`Workspace.selectTab(number:)`, Window › Show Tab).
- **When a drag does nothing, read what it did**: `log show --last 10m --predicate 'subsystem == "app.soltz"'`
  (`Workspace.drags`: kinds and outcomes, no names).
- **A new pane or tab opens in the folder of the one it was opened from**: an SSH session by `initialCwd`, a local
  shell by `openLocalShell`'s `cwd` (`Workspace.duplicate`, `newLocalTerminal(_:in:)`), which is where the process in
  front in the pane is (`TerminalSession.front`).
- **An agent in a shell shows as a mark, not as the glyph in its title** (`TerminalSession.titled`, `agent`,
  `AgentMark`): a spinner's frame before the title is working, `✳` waiting; the terminal's bell or notification in a
  pane without the keys is asking, until that pane has them (`SoltzTerminalModel.onAttention`). On the pane's header,
  its tab and its sidebar row. The mark is a sparkle, in the tint at work and quiet while waiting, an orange question
  when asking, and it stands still: for every frame of a mark that moves the window server puts the whole window
  together again, and a pane shows its agent at work itself.
  Where the app knows which agent it is, the agent's own glyph is the mark in place of the sparkle, in the same
  colours (`TerminalSession.program`, `AgentGlyph`: simple-icons' outlines, CC0). It knows in a local pane, by the
  program in front when the mark first shows (`Front.agent`); on a host, or for an agent with no glyph here, the
  sparkle stays. Asking is the question, whoever asks.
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
    has stood still (`ClickObserving.Host.setFrameSize`). So it does while a divider or the window's edge is
    dragged (`SoltzTerminalView.Host.setFrameSize`), and that one is not for the frames: a shell draws its prompt
    again for every size it is told, and one drawn for a size the terminal has left by then wraps and stays. A
    prompt with the time at its right was left in the scrollback for each column of a drag.
  - Every tab's panes stay in the window, the other tabs' unseen (`PaneTreeView`, `PaneFrame.hidden`): changing tab
    is a fade, not panes built and taken down. An unseen pane's terminal draws nothing (`SoltzTerminalModel.isShown`),
    is hidden from AppKit and has no `PaneDrop`: AppKit offers a drag to a view whatever SwiftUI shows of it. It
    is given its first size all the same (`Host.setFrameSize`): a shell started in a pane not yet seen, as in a
    tab reopened at launch, prints for that grid. For none, zsh's first prompt stood rows down once the tab was
    shown.
  - Text does not change weight or colour inside an animation (`.animation(nil, value:)`, as on `TabChip`): SwiftUI
    draws such text again on the CPU for every frame and waits on the window server each time.
  - Nothing animates for as long as a state lasts (the agent's mark breathed once, in Core Animation, and cost the
    window server a third of a core while it did), and the system's slide of a sheet is skipped (`SheetCards.init`): the sheet is clear, so only the wait was seen.
  - What confirms something done is over in a third of a second, as Rex's is: a light across the selection that was
    copied (`TerminalSurface.shine`, `TerminalRenderer.shine`: the view draws frames for as long as it crosses and
    none after), and one bounce of an agent's mark as it starts or stops asking (`AgentMark`). Neither under Reduce
    Motion.
- **Form inputs**: a grouped `Form`'s own rows (`TextField("Label", text:, prompt:)`): label left, value typed at
  the right, no box. Never `.roundedBorder`: it paints a black box on the glass.
- **Text boxes** (`TextEditor`): `.scrollContentBackground(.hidden)` plus `.background(.fill.quaternary, in: ...)`.

- **Terminal text is read on glass**, which is lighter than the dark palette's background: dimmed text keeps three
  quarters of its colour (`TerminalRenderer.faint`), the dark palette's grey is lighter than Afterglow's
  (`SoltzTerminalModel.dark`), and a pane without the keys is dimmed no further than `Theme.paneUnfocused`, 0.7: the
  two dimmings multiply. The workspace capture has dimmed and grey lines to look at.
- **Geometric shapes are Menlo's** (U+25A0 to U+25FF, `GlyphAtlas.shapes`): the built-in font lacks some, and what
  stands in for those is as wide as it likes, so a bar of `▱` came out two cells wide. The workspace capture has a
  bar under a `⏺` to look at.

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

And what the window costs the window server (`[INFO] window server, % of a core`, `windowServer(over:)`): standing
still, and with an agent's mark at work, twice each. What a window costs to put on screen is spent there, not in the
app: a mark that faded at the display's rate took a third of a core for as long as an agent worked (the system's
"Using Significant Energy"), with the app at a fiftieth. Every other window's work is in the numbers: run it with
nothing else moving on screen, and read the two beside each other. The two are the same while nothing in the window moves
for as long as an agent works; if something must, it asks for a low frame rate (`preferredFrameRateRange`).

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

## The terminal engine

The terminal is built the way Rex's is: Ghostty's terminal-state library alone, `libghostty-vt` (parser, grid,
scrollback, key and mouse encoding, and what of a frame is dirty; MIT, a C interface stable since 1.0), under a
renderer and a view of the app's own. Until 0.4.0 it was the whole of Ghostty's surface, prebuilt, through
`libghostty-spm`: Ghostty calls that interface its app's own, nothing in it could be told how often to draw, and its
wrapper drew a frame twice for each title an agent set.

- **The library** (`Packages/SoltzVT`): `scripts/build-vt.sh` builds it from Ghostty's source at the commit it names,
  into `GhosttyVt.xcframework` there (not in the repository; needs `brew install zig`, the version the script names;
  `scripts/bundle-app.sh` runs it, and so must whoever runs a package's tests in a new clone). `VTTerminal` wraps it:
  write, resize, the screen as text, what a terminal tells its app (`onTitleChange`, `onWorkingDirectoryChange`, raw
  as OSC 7 wrote it, `onBell`, `onNotification`, `onClipboardWrite`; a clipboard read gets no answer), keys
  (`VTKeyEncoder`), the pointer (`VTGesture`, `VTMouse`), colours (`VTColors`), and `VTFrame`, what there is to draw.
- **The renderer and the view** (`Packages/SoltzRender`): `TerminalRenderer` (Metal, one draw call a band, glyph atlases
  Core Text fills, only dirty lines put together again; the device, the shaders and the atlas of a font are one for
  all panes, `RenderResources`, and `TerminalRenderer.warm()` compiles the shaders off the main thread),
  `TerminalSurface` (the view, in band layers: `+Keys` for the keyboard, input methods, paste and drops, `+Mouse` for selection, copy,
  scrollback, reports to a program that asks and a Command-click on a link of http, https or mailto) and
  `SoltzRenderDemo` (the shell on glass; `--shot out.png` for a frame as a picture, `--bytes file` for what a real
  program wrote, recorded with `script`; `--behind` to measure it without taking the keys; `--for 10` quits after ten
  seconds and prints the frames presented and skipped, and the bands presented).
- **The view draws on output, with no display link** (`TerminalSurface.owe`): at once, or after what is left of the
  least time between frames since the last (`least`): a sixtieth of a second for a second after the user typed,
  scrolled or selected in a pane with the keys (`attend`), the display's rate while scrolling, a twentieth otherwise:
  an agent printing on its own is drawn twenty times a second at most. A key typed while a frame waits at a
  twentieth brings it forward, so its echo is not held back. A display link that ran only for the frames owed still
  woke the process nine times for each. Nothing is drawn for a pane not shown (`isShown`), a window covered, or a
  program in the middle of a frame of its own (synchronized output, waited on for a second); the cursor blinks from a
  timer, where the keys are.
- **Only what changed is presented** (`TerminalRenderer.prepare`, `TerminalSurface.draw`, `bands`): an agent writes its
  whole live region again for its spinner, and the library calls every line of it dirty. `prepare` compares each line
  it puts together, and the cursor, composed text and a copy's light, with what they were, and returns the lines
  whose pixels changed (a glyph hanging into the next line puts that one in). None, and nothing is presented: the
  layer shows what it has. And the picture is in band layers of eight lines (`TerminalSurface.band`), each presenting
  only when a line of it changed: the window server puts over the glass again only what was presented. Every
  rectangle is drawn into every band and cut at its edges (`Frame.top` in the shader), so a band is the whole picture
  cut there (`image(band:)`, tested). A new size, font, colours or band layers present every band.
  `framesDrawn`, `framesSkipped` and `bandsPresented` count it.
- **A terminal out of sight keeps no picture** (`TerminalSurface.rest`, `lay`): its band layers' buffers are
  together the pane's size in pixels (23.5 MB for a pane the width of the window), and nothing but a new layer lets go
  of all of them: one made smaller keeps the one last shown, one emptied keeps all. So a pane hidden (`viewDidHide`,
  after its fade) or out of its window for a second loses its bands, and gets new ones that draw every line when seen
  again (a millisecond or two). A band has two buffers, not three: printing without pause a layer used all three, and
  with two it never waited for one longer than 4.5 ms. A window covered or minimised keeps its buffers: a new layer
  then is seen empty for most of a second once the window is back, until the system says so, and a minimised one
  frees nothing anyway.
- **A local shell is started by Soltz Shells, not by the app** (`core/.../local/shells.rs`, `Contents/Helpers/Soltz
  Shells.app`, built and signed by `bundle-app.sh`): macOS bills energy to the app a process was started from (its
  coalition), so an agent or a build in a pane was Soltz's in the battery menu ("Using Significant Energy"), at
  some ten times what the app spent itself. launchd starts the helper (`launchctl bootstrap`, a job of the app's
  pid, removed when the app is gone) in a coalition of its own; it opens each pty and starts each shell with
  portable-pty as the app did, with the app's environment, and passes the pty's master back over a socket that
  was in a folder of mode 700 and was accepted once, from this user. The app reads, writes and sizes the pty as
  before. Rex's shells are under Rex Server the same way. Without the helper beside the executable (cargo tests,
  the demo) the app starts the shell itself. A shell's privacy prompts (Documents and the like) now name Soltz
  Shells. Check that a change keeps it apart: `ps -o ppid=` of the helper is 1.
- **What the terminal answers its program leaves with the terminal free** (`TerminalSurface.Shared.with`): a program
  that asks and never reads would otherwise hold the lock, with whoever sends for it, against the thread that draws.
  What the terminal reports (`SoltzTerminalModel.listen`) comes on the thread that feeds it, with the terminal held:
  it is handed to the main thread, and nothing is asked of the terminal from there.
- **It looks as the engine before it did**, on purpose: JetBrains Mono when no font is named (the files Ghostty has
  built in, copied by `build-vt.sh`, registered for this process, `GlyphAtlas.builtIn`), a cell rounded to the pixel
  as Ghostty rounds it, text drawn without font smoothing, two points of room round the grid
  (`SoltzTerminalView.Host.room`), a hollow cursor without the keys, the palettes (`SoltzTerminalModel.light`, `dark`),
  and signs side by side drawn as one line of text where the font joins them (`->`, `!=`; `TerminalRenderer.run`,
  `GlyphAtlas.joins`), but not under the cursor: a cursor that only moves dirties no line, so the line it left and
  the one it came to are put together again (`prepare`). Compare a change to it with the captures.
- **`SoltzTerminalModel` and `SoltzTerminalView` are all the app knows of its terminal** (`Packages/SoltzTerminal`).
  The folder of OSC 7 is taken from a shell on this Mac only (`folder`), and is the terminal's title until a program
  names it (`titled`, `moved`: Ghostty's surface did that, the library does not); a program's clipboard write and a
  paste whose lines would run are asked about (`confirm`); a bell is passed on once in a tenth of a second and a
  notification once in a second (`listen`), as a host can print them without end. `readScreenText` is nil until the
  view has been in a window, which is what a test means by a terminal on screen.
- **Measured against the engine before it**, each demo's own process (`sh scripts/engine-cost.sh`, and `quiet` for
  nothing printing): a line printed 12 times a second, 7 to 9 ms of CPU a second and 1 to 3 wakeups against 13 to 15
  and 17 to 34; nothing printing, none without the keys and 1.4 to 1.9 ms with them and the cursor blinking, against
  3.2; a file of 32 MB printed in 0.16 s against 0.23. What the window server pays for a demo's window is the same for
  both, as far as a screen with other things moving on it lets it be read (three rounds each, twice: no difference
  outside the ten points the readings vary by). For the app's own window, `sh scripts/window-cost.sh`: the window
  server's share of a core with the running Soltz hidden and shown, in turn. With an agent at work in it and nothing else moving
  on screen: 4 hidden, 10 shown. Another app that draws without pause puts tens of points on both (Tendedero did:
  30 to 47 with Soltz hidden), so read its CPU beside the window server's before believing either.
- **Measured against Rex** (0.1.0 preview, its app and its server together, the same scripts in a pane of each): a
  spinner 12 times a second, 14 to 15 ms of CPU a second and some 570 wakeups against the engine's 10 and 2; the same
  with a title each frame, 85 against 9 to 10, and 32 for the whole app with a Claude Code session in the pane as
  well; nothing printing, 5 against 1.3 to 1.9; 32 MB printed in 0.19 s against 0.16. And the window server pays the
  same for either window with that spinner in it: 2 hidden and 10 shown for Rex, 1 and 9 for Soltz. With a
  Claude Code agent running a command in the pane, the window server is at 2 hidden and 15 shown for Rex, 2 and 8
  for Soltz, and the apps themselves at some 32 ms a second (Rex and its server) and 12 (Soltz).
- **Not there, that the engine before it had**: images (kitty graphics), a click on a URL that is plain text (only a
  link a program marks, OSC 8), Ghostty's own key bindings (⌘K and the like), a drag that scrolls on past the edge,
  Braille and Powerline shapes drawn to the cell.

## Signing and icon

`scripts/bundle-app.sh` signs ad hoc, so the Keychain asks for the vault key ("soltz") once after every rebuild;
"Always Allow" lasts until the next one. Only an Apple-issued certificate (Developer ID) stops that: macOS ties a
Keychain item to the build's hash otherwise, and a self-signed certificate was tried and is asked just the same.
The user chose to keep the key in the Keychain and accept the prompt.

The same signature is why no notification is shown: macOS 27 answers an ad hoc build's request to notify with an error
("Notifications are not allowed for this application", `UNErrorDomain` 1) and asks the user nothing, and the app is in
no list in System Settings. A self-signed certificate is answered the same. The Dock icon bounces instead
(`startNotices`), beside its badge and the pane's mark; banners need the Apple-issued certificate.

The app icon is `App/Icon/AppIcon.icns` (`scripts/make-icon.sh`); the layered `AppIcon.icon` is used only where full
Xcode is installed.

## Agents

`Agents.swift`: while Settings' "Use Connected Hosts" is on (`SettingsKey.agents`, off by default), the app is a
Model Context Protocol server on a Unix socket, `mcp.sock` in the data folder (`Workspace.serveAgents`). One JSON-RPC
message a line, which is MCP's stdio framing, so the command an agent is given is `nc -U <socket>`. Two tools:
`list_hosts`, and `run_command`, which runs over a session that is connected (`Session.run` in the core: an exec
channel beside the shell, a time limit, stdout kept to 256 KB). Both eras of the protocol are answered: `initialize`,
and 2026-07-28's `server/discover` with the version in each request's `_meta`.

An agent is told what the server is for as it starts (`agentInstructions`, MCP's `instructions`): a host the user
names ("use host X to …") is reached with `run_command`, never with `ssh`, which knows nothing of the logins here.
A host is found by the name the user says, not only the sidebar's (`agentMatches`: case, spaces and dashes aside,
else a part only one name has); `list_hosts` names the saved hosts that are not connected too (names only), and a
call for one is told to ask the user to open a tab on it. One reconnecting is waited for, 20 s at most.

An agent loads tools from its own settings only, not from the terminal it runs in, so Settings' switch gives the
server to the agents on this Mac and takes it back (`AgentSetup`): Claude Code by its own `claude mcp add|remove
--scope user` (its file is written by every session of it), Codex's `[mcp_servers.soltz]` in `~/.codex/config.toml`,
and `mcpServers.soltz` in Gemini CLI's `~/.gemini/settings.json`, Antigravity's `~/.gemini/config/mcp_config.json`,
Cursor's `~/.cursor/mcp.json`, `mcp.soltz` (a local command in one list) in OpenCode's
`~/.config/opencode/opencode.json`, and `mcpServers.soltz` in Pi's `~/.pi/agent/mcp.json`, Droid's `~/.factory/mcp.json`,
Windsurf's `~/.codeium/windsurf/mcp_config.json` and Copilot CLI's `~/.copilot/mcp-config.json`, `servers.soltz` in VS
Code's `~/Library/Application Support/Code/User/mcp.json` (`Agent.server`: each agent's own shape). Zed's settings
(JSON with comments) and Continue's (YAML) are not written: Soltz would lose what it cannot read back. Only that entry is written or removed; a file that does not read as its kind is
left alone, and none is made where the agent's own folder is not. The switch does it, and so does each launch
while it is on, for an agent that lacks it (one installed since): an agent that has it is not touched, and a launch
with the switch off touches nothing. Never a test run (`AgentSetupTests` use a home folder of their own).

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
- **Agents**: off unless the user turns it on, and turning it on is what puts it in the agents' settings, its own
  entry only (`AgentSetup`); off takes it out. A Unix socket of mode 600, never a TCP port (a web page reaches
  those). An agent's command goes only to a host with a session connected now: the server opens no connection,
  answers no host-key question and reads nothing from the vault. No command or output of it is logged.
- **Build**: hardened runtime, `--locked` cargo builds, the terminal's library built from Ghostty's source at one
  commit (`ghostty_commit` in `scripts/build-vt.sh`, which builds from nothing else and from no changed checkout).
