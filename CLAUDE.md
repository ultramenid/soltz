# Soltz

Native macOS 27+ SSH client: terminals, file transfer, a code editor and web pages. SwiftUI app in `App/`, Rust core in `core/`,
Swift packages in `Packages/`.

## Layout: a sidebar, panes and one strip of tabs

- **Sidebar** (`HomeView`): a tree. Groups are folders of hosts; each host holds its open tabs as a folder holds
  files (`Workspace.sessionRows(of:)`): one row a tab, and a tab of several panes shows its icon as a stack of
  cards (`Theme.stackMost`). Both close and open from their chevron, and from a click on their row; a host's row
  shows its tab as well. A host's chevron lies over its row, not in it (`SidebarCanvas`: a region of its own over the row): in the row a click on it
  would be the row's too, and close what it opened. A closed host stands for the session in it that has the keys:
  the pill is on its row (`mark`), and that session stays the selection though it is among no rows.
  A row has one tap gesture, and tells a second click by the event's count (`NSApp.currentEvent?.clickCount`): no
  `onTapGesture(count: 2)` beside it. A host's second click connects it if it has no tab (`Workspace.open`), a
  session's names it.
  Its search finds a host by its own name or by what it holds (`Workspace.finds`, `HomeView.arrange`): a project's
  name, a session's (`label(of:)`), a live one's row. Under a host found only so, only what was found shows; a host
  or a project found by its own name shows all of its own. Nothing is closed to a search.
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
- **A code editor pane** (`EditorPane.swift`, `TerminalSession.editor`, `EditorPage`; "+" › Editor): a folder's files as a
  tree beside the file open, in CodeEditSourceEditor (native, a text view of its own, tree-sitter colours, on the glass: its theme's
  background is clear, and a clear one is drawn as none). On a host it is a files session showing the editor
  (`duplicate(_:_:editor:)`, `showsFiles` true too): a connection of its own, SFTP for the files, reconnecting and
  reopening as a files pane does; on this Mac it is a session with no shell. Git marks what changed since the last
  commit in the tree (`GitRunner`: this Mac's git, never /usr/bin/git's install prompt, or the host's over
  `Session.run`). ⌘S saves (File › Save); a file this Mac has is
  written in place, so it keeps its mode and a link stays a link. Closing a pane or tab with unsaved files asks
  (`letsUnsavedGo`). Binary and non-UTF-8 files are not opened: writing them back would change them.
  - **The tree is Zed's project panel** (`EditorTreeCanvas`, drawn on the GPU canvas: see "The GPU interface"): each file's icon by its kind, in system symbols
    (`FileIcon`: a whole name, then its ending; folders by what they are called), no chevron. A name is in its git
    colour, Zed's One Dark and One Light (`GitChange.color`), with the letter at the row's end; a folder has the most
    telling change under it (conflict, then a file taken out, an edit, a new one: `rank`). What git leaves out is
    grey (`ignored`, `git ls-files --ignored --directory`), an unchanged name muted. A guide runs down each open
    folder; the file shown is outlined in the tint. ⌥-click opens a file beside the one shown.
  - **The editor's buttons are along its bottom** (`EditorBarCanvas`), as Zed's status bar: the files, the branch and
    the lines changed, as the sidebar's project has them (`LineCount`; a click shows the Changes view) at the left, the file's language, Preview and Wrap at the
    right. The header has the pane's own buttons only.
  - **The bar's branch switches branches** (`EditorPage.askBranch`, `switchBranch`, `parseBranches`): a click lists
    the repository's own branches in a menu at the pointer, the one checked out ticked, and another chosen is
    checked out (`git checkout <name> --`). What is not committed comes along; where git would write over it, it
    switches nothing and the bar says so. Then all is read again (`refresh`): an open file takes the branch's text,
    one with edits keeps them, and the sidebar's project has the branch (`switched`). A remote's branch is not
    listed: it is checked out in a terminal first.
  - **Its files are tabs** (`EditorPage.tabs`, `EditorTabsCanvas`), as Zed's and VS Code's are: a file opened by one click
    is only looked at (`passing`, its name in italics) and the next one takes its tab; typing in it or a second click
    keeps it. A dot is edits not saved, where the pointer finds the button that closes. ⌘W closes the file shown, then
    the pane; the tab used before shows (`used`). ⌥⌘ with an arrow goes to the tab on that side.
  - **What is written under it is read again** (`EditorPage.refresh`, `OpenFile.disk`, `take`): when the pane gets
    the keys, when an agent on its machine stops (`Workspace.agentStopped`) and when the app comes to the front, the
    folders listed, git's word and each open file. A file with no edit of the user's takes the disk's text; one with
    edits keeps them, and ⌘S then asks (Cancel, Overwrite, Reload: `asksAboutDisk`) before it writes over what
    another hand wrote. `loading` keeps such a read from marking the file edited.
  - **Its tabs come back at launch** (`SavedWorkspace.Pane.opened`, `shown`; `EditorPage.reopening`, read by `start`),
    quietly: the keys stay where they were. A tab dragged along the strip takes the place of the one whose middle
    the pointer passed (`move`, `EditorTabsCanvas`): a gesture of the strip's own, not a system drag, which a
    pane's `PaneDrop` would take.
  - **Its text is the terminal's** (`EditorPalette.font`, `SoltzTerminalModel.plainFont`, `TerminalFonts.plain`): the
    font Settings names or the built-in one, at the terminal's size and line height, and drawn without font smoothing
    as the terminal draws (`LineFragmentRenderer.draw`: smoothed, the same font reads heavier). A change in Settings
    reaches the editors open (`Workspace.font`).
  - **A line is drawn once and kept** (`LineFragmentView.updateLayer`, `stale`): AppKit asked every line's layer on
    screen to display again for each step of a scroll, though none had changed (16,000 draws in two seconds); the
    picture is drawn again only when the line is laid out, invalidated, or its scale or appearance change. And text is
    coloured a screen's height ahead of what is seen, in blocks of 8192 characters (`VisibleRangeProvider.ahead`):
    coloured as it came in, each step asked tree-sitter for the line it brought, some 2 ms whatever its length, and the
    line was laid out and drawn twice. The two took the editor's scroll from 2 s of CPU in 2 s to some 0.6. ⌘D
    scrolls as little as brings the next one in.
  - **Code folds as Xcode's and Zed's do** (`LineFoldRibbonView+Draw.swift`): a chevron by a fold's first line while
    the pointer is over the gutter (`GutterView.mouseEntered`), a collapsed one's always, and a hairline down the fold
    under the pointer; a click folds it to a pill on the canvas (`LineFoldPlaceholder.paint`). Not CodeEdit's ribbon of
    nested grey bars, nor its brackets lit in find's yellow, nor a timer at 60 a second for a fade: at rest it draws
    nothing. The gutter's numbers are a colour made per appearance (`SourceEditorConfiguration+Appearance`): one given
    an alpha once kept the appearance it was made in, and the light one's numbers were a dark appearance's white.
    `editor-folds.png`, `editor-folds-light.png` and `editor-folded.png` are the captures.
  - **A line's view is placed by the editor alone** (`LineFragmentView.init`: no constraints of its autoresizing
    mask): with them, each line placed in a scroll changed the Auto Layout engine SwiftUI hosts the editor in, and
    SwiftUI measured the whole editor again, every line's view with it, for each step. And the minimap, which is
    not shown, lays out no lines (`MinimapContentView.layout`). The two were most of a scroll's 40 to 200 ms a step.
  - **A pane's content says its own size** (`ClickObserving.sizeThatFits`: the room it is given). Unanswered,
    SwiftUI asks Auto Layout what the whole pane would fit in each time the SwiftUI inside it changes anything,
    which is each step of a scroll in an editor, a file list or a page: a sixth of the step's time.
  - **What scrolls is drawn on the GPU canvas** (`EditorTreeCanvas`, `EditorFindCanvas`, `ChangesCanvas`, SoltzFilesUI's
    `FileCanvas`; see "The GPU interface"): only the rows in view are painted, in one draw. A SwiftUI lazy stack or
    `List` laid its rows out again for each step of a scroll (0.8 to 1.6 s of CPU for two seconds of it), and the
    AppKit tables after it about twice the canvas's. Where an AppKit view must stay, it is clipped to its bounds
    (`clipsToBounds`): since macOS 14 a view is not, and as a clip view scrolls AppKit marks every unclipped view in it
    for display again (`NSViewHierarchyInvalidateVisibleRect`). A comment being written is the system's text
    view laid over its row (`ChangesCommentText`), its card, icon, prompt and Remove drawn on the canvas; a new one
    takes the keys, and its row grows as it is typed in.
  - **A diff's line is selected as text where it is pressed** (`ChangesCanvasView.mouseDown`, `beginSelection`): a text
    view is put over that side of that row for the click, so a drag, a double click and ⌘C work; it follows a scroll
    while it holds a selection, and goes when empty on a scroll, when its row leaves sight or its file's text changes.
  - **Files are in sight side by side** (`EditorPage.columns`, the editor's own splits): a tab's menu has Open to the
    Side and Show Alone, ⌘\ puts the file used before beside the one shown and ⇧⌘\ shows that one alone. They share
    the width; `current` is the one with the keys (a click in it, `attend`), and a tab shown takes its place. A file
    is in one column at most: its text storage has one view. A file shown by the user takes the keys once its text
    view is made (`claims`, `OpenFile.view`).
  - **Prose wraps and code does not** (`OpenFile.wrapsItself`: Markdown and plain text), until ⌥Z or the bar's
    button says for the pane (`EditorPage.wraps`). The editor's keys are taken in `Workspace.handleKey`
    (`EditorPage.takes`), in no menu: a menu's key is taken from every other pane too, and ⌥Z is a letter there.
  - **A Markdown file is shown as it reads** (⇧⌘V, the eye; `MarkdownCanvas.swift`): Foundation reads it
    (`AttributedString(markdown:)`, GitHub's tables and struck text) and `Markdown.blocks` makes its blocks of it,
    drawn on the GPU canvas a row a block, read and coloured once per text and appearance: no web view. A press on a
    block's text lays a text view of it over the block for selecting, as the Changes view does; a wide code block
    scrolls sideways under the fingers. Tasks' boxes, code coloured by its fence's language, pictures of this
    Mac and the web (a host's are not fetched); a link to a file beside it opens that file here.
  - **The Changes view** (`EditorChanges.swift`, `FileDiff`; the count in the bar, while files are changed): every changed
    file under its name, old text at the left and new at the right, as Zed's split diff. One `git diff -U1000000 HEAD`
    a file gives both sides whole, so the arrows at a run's ends show more of the file (`reveal`, `FileDiff.context`,
    `step`) with nothing asked again. Lines taken out stand beside the lines put in their place and are compared word
    by word (`FileDiff.words`); narrower than `FileDiff.split` the two columns are one, of each change the old lines
    then the new (`FileDiff.unified`); both sides are coloured by the editor's queries (`CodeLanguage.captures(in:)`). Rows
    of all files are one list on the canvas (`ChangesCanvas`, `DiffItem`: a header, a line, a comment, a rule), each
    line's text laid out once a width, every file's diff read as the view opens or is refreshed (`loadDiffs`): read as
    its row came in sight, a file grew under the fingers and the list was made again mid-scroll.
  - **Text is found in the folder's files in the Find view** (⇧⌘F, the bar's magnifier; `EditorFind`,
    `EditorFindView`, `EditorPage.find`), in the file's place as the Changes view is, as Zed's project search: the
    text over what was found, each file under its name with the lines that have it and two round each
    (`git grep -n --heading --break -C2`, `EditorFind.parse`), numbered, coloured as the file is and the text marked
    (`expression`). Aa, a whole word, a pattern; Return and ⇧Return go through the lines found, ⌘Return or a click
    on one opens its file with the cursor there (`open(_:at:)`, `OpenFile.landing`, `land`). It is git's search, on
    a host over the editor's connection: a folder in no repository has none, and a host's answer over 256 KB is
    none. What was found stays while the file is back in sight. ⌘F in a file is the text view's own find.
    Its lines, and the names here and in the quick open, are drawn as the terminal draws (`CodeText`: its font, its
    line height, no font smoothing; SwiftUI's `Text` is always smoothed, and reads heavier).
  - **A file is opened by its name** (⌘P, the bar's second button; `EditorSearch`, `EditorFieldStrip`,
    `EditorSearchResultsCanvas`): typed in the bar, the files git lists (`ls-files`, what it leaves out left out) in a
    card over it, the nearest name first (`matching`).
  - **⌘D selects the next place the selected text is** (`EditorPage.selectingNext`): a cursor takes its word first,
    each press one more cursor to type at; a run begun at a cursor finds whole words only, as VS Code's. Only with the
    keys in the text (`typingView`); from any other pane ⌘D splits. Its companions are VS Code's, in `takes`: ⌘U takes
    the last ⌘D back (`nextSteps`), ⇧⌘L selects every place (`selectingAll`), ⌥⌘↑ and ⌥⌘↓ add a cursor on the line
    above or below, Escape leaves one cursor, and ⌥-click adds one or takes one away (`TextView+Mouse.swift`; ⌥-drag
    is still a box). What is typed, deleted, cut or pasted at several cursors is one step to undo
    (`replaceCharacters(in:with:)`, `insertMultipleString`), cursors that meet are one (`mergeSelections`), the
    filters that indent and close brackets are one cursor's and are left out with several (`shouldApplyMutation`),
    copy with several selections writes them a line each, and a paste of as many lines as cursors gives each its line.
    Cut or copy with nothing selected takes the line. ⇧⌘ with an arrow selects to the line's end in the editor as in a
    field (`handleKey`), not a new pane.
  - **A new file is a text with no file yet** (`newFile`, `OpenFile.untitled`: its path is a name only; the "+"
    after the tabs, ⌥ for a file by name): plain, in a tab, never written to `workspace.json`. ⌘S asks its name in
    the bar (`naming`, `EditorFieldStrip`, `saveNew`): a new file of the folder, its parts plain names (`isNewName`),
    made only where nothing is (`stat`, `createFile`), then saved as any file is.
  `editor.png`, `editor-changes.png`, `editor-markdown.png`, `editor-preview.png`, `editor-search.png` and
  `editor-find.png` are the captures.
- **A web pane** (`WebPane.swift`, `TerminalSession.web`, `WebPage`; "+" › Web on This Mac): Safari's engine in a pane,
  an address field that takes an address or words to search. It reopens at its address. Closing it stops the page
  (`WebPage.close`: sound at once, unloaded after the fade), and it is not dimmed without the keys: an opaque page
  faded lets the glass through. Pages animate at WebKit's 60 fps; nothing can raise that from outside.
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
- **Files and folders from Finder** (`Workspace.openDropped`, `FileDrop`, `PaneDrop`): a folder is an editor on it, files
  an editor on their folder with them open. On the strip or the empty panel that is a new tab; in the outer sixth of
  a pane, a new pane on that side (lit as a host's drag is). In the rest of a pane they are the pane's own: a
  terminal types their paths, a files pane uploads them, a local editor opens the files (a folder still goes beside
  it), and a page takes none. `PaneDrop` is offered them first and hands them on to the view under it
  (`Catcher.under`, `hand`), as AppKit would: never `draggingEnded` to a view that lacks it (NSView has none, and
  the drag then never ends), and a view that does not follow a drag keeps what it said as it entered. On the
  sidebar they are a project of This Mac (`addProjects`, as Add Project… keeps one; a file stands for its folder).
- **A drag held over a tab brings that tab on screen** (`Theme.springLoad`), so the drop can go on to one of its panes.
- **From the keyboard**: ⇧⌘ with an arrow opens a new pane on that side of the active one (the Shell menu; ⌘D and
  ⇧⌘D stay for right and below), and ⇧⌘+ asks what "+" asks (`Workspace.askNewTab`: an AppKit menu over "+", as a
  SwiftUI `Menu` cannot be opened by code). A text field keeps ⇧⌘ with an arrow for its selection (`handleKey`).
  ⌘1 to ⌘8 show that tab of the strip, ⌘9 the last (`Workspace.selectTab(number:)`, Window › Show Tab).
- **Find in a terminal's history** (⌘F, Edit › Find, in place of the system's): a glass capsule over the pane's top
  right (`FindBarCanvas`: the field the system's, over the canvas; `TerminalSession.find`). It finds as typed, newest first, through the scrollback and the screen
  (libghostty-vt's own search, `VTSearch`); Return and ⌘G go on up, ⇧Return and ⇧⌘G back down, Escape closes. The
  match is the terminal's selection, so it is seen and copied as one. `find.png` is the capture.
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
- **What a new pane or tab is to be is asked one way everywhere** (`NewPane.swift`, `Workspace.newChoices`,
  `newTabMenu`): the strip's "+" (a tab; its press opens the menu, as ⇧⌘+ does), a pane's two split buttons (a pane at its right, or below), a host's and a
  project's "+" in the sidebar, and ⇧⌘+ (`newTabMenu`, the same choices as an AppKit menu). The answer is a kind, in
  the place asked from, that machine and that folder: on This Mac a terminal, an editor, a page (no agent: one
  is typed in a terminal); on a host its terminal, an editor and its files, over a session it has connected. Asked
  from an editor pane, the editor's place has New File and Open File… (`inEditor`): a file in that editor, not one
  more editor on its folder. ⌘D and ⇧⌘ with
  an arrow ask nothing: another like the pane with the keys. A new way to open something is a `NewChoice`, not a
  menu of its own.
- **A host's file opens in the editor from its files pane** (Edit With › Soltz Editor, `Workspace.edit(_:from:)`): in an
  editor of that host open on a folder it is in, else a new one beside the pane on the pane's folder, which opens it
  once connected (`duplicate(…, opening:)`, `EditorPage.reopening`).
- **A host's tabs are grouped by project** (`Projects.swift`, `Project`, `SidebarCanvas`, `HomeView.arrange`): a
  project is a git repository's folder on a machine, This Mac or a host, and under its host it is a folder of the
  tabs in it, with its branch and the lines changed at its right, as Zed counts them (`git diff --numstat HEAD`, `parseLines`; files where only new files changed); tabs in no repository follow, as before. It is
  found by asking git where each pane is (`Workspace.refreshProject`: an editor's folder, a local shell's process in
  front, else the shell's own word; `TerminalSession.project`), when a pane gets the keys, when its shell moves, when
  its agent stops and when the app comes to the front, not twice in five seconds. A new pane is in the project known where it
  opens from the start (`knownProject`, in `add(_:_:in:)`), so its row does not come in at the end of its host's and
  then move into the project's when git answers. One kept by hand stays with no tab
  in it (its menu's Keep in Sidebar, and Remove from Sidebar; This Mac's menu has Add Project…; `Workspace.pinned`, in UserDefaults as the
  closed rows are). One kept by hand may be a folder in no repository (`isRepository` false, a folder's icon, no
  branch or count): a pane in no repository is in the kept folder it is in (`keptFolder`). A project's menu is the work there: a terminal, an editor, its changes, a page on a port.
  No worktrees are made: an agent that wants one makes its own, and it shows as a project of its own. A terminal
  opened in a host's project starts in its folder (`openTerminal`, `duplicate(in:)`, `connect(to:in:)`).
  - **What an agent changed is a click away** (`Workspace.review`): Review Changes in its project's menu opens the Changes view of an editor on that project beside it (one open
    already is shown). The editor remembers whose changes they are (`EditorPage.reviewed`).
  - **Comments go back to the agent** (`ReviewComment`, `EditorPage.comment`, `sendComments`, `Workspace.tell`): a
    click on a new line's number in the Changes view begins a comment under it; Send to Agent types them all, each by
    file and line, into the agent's terminal as one bracketed paste with no Return, control characters left out. With
    no agent's pane in the project they are kept and the bar says so. `editor-comment.png` is the capture.
  - **A dev server is a page beside its pane** (`TerminalSession.ports`, `Workspace.ports(onTTY:)`, `preview`): the
    TCP ports the processes of a local pane's terminal listen on (`ps -t`, `lsof`), asked with the project; a globe and `:3000`
    in the pane's header (nothing else of the project is there), and Open Preview in the project's menu, open a web pane on it at the pane's right. This
    Mac only: a host's port is not reachable without a forward. A port the system gave out itself (49152 and up,
    `parsePorts`) is none: an agent listens on one for its own tools. A number in the header is `Text(verbatim:)`:
    in a key of words it is grouped as the region writes thousands, and a port read `:53.750`.
- **The agents that need the user are listed over the hosts** (`Workspace.needing`, `told`, the Needs You rows of `SidebarCanvas` in
  `HomeView`): the tree is in the order of places, this is in the order of who waits. It is the panes of
  `noticed`, one asking before one that stopped, the longest waiting first, each with what its agent said; a click
  shows the pane, and Window › Show Next Agent (⇧⌘U, `showNeeding`) the first of them. A pane leaves it as it leaves
  the Dock's count. Not there in a test run unless the test notifies (`notify`), nor for an agent in a live session
  that is not open here.
- **A session has the name the user gives it** (`TerminalSession.name`, `Workspace.rename`, `label(of:)`): a double
  click on its sidebar row, or Rename in the row's menu, turns the title into a field (`Workspace.renaming`). The
  name is this Mac's (`workspace.json`), shown on the row, the tab and the pane; a blank one gives the session back
  the title its shell sets.
- **A terminal pane's header has its id before its title** (`TerminalSession.shortID`, `PaneHeaderCanvas`): the first four
  letters of the session's id, the pane's for good (`workspace.json` keeps the id), for the user to say to an agent.
  The panes' socket takes it for the pane (`Workspace.localPane`: the id whole, or four letters and more that begin
  one local pane's alone), so it reaches no more than the whole id does.
- **A shell's own title is called by its folder** (`TerminalSession.titleFolder`, `Workspace.label(of:)`):
  `user@host:~/a/b` is `b` on the row, the tab and the pane; a remote one's tab has its host before it, as a files
  tab has. Any other title is shown as it is.
- **Tabs that do not fit the strip shorten their titles first** (`Theme.tabTitle`, `tabTitleShort`; the tab shown
  keeps its full title), then scroll, fading at an end tabs are hidden beyond (`TabStripCanvas`, `Theme.tabFade`), and have their full
  titles back whenever those fit the room the bar's row leaves the strip (`TabStripRow`: the row's width less what
  the rest of it takes at its least; SwiftUI's proposals to the strip were its own width again as often as the room).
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
  (`GroupSheetCanvas`), not an alert with a text field. The system's grey panel and dimming are hidden as they are
  created (see `SheetCards.init`); hiding them any later flickers. The dimming a popup has is ours: it fades in and
  out with the card.
- **A popup's title is in the card** (`Theme.title`, top left), not a navigation or title bar. No new windows:
  Settings is a card too (`SettingsSheetCanvas`).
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
  - A pane's glass card is `PaneCard`'s, round its content, never in it: an editor's, a page's and a files pane's
    content keeps its size while the pane glides (`ClickObserving`), and a card inside it waited, then jumped to the
    new size. `files-closing-beside.png` is the film.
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
  - Text does not change weight or colour inside an animation (`.animation(nil, value:)`): SwiftUI
    draws such text again on the CPU for every frame and waits on the window server each time.
  - Nothing animates for as long as a state lasts (the agent's mark breathed once, in Core Animation, and cost the
    window server a third of a core while it did), and the system's slide of a sheet is skipped (`SheetCards.init`): the sheet is clear, so only the wait was seen.
  - What confirms something done is over in a third of a second, as Rex's is: a light across the selection that was
    copied (`TerminalSurface.shine`, `TerminalRenderer.shine`: the view draws frames for as long as it crosses and
    none after), and one bounce of an agent's mark as it starts or stops asking (`AgentMark`). Neither under Reduce
    Motion.
- **Form inputs**: a card's form is the canvas's (`CanvasForm`, `CardCanvas`): its rows, labels and controls drawn,
  each field a borderless system text field over its row (`cardField`, a secure one for a secret): label left, value
  typed at the right, no box. A form taller than its card scrolls between the title and the Pills
  (`FormScroller`), and brings a field into sight as it takes the keys. Never SwiftUI's `.roundedBorder`: it paints a
  black box on the glass.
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

How each kind of pane keeps up with a scroll, and what it costs, is a run of its own, a minute, no captures
(`scrolls`, `scrolling` in `Snapshot.swift`):

```sh
SOLTZ_SCROLL=1 build/test.noindex/SoltzTest.app/Contents/MacOS/Soltz --snapshot "$PWD/build/snapshots"
```

Two seconds of scroll events at the display's rate into a terminal with history, an editor on a file of 3000 lines,
its tree, a Markdown preview, the Changes view, the Find view, a files pane and a page. For each: the main thread's
passes, how many of the events came in time and how late, the CPU the app used and the window server's share of a
core meanwhile, and the CPU of the two seconds after, which is next to none: nothing a scroll starts goes on once it
is over. The events have a trackpad's phases, but for the editor's text and the file list: an AppKit scroll view
follows a gesture by itself, off the queue, and takes only events without. A pass is under a frame and the events
all come, late by a few ms. Passes of 20 ms and more,
and events left over, are a scroll that lags. Every other window's work is in the window server's number, and the
passes vary with it: run it twice.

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

## The code editor

**Its languages** (`Packages/SoltzLanguages`): CodeEditSourceEditor and CodeEditTextView are carried
in `Packages/` (MIT; NOTICE.md lists what was changed: Command Line Tools cannot run their SwiftLint plugin or
SwiftUI's macros). Their languages package, CodeEditLanguages, has no licence, so `SoltzLanguages` answers in its
place, written here: 46 grammars and their highlight queries from TreeSitterLanguages (MIT) at one commit, and 15
more each from its own repository at one commit and checksum (`outside` in the script; `owner/repo:folder` for one of
a repository's several, tree-sitter-php's `php_only`), fetched and checked by `scripts/fetch-grammars.sh`
(`bundle-app.sh` runs it; so must whoever builds `App/` in a new clone), not depended on as a package (its Runestone
and tree-sitter both have a target `TreeSitter`). A language is added in both lists, the script's and
`Package.swift`'s. Grammars are most of the app's size: SQL's alone is 11 MB; C#'s, Kotlin's, Objective-C's, OCaml's
and Perl's some 5 each. Of the archive only Fish (Unlicense) and the grammars only ever injected (Comment, JSDoc,
Regex, MarkdownInline) are left out. Neovim's `#lua-match?` is rewritten to `#match?`: SwiftTreeSitter lets every
match through a rule it does not know. A file with no grammar here is coloured as the closest one
(`CodeLanguage.detect`): `.env` and ignore files as shell, Less as SCSS, Jinja and Nunjucks as Twig.
- **One language inside another is coloured as itself** (`Sources/SoltzLanguages/Injections/`, written here, not
  fetched: the archive's are in the old form, `@javascript`, which SwiftTreeSitter does not read): a page's script
  and style by its `lang` or `type` (HTML, Vue, Svelte, Astro, Blade), Vue's `{{ }}` and directives, Svelte's and
  Astro's braces, Blade's `{{ }}` and `@php` (`phponly`, PHP with no `<?php`), the page round PHP, Twig, EJS, ERB and
  Liquid, a Markdown fence's language, and JavaScript's tagged templates (`` css`…` ``). They go in the language's own
  query (`TreeSitterModel.query`, falling back to the highlights alone if they do not compile), which is how
  CodeEditSourceEditor reads them (`additionalHighlights`). Its injection search resolves the query's predicates
  (`TreeSitterState.injectedLanguagesFrom`): unresolved, every rule matched and a script was each language at once.
  A name is found as people write it (`CodeLanguage.named`: `ts`, `shell`). `editor-web.png` is the capture.

## The GPU interface

The interface is drawn on GPU canvases, one a surface (`Packages/SoltzCanvas`; `docs/gpu-interface.md` is the plan and
the rules a surface passed before it replaced the old one: every suite, captures read as before in dark and light within
half a point and a few percent of ink, every feature checked, the scroll measured lower). Every surface below replaced its
SwiftUI or AppKit view, which is gone; each has a smoke check (`canvas…` in `Smoke*Canvas.swift`) that uses it as a user
does. For two seconds of scrolling, old against canvas, on a quiet machine (the window server at some 40% at rest):
- **Lists**: the editor's tree (`EditorTreeCanvas`), the Files pane (SoltzFilesUI's `FileCanvas`), the Find view
  (`EditorFindCanvas`) and the Changes view (`ChangesCanvas`), half the CPU of the AppKit lists, every event taken; the
  sidebar (`SidebarCanvas`), 287–308 ms of CPU against 637–658, the window server level; the strip of tabs
  (`TabStripCanvas`), 203–276 against 920–1276. They draw rows 300 points beyond what is in sight and a scroll moves the
  drawn picture (`ListElement.overscan`; `SOLTZ_OVERSCAN=0` turns it off): a third of the frames.
- **The Markdown preview** (`MarkdownCanvas`): 275–282 ms of CPU against 1009–1063, the window server at 41–44% against
  51–52, and no event later than 21 ms against 139 (SwiftUI re-parsed the file and re-coloured each code block as it
  scrolled into view).
- **The editor's text** (`TextCanvas` in CodeEditTextView, the gutter's in CodeEditSourceEditor): drawn 300 points beyond
  what is in sight and placed again only near that edge; 503–541 ms of CPU against 592–616 with every event taken (the
  line views took 130–149 of 240), the window server level. The line views remain for the minimap and the carried
  package's own API. What is in sight is the clip view's (`canvasVisible`, `GutterView.canvasSight`), not AppKit's
  `visibleRect`: while a rubber band held the clip view past the top or the end that was empty one pass in two, and the canvases
  were placed at no height and back, the text blinking out and the numbers squashed (`SOLTZ_BOUNCE=1 … --snapshot`
  checks it and films `bounce.png`). The gutter retries its first placement three passes at most: unbounded, an editor
  in a tab not shown took a core.
- **The chrome**: the panes' headers (`PaneHeaderCanvas`, `WebHeaderCanvas`, `FilesHeaderCanvas`, SoltzFilesUI's
  `FileHeaderCanvas`), the editor's bar and tabs (`EditorBarCanvas`, `EditorTabsCanvas`), the editor's fields (`EditorFieldStrip`: the Find view's top and its note, the bar's quick open and a new file's name; the system's text field over the canvas), the terminal's find bar
  (`FindBarCanvas`) and the transfers card (`TransfersCanvas`, a frame at most every 50 ms and none for a tick that
  changes no pixel). A pane maximizing keeps the main thread busy 105 ms of its half second against 263.
- **Popups** (`CardCanvas`: the system's sheet kept for its modality, a clear canvas in it, the system's text fields
  over its rows, Pills for the actions): Settings, New host, Log in, Unlock, the New/Rename Group card, Edit host of every
  kind (`EditHostCard` for SSH, `HostEditorCard` for the rest, its form scrolling: opening busy 107–128 ms against 219–229,
  its first pass 45–71 against 122–159), the copy conflict (`ConflictCanvas`, handed to SoltzFilesUI's
  `transferConflicts(_:card:)`), the Files pane's Search Subfolders… and Permissions… (`FilesCardsCanvas`, handed to
  `FilePaneView` as `cards`), and the quick open's list. A card opening: 122 ms busy against 209, its first pass 61
  against 115.
- **What is left of the window's chrome** (`ChromeCanvas`: `PaneStateCanvas`, `EmptyHintCanvas`, `NewTabCanvas`,
  `StatusCanvas`, `MinimizedCapsuleCanvas`, `HomeFooterCanvas`, `Spinner`): a pane's connecting or ended capsule (its spinner 8 frames a
  second, only while its pane is seen), the empty window's hint, the strip's "+" and the session's status, a minimized
  pane's capsule and the sidebar's footer. Nothing of it draws at rest.
Still SwiftUI or AppKit: the window, the glass, menus, alerts and panels (the system's, on purpose), web pages
(WebKit), and the terminal (its own Metal renderer, `Packages/SoltzRender`). SoltzHostsUI's `HostEditor` remains for its own `HostsView`, which the app does not show.

- **Frames are paced to the window server** (`CanvasView`): a frame owed is drawn at the next tick of a display link
  pinned to 60 a second, running only while frames are owed (nothing at rest), the first after a pause at once, two at
  most in flight, none waiting in `nextDrawable` on the main thread. Unpaced, the canvases presented some 80 a second,
  unevenly, and the window server paid 8 points more for frames it never showed; a link at the display's 120 was no
  better. A frame is never drawn sooner than a 60th after the last (a link stopped at its first idle tick let the next
  ask draw at once, one frame for each of the scroll's 120 events: the cap held only on paper). ProMotion: while the
  user drives a canvas (a trackpad's scroll and its momentum, a drag) it may ask for the display's rate
  (`CanvasView.maxRate`, `SOLTZ_CANVAS_HZ`: unset 60, empty the display's, a number that), but on the app's glass the
  window server shows at most 60 a second whatever is drawn, and 120 only made the gaps uneven and cost it 4–6 points;
  60 is the default. `displayNow()` is not paced (the editor's text follows AppKit's scroll with it).
- **Colours**: in Display P3 (`CanvasColor` converts through it; the layer is P3), each resolved once per appearance
  and kept (`ResolvedColors`: converting every semantic colour on every call was most of a frame's paint). Text that
  was SwiftUI's on the glass is drawn at `CanvasInk.swiftUI(...)` of its colour's strength, and a coloured mark at
  `CanvasInk.onGlass(...)` (the glass's vibrancy brightens SwiftUI's colours there; measured from the captures,
  `CanvasInkTests`). A system colour given an alpha (`withAlphaComponent`) is frozen in the appearance it was made in:
  make such colours in paint, or as a dynamic colour.
- **Text in a row advances by `TextLayout.advance(scale:)`**, its width rounded up to the pixel as SwiftUI places one
  Text after another; `size` (rounded to the point) is for boxes. Advanced by `size`, a bar drifted half a point a word.

- **The toolkit**: `CanvasRenderer` (Metal, one instanced draw call a frame in order: rounded rectangles by their
  distance field with a border, glyphs from a mask atlas or a colour one, each cut to its clip; `image(...)` draws the
  same into a picture for tests and captures), `GlyphCache` (each glyph once per font, size, scale, quarter of a pixel
  and smoothing; SF Symbols, drawn in an opaque colour so the mask is the shape's whole coverage), `TextLayout` (Core
  Text shapes, wraps, truncates; a line's height and baseline rounded up as AppKit's text system rounds them, so text
  sits where a label's does), `Scene`, `CanvasView` (one `CAMetalLayer`, a frame once a pass of the run loop when one
  is owed, two at most in flight and a 60th of a second apart: the window server puts the window on its glass some 60
  times a second, and frames drawn faster cost it more and waited on the main thread for a drawable; at the display
  link's refresh instead, each waited 26 ms for its drawable), `Element` and
  `ListElement` (only the rows in view painted; the trackpad's deltas and momentum, a rubber band, a wheel by rows,
  hover that follows a scroll and the real pointer, clicks, a menu, a tip by the point in a row, VoiceOver's rows), regions in a row (`RowRegion`, `RegionsElement`), rows of their own heights, form controls (`Controls.swift`, `Form.swift`), `Spring`, drops. Some 146 tests, pixel tests among them.
- **Colours are resolved in the plain appearance** (`CanvasView.scene`): in the glass a view's appearance is vibrant,
  its label greys opaque values the window server blends lighter or darker, which a canvas cannot. To read as AppKit
  draws them there, a label's grey text is drawn at `PaintContext.onGlass` of its strength (measured against AppKit's
  ink: 0.617 in dark, 0.912 in light); symbols and coloured text as they are.
- **Text is smoothed as AppKit draws a label** (its stems darkened: light on dark in the dark appearance, dark on light
  in the light), and code is not (`smoothed: false`), as the terminal and editor draw it. Unsmoothed, labels had three
  quarters of AppKit's ink.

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
  seconds and prints the frames presented and skipped, and the bands presented; `--scroll` fills a long history and
  scrolls it two seconds at the display's rate, printing each event's lateness and the main thread's passes; `--glass 3`
  puts the terminal on a card over three clear glasses, as the app's window has it).
- **The view draws on output, with no display link** (`TerminalSurface.owe`): at once, or after what is left of the
  least time between frames since the last (`least`): the display's rate (120 Hz on ProMotion) for a second after
  the user typed, scrolled or selected in a pane with the keys (`attend`), while scrolling, and while a picture
  plays (an image changed, `brisk`); a twentieth otherwise: an agent printing on its own is drawn twenty times a
  second at most. A key typed while a frame waits at a twentieth brings it forward, so its echo is not held back.
  Frames come only with output, so the display's rate costs nothing while nothing is printed. A display link that ran only for the frames owed still
  woke the process nine times for each. The wheel's events of one pass of the run loop are one frame (`oweOnce`): with a
  frame drawn for each event a second of scrolling ended a third of a second behind the fingers. And no frame waits in
  `nextDrawable` on the main thread (`TerminalSurface.flying`, `due(after:inFlight:)`): two frames at most are in
  flight, known by their drawables' presented handlers (one count a frame, not a band), and a frame owed meanwhile is
  drawn of what is latest when one lands, or after a tenth of a second. On the app's glass the window server shows 60
  a second, and a frame waited 15.5 ms of its 16.7 for a drawable: 1.85 s of a 2 s scroll with the main thread
  blocked, so anything else on it (SwiftUI) put frames past the window server's deadline, which was the stutter.
  Paced so, events came 0.1 to 3 ms late at the middle against 13 to 33. One frame in flight halves the rate (a frame
  is said to be shown two of the window server's frames after it is handed over); a timer at a 60th beats against
  the window server (a third of the gaps 25 ms). A scroll is drawn at 60 frames a second
  on such a display, and that is the window server's: it takes some 12 ms to put a frame of this window on its glass,
  whether the terminal is in bands or one layer, with two buffers or three, with a display link asking for 120 or
  none. Presented out of step with the display (`displaySyncEnabled` off) it is 85, and the window server's share
  goes from 40% of a core to 55 for as long as the fingers move: not taken. Nothing is drawn for a pane not shown (`isShown`), a window covered, or a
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
- **Images** (the kitty graphics protocol, what terminal-browser draws its pages with): the library keeps them (320 MB,
  Ghostty's default, `keepImages`) and places them (`VTFrame.images`, read only when the library's generation of the
  list changes); the renderer keeps a texture per image on screen by its generation (`needsPixels`, `upload`, its
  pixels read with the terminal held) and draws them in the library's order (under the backgrounds, between them and
  the text, over it). A local shell's programs may send them in shared memory (`allowSharedMemoryImages`,
  `Workspace.openLocal`), a host's never: it would be naming this Mac's. terminal-browser on an animated page in the
  demo: some 110 frames a second sent, 100 drawn, 14% of a core. PNG (`kitten icat`) is decoded by the system's ImageIO
  into the library's memory (`pngDecoder`, set once for the process before the first terminal); kitty animations play
  from the frame drawn (`playImages`), which asks for one more frame when the next is due and none while nothing plays.
  Its `--split`, and an agent's `open`, need a Soltz adapter on terminal-browser's side; typed in a pane it
  opens there. `SoltzRenderDemo --shot … --bytes … --grid 100x36` draws recorded output, images too.
- **Not there, that the engine before it had**: a click on a URL that is plain text (only a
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

**Agents reach each other's panes** (`Workspace.agentPaneCall` in `PaneControl.swift`, `agentPaneTools`): five more
tools of the same server, while Settings' "Let Programs Open Panes" is on as well (listed either way, as an agent keeps
the list for an hour; refused with what to turn on). `list_panes` (id, title, folder, what is in front, the caller's
own marked), `read_pane` (the end of its text), `send_to_pane` (typed as the socket's `sendText` types, then Return a
moment after: an agent takes one that comes with the paste for a line of it), `open_pane` (beside the caller's own
pane: a shell typed a line, which stays when it ends; with a `path` an editor on that folder or file of this Mac, as
one dropped from Finder; with an `address` a page) and `close_pane`. A pane is named by its header's id (`shortID`),
and they are the socket's panes: local terminals in a tab. This Mac's editors and pages (`macPanes`) are listed and
closed too, an editor with unsaved files only if the user lets it go, and are never read or typed into. The caller's pane is the one its end of the
connection runs under (`LineServer` gives each line its peer's pid, `LOCAL_PEERPID`; `localPane(ofProcess:)`), and is
neither typed into nor closed by itself. What goes to a pane with an agent in it begins with whose it is
(`[From the agent in Soltz pane …, not from the user.`): an agent reads what is typed to it as the user's word.

Check a change with `sh scripts/e2e.sh` (its Agents step sends a tool call through `nc -U` to the throwaway sshd).

**terminal-browser opens panes** (`PaneControl.swift`): the app answers terminal-browser's own terminal socket protocol
(its README, "Implementing the API in your terminal"; what the client checks of each answer is `RESULTS` in its
`shared/src/terminal-socket.ts`, copied into `PaneControlTests`) on `terminal-browser.sock` in the data folder, for as
long as it runs: one request a connection, `{id, method, params, caller}` in, `{id, result}` or `{id, error: {message}}`
out, then it hangs up. Every local shell is told of it in `TERMINAL_BROWSER_TERMINAL_SOCKET`, set once at launch, and
it is always answered: given a socket nothing answers, terminal-browser does not open at all, even in its own pane.
A socket that cannot be made (a data folder deeper than a socket's 104 bytes allow, as a harness run's temporary one
is) takes the variable back, and says so only to a user who turned the switch on: an alert at every launch kept the
snapshot harness from finding its window.
While Settings' "Let Programs Open Panes" is off (`SettingsKey.paneControl`, the default; `Workspace.panesAllowed`),
`hello` names no method, so terminal-browser opens in its own pane and splits none, and every other method is
refused. On, it names them all: `getCurrentPane` (by the tty, else by the caller's ancestors' ttys), `split` (a new
local shell beside the pane, in the caller's folder, typed `exec` and the command quoted, so the pane closes with it;
`size` is its share of the two), `listPanes` (tty and the command in front), `neighbor`, `sendText` (lines as one
bracketed paste, as terminal-browser's own terminals send them), `pasteKey` (0x16) and `focusPane`. Only local terminal
panes in a tab are listed or acted on: never a host's session, a files pane or a floating one. Its listener is the
agents' (`LineServer`). Every launch also sets `TERM_PROGRAM=soltz` and `TERM_PROGRAM_VERSION`, and takes away what
another terminal Soltz was started from left there (`foreignTerminal`: `TMUX`, `REX_BLOCK` and the like), so a program
here does not drive that one. A pane's tty is its process in front's (`TerminalSession.tty`). tmux started in a pane
has the socket too, and terminal-browser in it finds no pane of its own (tmux's pty is no pane's): it opens in place,
and its `--split` says it cannot tell which pane it is in.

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
- **Editor**: what is typed to a host's shell for git is each word single-quoted (`GitRunner.quoted`), a file name
  from the host one word whatever is in it. Nothing is written that was not read whole as UTF-8 text. A folder's own
  git config runs nothing: every call takes no lock, runs no file system monitor or hook and goes into no submodule
  (`GitRunner.safe`), a diff runs no external diff or textconv, and a repository whose own config names a filter is
  not asked at all (`GitRunner.namesFilter`: by `--show-scope`, so Git LFS's in the user's own config still works).
  A branch is checked out by the same rules (`switchBranch`: no hook, and none at all where a filter is named), and
  only by a name git itself listed, never one with a dash first.
- **Web**: a page loads the web's schemes only; of the rest, only mailto: is handed on, and only for a link the user
  clicked in the page itself (`WebPage.webView(_:decidePolicyFor:)`): a script or a frame launches no app.
- **Test harnesses** (`--smoke`, `--e2e`, `--snapshot`) are never in `build/Soltz.app`.
- **Channels**: every channel a server tries to open that was not asked for is refused (`refuse` in `client.rs`).
- **Agents**: off unless the user turns it on, and turning it on is what puts it in the agents' settings, its own
  entry only (`AgentSetup`); off takes it out. A Unix socket of mode 600, never a TCP port (a web page reaches
  those). An agent's command goes only to a host with a session connected now: the server opens no connection,
  answers no host-key question and reads nothing from the vault. No command or output of it is logged. Its pane
  tools are the Panes rule's: under that switch too, local terminal panes only, only what prints typed (no escape,
  so nothing ends the paste early), and a message to an agent says it is an agent's.
- **Panes**: off unless the user turns it on (the socket then answers only `hello`, with no method). A Unix socket of mode 600 before it listens, a peer of another user hung
  up on (`getpeereid`, which is why `LineServer` is plain sockets and not Network's), never a TCP port. A program
  reaches local terminal panes only: a host's session (one with `args` or a saved host, connecting or not), a files
  pane and a floating one are "no such pane". A command split into a pane has no NUL or line's end, each word
  single-quoted.
- **Build**: hardened runtime, `--locked` cargo builds, the terminal's library built from Ghostty's source at one
  commit (`ghostty_commit` in `scripts/build-vt.sh`, which builds from nothing else and from no changed checkout).
