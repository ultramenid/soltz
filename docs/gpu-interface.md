# The GPU interface

Soltz's interface is being moved, surface by surface, from SwiftUI and AppKit views onto one GPU canvas per window,
as Zed's GPUI draws Zed and as the terminal (`Packages/SoltzRender`) already draws itself. This file is the plan and
the rules; CLAUDE.md says what is done.

## Why

Measured (`SOLTZ_SCROLL=1`, two seconds of scrolling at the display's rate): the window server spends 42–63% of a
core putting the window together whatever the pane, and as much with the glass made solid (Reduce Transparency), so
it is the number of layers, not the blur. The app's own CPU is 0.6–1.2 s for the two seconds in every pane laid out
by SwiftUI or AppKit, against 0.2–0.3 for the terminal, which draws itself. One canvas is one layer for the window
server, and draws only what changed, in one pass.

## What stays the system's

- The window, its title bar buttons, the menu bar and its menus (`NSMenu`), alerts, open and save panels, Quick
  Look, notifications, the Dock: these are the system's and stay so.
- The glass under the window (`WindowBackdrop`): one `NSGlassEffectView`, under the canvas, which is transparent.
  The cards drawn on it are translucent shapes of the canvas: the glass a card had of its own (its lensing, its
  edge light) is given up, as only the system can draw it.
- Typing: the canvas view is the `NSTextInputClient`, as the terminal's view is: input methods, dead keys and
  dictation reach it the system's way.
- Accessibility: every element that can be read or pressed is an `NSAccessibilityElement` child of the canvas view.

## The toolkit (`Packages/SoltzCanvas`)

- **Renderer**: Metal, shaders compiled at run time from source (as `RenderResources`), one instanced draw call a
  frame in painter's order. An instance is a rounded rectangle (fill, border, corner radius, anti-aliased by its
  distance field), a glyph from the mask atlas in a colour, a glyph or picture from the colour atlas, each cut by
  a clip rectangle. Offscreen rendering into a `CGImage` is the same pass, for tests and captures.
- **Text**: Core Text shapes (`CTLine`, `CTTypesetter`: kerning, ligatures, fallback fonts, emoji, right-to-left),
  the canvas draws: each glyph rasterised once per font, size and quarter-pixel phase into the atlas, without font
  smoothing, as the terminal draws. Wrapping, truncation (tail, middle, head) and line height are the layout's.
- **Scene**: what a frame draws, built from the elements in view only, never from a whole list.
- **Elements**: a retained tree, measured, placed, painted and hit-tested: stacks, padding, fixed and flexible
  frames, text, symbols (SF Symbols rasterised into the colour atlas), shapes, and a virtualised list that makes
  only the rows in view. State changes mark the canvas for a frame; a scroll moves an offset and paints the rows
  now in view.
- **Scrolling**: the trackpad's own deltas, momentum included (the system sends its momentum phase), with the
  rubber band at the ends; the wheel by lines. One frame per pass of the run loop, as the terminal does.
- **Motion**: `Theme.motion`'s spring, stepped by a display link that runs only while something moves.

## Order

Each step is its own change, and the old view stays until the new one has passed every check below:

1. The toolkit: renderer, text, scene, elements, list, scrolling, with unit tests and pixel tests.
2. The lists: the editor's tree, the Files pane.
3. The Find view and the Changes view.
4. The sidebar.
5. The tab strip and the panes' headers.
6. The editor's text, on the canvas's text and the editor's own model.
7. Popups and Settings: forms, fields, buttons.
8. ~~The window as one canvas~~: not done, on purpose (weighed against one canvas a pane, and one a window): the window server's cost of a frame of
   this window is set by what is presented and how often, not by how many layers (some 12 ms a frame whether the
   terminal is one layer or bands). One canvas a window would present the whole window for a spinner, a cursor's
   blink or a hover, where today it is a band or a small surface; it would put the AppKit views that stay (a web
   page, the editor's insertion indicator, fields typed in) under or over all of it, and take from the terminal its
   presenting of changed bands only. Each surface keeps a canvas of its own; out of sight it keeps no drawables.

## Where it is

1. The toolkit: done (`Packages/SoltzCanvas`, some 170 tests). Frames are paced to a display link at 60 (asking the
   display's 120 while the user drives a canvas showed no more frames on the app's glass and cost the window server 4–6
   points, so 60 is the default, `SOLTZ_CANVAS_HZ` the knob); none at rest. Lists draw 300 points beyond what is in sight
   and a scroll moves the drawn picture (`ListElement.overscan`): a third of the frames and 30% less CPU, the window
   server the same (it puts the moved region together every refresh either way).
2. The lists: done. The editor's tree and the Files pane, then the sidebar: 287–308 ms of CPU against 637–658 for two
   seconds of scrolling, the window server level (42–45% against 43–45, at rest some 40).
3. The Find view and the Changes view: done.
4. The sidebar: done (above), captures within half a point and ink within 2%.
5. The strip of tabs and the panes' headers, the editor's bar and tabs, the Files header, the terminal's find bar and
   the transfers card: done. The strip: 203–276 ms against 920–1276.
6. The editor's text: done (`TextCanvas` in CodeEditTextView, the gutter's in CodeEditSourceEditor). It presented in step
   with AppKit's 120 Hz scroll at first, the window server at 49–51% against 33; drawn 300 points beyond what is in sight
   and placed again only near that edge, it takes 503–541 ms against 592–616 with every event taken (the line views took
   130–149 of 240), the window server level. The line views stay for the minimap and the package's own API.
7. Popups and Settings: done for Settings, New host, Log in, Unlock, the New/Rename Group card, Edit host of an SSH host,
   the copy conflict and the quick open's list, on `CardCanvas` (the system's sheet kept for modality, a clear canvas in
   it, the system's text fields over its rows). A card opening keeps the main thread busy 122 ms against 209. The full
   host editor (other kinds of host, some 40 controls) followed in a later round (`HostEditorCard`, its form scrolling):
   opening busy 107–128 ms against 219–229, its first pass 45–71 against 122–159. So did the Files pane's two cards, the
   editor's fields (`EditorFieldStrip`) and the rest of the chrome (`ChromeCanvas`).
   The Markdown preview, not in the first order: done (`MarkdownCanvas`), 275–282 ms of CPU against 1009–1063, the window
   server at 41–44% against 51–52, no event later than 21 ms against 139.

## The rules a step passes before it replaces anything

- Its unit tests and pixel tests pass, and every existing suite: `scripts/test-all.sh`, the app's `swift test`,
  `--smoke`, `scripts/e2e.sh`.
- Its captures, dark and light, read as the old ones did: no feature missing, no text moved by more than a point.
- Every feature of the view it replaces is listed and checked, including keyboard, menus, drag and drop, VoiceOver.
- `SOLTZ_SCROLL=1` shows its pane's CPU and the window server's share lower than before, twice.
- Until all of that held, a surface was behind `SOLTZ_CANVAS` (a launch environment variable) and the shipped app ran
  the old view. Every surface passed and the switch is gone; a new surface follows the same rules behind a switch of
  its own until it passes.
