// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import QuartzCore
import SoltzVT

/// A terminal on screen: the state (`VTTerminal`), its renderer and a Metal layer. It never runs a process: bytes
/// come in through `feed`, keys and the terminal's own answers go out through `onInput`.
///
/// It draws when there is something to draw and at no other time: output marks it as owing a frame, and the frame is
/// drawn at once unless one was drawn within the last `frame`, when it waits out the rest of that. No display link:
/// one that ran only for the frames owed still woke the process nine times for each (105 wakeups a second for a
/// spinner's twelve frames, against 3 without it). A terminal nothing is printed in costs nothing.
@MainActor
public final class TerminalSurface: NSView {
    /// The terminal, which the thread that feeds it and the main thread that draws it take in turn.
    final class Shared: @unchecked Sendable {
        let lock = NSLock()
        let terminal: VTTerminal
        /// The main thread has been told there is output and has not come for it yet: it is told once, not per read.
        var told = false
        /// What the terminal answered its program while it was held, and where answers go.
        private var replies: [Data] = []
        var send: (@Sendable (Data) -> Void)?

        init(_ terminal: VTTerminal) {
            self.terminal = terminal
            terminal.onReply = { [unowned self] in replies.append($0) }
        }

        /// The terminal, the caller's alone for as long as `body` runs. What it answers meanwhile goes out once it is
        /// free again: a program that asks and never reads would otherwise hold the lock, with whoever sends for it,
        /// against the thread that draws.
        func with<T>(_ body: (VTTerminal) -> T) -> T {
            lock.lock()
            let result = body(terminal)
            let (answers, send) = (replies, send)
            replies.removeAll()
            lock.unlock()
            for answer in answers { send?(answer) }
            return result
        }
    }

    let shared: Shared
    /// What the keyboard and the pointer keep between events (`TerminalSurface+Keys`, `TerminalSurface+Mouse`).
    let keys = KeyState()
    let pointer = PointerState()
    private let state: VTFrame
    /// The layers the picture is drawn in, a band of `band` lines each from the top, the last down to the view's
    /// bottom. A frame presents the bands its changed lines are in and leaves the others showing what they have: the
    /// window server puts over the glass again only what was presented, and a spinner's line is a band, not the pane.
    /// Eight lines: an agent's live region (its spinner, its box, its status) is in one or two, and a frame of every
    /// line is still a handful of drawables to present, not one for each few lines.
    private var bands: [CAMetalLayer] = []
    static let band = 8
    private var fontName: String?
    private var pointSize, lineHeight: CGFloat
    private(set) var renderer: TerminalRenderer?
    private(set) var scale: CGFloat = 0
    /// The least time between two frames: output faster than this is drawn together. `frame` while the user works in
    /// the pane, `idle` while a program prints on its own: an agent's spinner and a build's lines are as readable at
    /// twenty frames a second, and each frame is the whole pane put over the glass again by the window server.
    private static let frame: TimeInterval = 1 / 60, idle: TimeInterval = 1 / 20
    /// How long after the user typed, scrolled or selected in it a pane with the keys keeps to `frame`.
    private static let attention: TimeInterval = 1
    private var owed = true, whole = true
    private var drawn: TimeInterval = 0
    /// When the frame owed is to be drawn, if it waits for its time.
    private var due: TimeInterval?
    /// Until when frames come at the display's own rate, not `frame`'s: the user is scrolling (`brisk`).
    private var briskUntil: TimeInterval = 0
    /// When the user last typed, scrolled or selected here (`attend`).
    private var attended = -TimeInterval.infinity
    /// How long a program's unfinished frame is waited for, and since when one is (Ghostty's `sync_reset_ms`).
    private static let patience: TimeInterval = 1
    private var held: TimeInterval?
    /// The cell's size the terminal was last told.
    private var sized = CGSize.zero
    private var watching: [NSObjectProtocol] = []
    /// How long the cursor is shown, then hidden (Ghostty's), whether it is shown now, and what keeps the time.
    private static let blink: TimeInterval = 0.6
    private var lit = true
    private var timer: Timer?
    /// How long the light takes across a selection that was copied, and since when one is on its way.
    private static let shineFor: TimeInterval = 0.3
    private var shining: TimeInterval?
    /// The keys come here: the view is the one typed in, in the window typed in.
    public private(set) var hasKeys = false
    private var shown: VTCursor?

    /// Keys typed and what the terminal answers its program. The answers come on the thread that calls `feed`.
    public var onInput: (@Sendable (Data) -> Void)? {
        didSet { shared.lock.withLock { shared.send = onInput } }
    }
    /// The grid changed with the view's size: columns, rows, and the pixels they take.
    public var onResize: (@Sendable (_ columns: Int, _ rows: Int, _ width: Int, _ height: Int) -> Void)?
    public private(set) var columns = 80, rows = 24
    /// Whether its pane is on screen. One that is not draws nothing, whatever its program prints, until it is again.
    public var isShown = true { didSet { if isShown, !oldValue { owe() } } }
    /// How many frames it has drawn, how many it was owed and did not, their picture being the one on screen
    /// already, and how many bands the frames drawn presented: what a measurement of it counts.
    public private(set) var framesDrawn = 0, framesSkipped = 0, bandsPresented = 0

    /// The keys came (true) or went.
    public var onFocusChange: ((Bool) -> Void)?
    /// A link was clicked with Command held: http, https or mailto, and no other.
    public var onLink: ((URL) -> Void)? {
        get { pointer.onLink }
        set { pointer.onLink = newValue }
    }
    /// What selected text is drawn in and on; nil is the terminal's own two colours changing places.
    public var selection: (background: VTColor, text: VTColor)? {
        didSet {
            renderer?.selection = selection
            owe(whole: true)
        }
    }

    /// `fontName` is a font's or a family's, nil the built-in one; `lineHeight` how many of the font's own a line is high.
    public init?(fontName: String? = nil, pointSize: CGFloat = 13, lineHeight: CGFloat = 1) {
        guard let terminal = VTTerminal(columns: 80, rows: 24), let state = VTFrame() else { return nil }
        (shared, self.state, self.fontName, self.pointSize, self.lineHeight) = (Shared(terminal), state, fontName, pointSize, lineHeight)
        super.init(frame: .zero)
        wantsLayer = true
        layer = CALayer() // holds the bands, and draws nothing of its own
        registerForDraggedTypes([.fileURL, .string])
    }

    @available(*, unavailable) public required init?(coder _: NSCoder) { nil }

    /// Output of the program in the terminal. From any thread; it returns when the terminal has taken the bytes.
    public nonisolated func feed(_ data: Data) {
        let tell = shared.with { terminal in
            terminal.write(data)
            defer { shared.told = true }
            return !shared.told
        }
        if tell { DispatchQueue.main.async { [weak self] in self?.owe() } }
    }

    /// The terminal, the caller's alone for as long as `body` runs. Never to call `feed` from.
    public func withTerminal<T>(_ body: (VTTerminal) -> T) -> T { shared.with(body) }

    /// Another font, size or line height: the grid is fitted to the view again, and its program told.
    public func setFont(name: String?, pointSize: CGFloat, lineHeight: CGFloat) {
        guard (name, pointSize, lineHeight) != (fontName, self.pointSize, self.lineHeight) else { return }
        (fontName, self.pointSize, self.lineHeight) = (name, pointSize, lineHeight)
        renderer = nil
        fit()
    }

    /// The cell under a point of the view: row 0 is the top line. Outside the grid it is the nearest cell.
    func cell(at point: NSPoint) -> (column: Int, row: Int) {
        guard let cell = renderer?.cell, scale > 0 else { return (0, 0) }
        let (x, y) = (point.x * scale, (isFlipped ? point.y : bounds.height - point.y) * scale)
        return (min(max(0, Int(x / cell.width)), columns - 1), min(max(0, Int(y / cell.height)), rows - 1))
    }

    /// A frame is owed: drawn now, or when the least time between two frames is up. `whole` when every line has to be
    /// put together again.
    func owe(whole: Bool = false) {
        owed = true
        if whole { self.whole = true }
        // Unseen, the frame stays owed: `isShown`, the window coming back and the view's return to it all ask again.
        guard isShown, window?.occlusionState.contains(.visible) == true else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let at = drawn + Self.least(now: now, brisk: briskUntil, attended: hasKeys ? attended : nil,
                                    display: window?.screen?.maximumFramesPerSecond ?? 60)
        if at <= now { return pay() }
        // One waiting already, for no later: a key typed in a pane drawn at `idle` has its echo drawn at `frame`.
        if let due, due <= at { return }
        due = at
        DispatchQueue.main.asyncAfter(deadline: .now() + (at - now)) { [weak self] in
            guard let self, self.due == at else { return }
            self.due = nil
            if self.owed { self.owe() }
        }
    }

    /// The least time between two frames at `now`: the display's own while the user scrolls (until `brisk`), `frame`
    /// for a second after the user worked in a pane that has the keys (`attended`, nil without them), `idle` else.
    static func least(now: TimeInterval, brisk: TimeInterval, attended: TimeInterval?, display: Int) -> TimeInterval {
        if now < brisk { return 1 / Double(max(60, display)) }
        if let attended, now - attended < attention { return frame }
        return idle
    }

    /// The user scrolls: for a quarter of a second the frames, the scrollback's or what a program draws in answer to
    /// the wheel, come at the display's rate (120 Hz on ProMotion), as Rex's do. Output alone keeps to `least`'s.
    func brisk() {
        briskUntil = ProcessInfo.processInfo.systemUptime + 0.25
        attend()
    }

    /// The user typed, scrolled or selected here: what follows, the echo first, is drawn at `frame`.
    func attend() { attended = ProcessInfo.processInfo.systemUptime }

    /// The keys came or went: the program is told if it asked to be (`report(focus:)`).
    func focus(_ has: Bool) {
        guard has != hasKeys else { return }
        hasKeys = has
        report(focus: has)
        onFocusChange?(has)
        // The cursor blinks where the keys are, from a timer of its own: two frames in a little over a second, and
        // none while the terminal's program wants it steady or hides it.
        timer?.invalidate()
        timer = has ? Timer.scheduledTimer(withTimeInterval: Self.blink, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, (self.state.cursorBlinks && self.state.cursor != nil) || !self.lit else { return }
                self.lit.toggle()
                self.owe()
            }
        } : nil
        timer?.tolerance = Self.blink / 6
        steady()
        owe()
    }

    /// The cursor shows, and its next blink is a whole `blink` away: after it moved, and when the keys come or go.
    private func steady() {
        lit = true
        timer?.fireDate = Date(timeIntervalSinceNow: Self.blink)
    }

    /// A light across what is selected: a copy was taken. One that moves, so not where motion is to be reduced.
    func shine() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        shining = ProcessInfo.processInfo.systemUptime
        attend() // its frames are a sixtieth of a second apart
        owe()
    }

    /// The band layers for the view's size and grid: made where there are none, each where its lines are. A band is
    /// to have two buffers, not the three a layer has unasked: together they are the view's size in pixels, 21 MB for
    /// a pane the width of the window, and a frame drawn on output needs the one on screen and the one being drawn.
    private func lay() {
        guard let renderer, let layer, scale > 0 else { return }
        let (high, width, height) = (Int(renderer.cell.height), bounds.width * scale, Int((bounds.height * scale).rounded()))
        let count = max(1, (rows + Self.band - 1) / Self.band)
        CATransaction.begin()
        CATransaction.setDisableActions(true) // a band that moves or comes is where it is at once
        while bands.count > count { bands.removeLast().removeFromSuperlayer() }
        while bands.count < count {
            let band = CAMetalLayer()
            band.pixelFormat = .bgra8Unorm
            band.framebufferOnly = true
            band.isOpaque = false // nothing is drawn where no cell has a background: what is behind shows
            band.maximumDrawableCount = 2
            layer.addSublayer(band)
            bands.append(band)
        }
        for (index, band) in bands.enumerated() {
            let top = index * Self.band * high
            let bottom = index == count - 1 ? max(height, top + 1) : top + Self.band * high
            band.device = renderer.device
            band.contentsScale = scale
            band.drawableSize = CGSize(width: width, height: CGFloat(bottom - top))
            band.frame = CGRect(x: 0, y: CGFloat(isFlipped ? top : height - bottom) / scale, // AppKit keeps a layer the view's way up
                                width: bounds.width, height: CGFloat(bottom - top) / scale)
        }
        CATransaction.commit()
    }

    /// Out of sight it keeps no picture. The buffers go with the band layers, and nothing else lets go of the one
    /// last shown: a layer made smaller keeps it, and one with no contents does. New bands have none until they are
    /// drawn in, which is every line, when the view is seen again (Ghostty frees a hidden surface's the same way).
    private func rest() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bands.forEach { $0.removeFromSuperlayer() }
        CATransaction.commit()
        bands = []
        (owed, whole) = (true, true)
    }

    /// Its pane was hidden, once it had faded (`SoltzTerminalView.Host.hide`), or something above it was.
    override public func viewDidHide() {
        super.viewDidHide()
        rest()
    }

    override public func viewDidUnhide() {
        super.viewDidUnhide()
        if owed { owe() }
    }

    private func pay() {
        (owed, drawn, due) = (false, ProcessInfo.processInfo.systemUptime, nil)
        draw()
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watching.forEach(NotificationCenter.default.removeObserver)
        watching = []
        guard let window else {
            // Out of every window, as under its host's files: at rest too, but not for the moment a pane is between
            // two views of it (floated, brought back), where its picture is still looked at.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in if self?.window == nil { self?.rest() } }
            return focus(false)
        }
        func watch(_ name: Notification.Name, _ then: @escaping @MainActor (TerminalSurface) -> Void) {
            watching.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { then(self) } }
            })
        }
        // A window covered or put away draws nothing; what it owes is drawn when it is seen again.
        watch(NSWindow.didChangeOcclusionStateNotification) { if $0.owed { $0.owe() } }
        watch(NSWindow.didBecomeKeyNotification) { $0.focus($0.window?.firstResponder === $0) }
        watch(NSWindow.didResignKeyNotification) { $0.focus(false) }
        fit()
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        fit()
    }

    override public func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }

    /// The renderer for the display's scale, the layer at the view's size in pixels, and the grid that fits in it.
    private func fit() {
        let scale = window?.backingScaleFactor ?? 2
        if renderer == nil || scale != self.scale {
            renderer = TerminalRenderer(fontName: fontName, pointSize: pointSize, scale: scale, lineHeight: lineHeight)
            renderer?.selection = selection
            self.scale = scale
        }
        guard let cell = renderer?.cell, bounds.width > 0, bounds.height > 0 else { return }
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let (wide, high) = (max(1, Int(size.width / cell.width)), max(1, Int(size.height / cell.height)))
        // The cell's size is the terminal's to know as well as the grid's: the pointer is found by it, and it changes
        // alone when the window goes to a display of another scale.
        if (wide, high) != (columns, rows) || cell != sized {
            (columns, rows, sized) = (wide, high, cell)
            shared.with { terminal in
                _ = terminal.resize(columns: UInt16(clamping: wide), rows: UInt16(clamping: high),
                                           cellWidth: UInt32(cell.width), cellHeight: UInt32(cell.height))
            }
            onResize?(wide, high, Int(size.width), Int(size.height))
        }
        if !bands.isEmpty { lay() } // none at rest: they are made when next drawn
        owe(whole: true)
    }

    private func draw() {
        guard let renderer, bounds.width > 0, bounds.height > 0 else { return }
        // The terminal is held for the copy only; the program writes on while the copy is drawn.
        let now = ProcessInfo.processInfo.systemUptime
        let dirty: VTFrame.Dirty? = shared.with { terminal in
            shared.told = false
            // A program in the middle of a frame of its own (synchronized output) is not drawn half done. Its end is
            // output like any other and brings the frame; one that never ends it is waited on for `patience`, and
            // then its frame is ended for it, as Ghostty does: a program killed in one would hold every frame after.
            if terminal.isSynchronized {
                if now - (held ?? now) < Self.patience { return nil }
                terminal.endSynchronized()
            }
            return state.update(from: terminal)
        }
        guard let dirty else {
            owed = true
            if held == nil {
                held = now
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { [weak self] in self?.owe() }
            }
            return
        }
        held = nil
        if state.cursor != shown { steady() } // a cursor that moved is seen where it went
        let lit = hasKeys ? lit : true
        let glint = shining.map { Float((now - $0) / Self.shineFor) }.flatMap { $0 < 1 ? $0 : nil }
        if glint == nil { shining = nil }
        defer { if shining != nil { owe() } } // the next frame of it, and the frame after its last
        guard whole || dirty != .clean || state.cursor != shown || renderer.preedit != keys.marked || renderer.cursorVisible != lit
            || renderer.cursorHollow == hasKeys || renderer.shine != glint else { return framesSkipped += 1 }
        (renderer.preedit, renderer.cursorVisible, renderer.cursorHollow, renderer.shine) = (keys.marked, lit, !hasKeys, glint)
        let changed = renderer.prepare(state, dirty: whole ? .full : dirty)
        state.clean()
        // What every line has to be drawn for is a new layer or a new size as much as new text: drawn, whatever changed.
        let all = whole
        (shown, whole) = (state.cursor, false)
        // Lines written again as they were: the layer goes on showing the frame it has, and the window server is
        // spared putting the pane over the glass again.
        guard all || !changed.isEmpty else { return framesSkipped += 1 }
        if bands.isEmpty { lay() }
        let presented = all ? IndexSet(bands.indices) : IndexSet(changed.map { min($0 / Self.band, bands.count - 1) })
        var drawables: [CAMetalDrawable] = []
        for index in presented {
            guard let drawable = bands[index].nextDrawable() else { return (owed, whole) = (true, true) } // with the next output
            drawables.append(drawable)
        }
        let top = Self.band * Int(renderer.cell.height)
        renderer.draw(zip(presented, drawables).map { ($1.texture, $0 * top) }, presenting: drawables)
        framesDrawn += 1
        bandsPresented += drawables.count
    }
}

/// Handed to the thread that reads the program, for `feed`, which takes the terminal's lock; all else of it is the
/// main actor's, and the compiler holds callers to that.
extension TerminalSurface: @unchecked Sendable {}
