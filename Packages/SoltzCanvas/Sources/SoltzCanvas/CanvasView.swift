// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import QuartzCore

/// What an element paints with: the scene, the glyph cache, the scale, the appearance its colours are taken in.
@MainActor
public struct PaintContext {
    public let cache: GlyphCache
    public let scale: CGFloat
    public let appearance: NSAppearance
    /// The canvas has the keys in the key window.
    public var focused = false

    public func color(_ color: NSColor) -> CanvasColor { CanvasColor(color, in: appearance) }

    public var isDark: Bool { appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    /// How strong a grey of the labels' (`secondaryLabelColor` and the like) is drawn, against its colour, for it to
    /// read as AppKit draws it on the glass: AppKit puts labels there with the system's vibrancy, which the canvas
    /// cannot. Measured as the ink of the editor's tree against the pane's glass, AppKit's over the canvas's, text
    /// smoothed light on dark in dark and dark on light in light (`editor.png`, `editor-light.png`): grey text 0.617
    /// in dark and 0.912 in light; symbols as drawn (0.94 to 1.00); coloured text, which vibrancy leaves alone, as
    /// drawn (0.94 to 0.97 in dark, 1.00 to 1.08 in light).
    public func onGlass(symbol: Bool) -> Float {
        symbol ? 1 : isDark ? 0.617 : 0.912
    }

    /// The same for text in the labels' own colour (`labelColor`): measured as the ink of the Files pane's names
    /// against the table's (`files.png`, `files-light.png`): the canvas's 0.94 of AppKit's in dark, 1.14 in light.
    public var onGlassPrimary: Float { isDark ? 1 / 0.94 : 1 / 1.135 }
}

/// A view the canvas is drawn in: one Metal layer, transparent where nothing is drawn, a frame drawn only when one
/// was asked for (`setNeedsFrame`), at most one in a pass of the run loop, as the terminal draws. Its root element
/// is measured to its bounds, painted, and given the mouse and the keys.
@MainActor
open class CanvasView: NSView, CALayerDelegate {
    public let renderer: CanvasRenderer
    public var root: Element? {
        didSet {
            root?.canvas = self
            setNeedsFrame()
        }
    }
    /// What the frames are drawn in: a view at the bottom of the canvas, flipped as the canvas is, whose layer is the
    /// Metal layer. None while the canvas rests out of sight (`rest`): a new one is made for the next frame.
    private var surface: CanvasSurface?
    /// Its Metal layer, while it has one.
    var metalLayer: CAMetalLayer? { surface?.layer as? CAMetalLayer }
    private var frameOwed = false
    /// When each frame not yet on screen was handed to the window server. Two at most: a third would wait in
    /// `nextDrawable` on the main thread, and is drawn instead once one is shown, of what is latest by then.
    private var inFlight: [CFTimeInterval] = [] {
        didSet { if inFlight.count < oldValue.count { landed() } }
    }
    /// What waits for a frame in flight to land (`whenFrameLands`).
    private var landWaiters: [@MainActor () -> Void] = []

    /// Runs `body` once a frame in flight has landed (been shown, or dropped), or at once with none in flight: for a host
    /// that would draw again but has two frames in flight (`displayNow` false), instead of asking again on a timer,
    /// which wakes the process for nothing.
    public func whenFrameLands(_ body: @escaping @MainActor () -> Void) {
        guard !inFlight.isEmpty else { return body() }
        landWaiters.append(body)
    }

    private func landed() {
        guard !landWaiters.isEmpty else { return }
        let waiting = landWaiters
        landWaiters = []
        waiting.forEach { $0() }
    }
    private static let mostInFlight = 2
    /// One frame a refresh of a display link, the first after a pause at once: at 60 a second, or at the
    /// display's rate while the user drives the canvas (`rate`). Drawn as fast as frames landed (two in flight), a
    /// scrolled list presented some 80 a second, half of them 8 ms apart, each one more pass for the window server.
    /// Paced at 60, the tree, Find, Changes and Files lists drew 120 frames in two seconds of scrolling, 102 to 117 of
    /// 118 gaps between them a 60th, the window server at 26 to 31% of a core, against 156 to 175 frames, half the gaps
    /// a 60th, and 35 to 39% (`SOLTZ_SCROLL`). A timer's 60th instead beat against the window server's frames.
    /// `displayNow` is not paced: it keeps a canvas in step with what AppKit scrolls. The link runs only while frames
    /// are owed: a pause with none to draw stops it, and a canvas at rest costs nothing.
    /// While it runs, a frame is drawn at a tick, or once there is room for it after a tick (`slot`: one in flight
    /// landed), and never sooner than a refresh at the rate after the last (`least`): a link that stopped at a tick with
    /// nothing owed, and a frame then drawn at once at the next ask, drew a frame asked just after each refresh, 120 a
    /// second under a cap of 60 (`PacingTests`).
    private var pacing: CADisplayLink?
    /// A tick of the link has come since the last frame.
    private var slot = true
    /// When the last frame was drawn: after a pause (`pause`, the link stopped) the next is drawn at once, a click's or
    /// a hover's, not at the link's next refresh.
    private var lastDrawn: CFTimeInterval = 0
    private static let pause: CFTimeInterval = 1.0 / 40
    /// The least time between two frames at the rate asked: a refresh at it, less a half of ProMotion's, as a link's
    /// ticks come a little early or late.
    private var least: CFTimeInterval { 1 / Double(rate.maximum) - 1.0 / 240 }
    /// Whether the link has ticked since it was made, and a frame owed is drawn after a pause meanwhile: a window on no
    /// display (a test's, off screen) has a link that never ticks.
    private var ticked = false, rescuing = false

    private func pace() {
        guard pacing == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(paced(_:)))
        link.preferredFrameRateRange = rate
        link.add(to: .main, forMode: .common)
        (pacing, ticked) = (link, false)
    }

    // MARK: The rate: the display's own while the user drives the canvas, 60 otherwise

    /// The most frames a second a canvas asks for: 60, or what `SOLTZ_CANVAS_HZ` says at launch (nil: the display's own,
    /// 120 on ProMotion, while driven). On the app's glass the window server shows 60 a second whatever is presented,
    /// and asked 120 the canvas presented as many frames, unevenly, for 4 to 6 points more of its time; with no glass
    /// it showed 80, alternately one and two refreshes apart, never 120: two frames in flight cap it (SoltzCanvasDemo,
    /// `--glass 3 --scroll`).
    public static var maxRate: Int? = ProcessInfo.processInfo.environment["SOLTZ_CANVAS_HZ"].map { Int($0) } ?? 60
    /// Until when the user drives the canvas: a trackpad's scroll under the fingers and its momentum, a drag, and a
    /// motion that began while they did (a list springing back after a fling). Then its frames come at the display's
    /// rate; otherwise (a hover, a click's frame, new content) at 60 at most, which is all the window server shows of
    /// the app's glass at rest, and less work for it.
    private var drivenUntil: CFTimeInterval = 0
    /// How long after the last event of it a drive lasts: momentum's events, and a spring's start, follow within it.
    static let driveHold: CFTimeInterval = 0.1

    /// Whether the user drives it now.
    var driven: Bool { CACurrentMediaTime() < drivenUntil }

    /// The rate frames are asked at: up to the display's most while driven, 60 otherwise.
    static func rate(driven: Bool, displayMost: Int, cap: Int?) -> CAFrameRateRange {
        let most = Float(max(60, min(displayMost, cap ?? displayMost)))
        return driven ? CAFrameRateRange(minimum: 60, maximum: most, preferred: most) : CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
    }

    private var rate: CAFrameRateRange {
        Self.rate(driven: driven, displayMost: window?.screen?.maximumFramesPerSecond ?? 60, cap: Self.maxRate)
    }

    /// The user is driving it (an event under the fingers): its links ask for the display's rate for a while.
    func drive() {
        let was = driven
        drivenUntil = CACurrentMediaTime() + Self.driveHold
        if !was { applyRate() }
    }

    /// Each link asks for the rate as it is now.
    private func applyRate() {
        let rate = rate
        for link in [pacing, self.link].compactMap(\.self) where link.preferredFrameRateRange != rate {
            link.preferredFrameRateRange = rate
        }
    }

    private func rescue() {
        guard !ticked, !rescuing else { return }
        rescuing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pause) { [weak self] in
            guard let self else { return }
            rescuing = false
            if !ticked, frameOwed { frameOwed = false; drawFrame(onTick: true) } // in place of the link's tick
            if !ticked, !frameOwed, !rescuing { // a link on no display never ticks: stopped here, nothing at rest
                pacing?.invalidate()
                pacing = nil
            }
        }
    }

    /// An owed frame is never left: a link stops ticking while its window is covered or off its display (a capture's
    /// window, a window behind another), and one that had ticked was not rescued, so a canvas asked to draw then (the
    /// appearance changed, a row selected) kept its old picture for good: every later ask found the frame owed already.
    /// A tenth of a second after it was owed, a frame still owed is drawn, whatever the link does.
    private func watchOwed() {
        guard !watching else { return }
        watching = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.owedAtMost) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.watching = false
                guard self.frameOwed else { return }
                self.frameOwed = false
                if !self.drawFrame(onTick: true), self.frameOwed { self.watchOwed() } // still no room (frames in flight): again
            }
        }
    }
    private var watching = false
    static let owedAtMost: TimeInterval = 0.1

    /// In sight again (uncovered, on a display): what was asked meanwhile, and could not be drawn or shown, is drawn.
    @objc private func occlusionChanged() {
        guard window?.occlusionState.contains(.visible) == true, missed || frameOwed else { return }
        frameOwed = false
        setNeedsFrame()
    }

    /// The pacing link, for tests.
    var pacingLink: CADisplayLink? { pacing }

    @objc private func paced(_ link: CADisplayLink) {
        (slot, ticked) = (true, true)
        if link.preferredFrameRateRange != rate { link.preferredFrameRateRange = rate } // the drive ended, or began
        if frameOwed { frameOwed = false; drawFrame(onTick: true) }
        if !frameOwed, CACurrentMediaTime() - lastDrawn > Self.pause { // nothing owed for a pause: at rest until the next frame
            link.invalidate()
            pacing = nil
        }
    }

    /// The display's refresh interval, in seconds (1/120 on ProMotion): what a measurement counts frame gaps in.
    public var refreshInterval: CFTimeInterval { 1 / Double(window?.screen?.maximumFramesPerSecond ?? 60) }

    /// Whether a display link runs for it now (frames owed, or a motion): none at rest.
    var linkRuns: Bool { pacing != nil || link != nil }

    /// When each frame was drawn, for a test of the pacing.
    var drawnAt: ((CFTimeInterval) -> Void)?
    /// How many frames were drawn: what tests and the scroll measurement read.
    public private(set) var framesDrawn = 0
    /// When each frame was put on the display, for a measurement of how evenly they came.
    public var onShown: ((CFTimeInterval) -> Void)?
    /// A frame was asked for while it could not be drawn (hidden, not shown): drawn once it can be.
    private var missed = false
    /// Whether it is seen. SwiftUI keeps a pane out of sight at no opacity, never hidden: while false it draws nothing,
    /// as a terminal out of sight does (`SoltzTerminalModel.isShown`), and once shown again it draws what was asked meanwhile.
    public var isShown = true {
        didSet {
            if isShown, !oldValue, missed { setNeedsFrame() }
            if !isShown, oldValue { // nothing under the pointer of a canvas no one sees
                root?.hover(at: nil)
                lastPointer = nil
                toolTip = nil
                restSoon()
            }
        }
    }
    /// Frames are put on screen in the Core Animation transaction they are drawn in, so AppKit views laid over the
    /// canvas (a text view over a row) move in the same frame as what is drawn under them. Off, a frame is shown as soon
    /// as it is drawn, which costs the main thread no wait.
    public var presentsWithTransaction = false {
        didSet { metalLayer?.presentsWithTransaction = transacts }
    }
    /// Presented in the transaction: asked, or with an overscan, whose picture moves back into place in the same
    /// transaction as a new one is shown.
    private var transacts: Bool { presentsWithTransaction || overscan > 0 }

    // MARK: Overscan: a scroll moves the picture already drawn

    /// How far the picture reaches above and below the canvas (a list's `overscan`): what a scroll uncovers is drawn
    /// already, so a scroll moves the picture (`movePicture`), as a scroll view moves its drawn layer, and a new one is
    /// drawn only once it has moved half this far, or anything else changed. 0, the picture is the canvas's size.
    public var overscan: CGFloat = 0 {
        didSet {
            guard overscan != oldValue else { return }
            pictureShift = 0
            metalLayer?.presentsWithTransaction = transacts
            surface?.autoresizingMask = overscan > 0 ? [] : [.width, .height]
            surface?.frame = surfaceFrame
            setNeedsFrame()
        }
    }
    /// How far the picture has been moved since it was drawn.
    private(set) var pictureShift: CGFloat = 0
    /// How many times a scroll moved the picture instead of drawing one: what the measurement reads.
    public private(set) var picturesMoved = 0

    private var surfaceFrame: CGRect { bounds.insetBy(dx: 0, dy: -overscan).offsetBy(dx: 0, dy: pictureShift) }

    /// The picture moved down `dy` points (up, negative) without drawing: false when it cannot be (no overscan, nothing
    /// drawn, out of sight, or as far as its overscan reaches), and a frame must be drawn instead. Rounded to the pixel,
    /// so text stays sharp; a frame is asked for once it has gone half the overscan, drawn at the link's next refresh.
    public func movePicture(by dy: CGFloat) -> Bool {
        guard overscan > 0, let surface, !missed, isShown, abs(unrounded + dy) < overscan else { return false }
        unrounded += dy
        placePicture() // at once: moved at the link's refresh instead (60 a second), the window server spent no less
        if abs(unrounded) > overscan / 2 { setNeedsFrame() }
        return true
    }

    /// The surface where the moves asked so far put it, to the pixel.
    private func placePicture() {
        guard let surface else { return }
        let scale = window?.backingScaleFactor ?? 2
        let shift = (unrounded * scale).rounded() / scale
        guard shift != pictureShift else { return }
        pictureShift = shift
        surface.frame = surfaceFrame
        picturesMoved += 1
    }

    /// Its surface's frame now, for tests.
    var surfaceFrameNow: CGRect? { surface?.frame }
    /// The picture's move as asked, before rounding to the pixel.
    private var unrounded: CGFloat = 0
    /// What moves, stepped each refresh of the display while there is any (`animate`).
    private var steps: [@MainActor (CFTimeInterval) -> Bool] = []
    private var link: CADisplayLink?
    /// The time what moves was last stepped to.
    private var stepped: CFTimeInterval = 0

    /// What moves, stepped to now if the link has not taken it that far: a frame drawn between its ticks, or with no
    /// link ticking (a capture, a window on no display), shows each motion where it is now, not where it began.
    private func catchUp() {
        let now = CACurrentMediaTime()
        guard !steps.isEmpty, now > stepped else { return }
        step(to: now)
    }

    /// Each motion stepped to `time`; those still moving kept, with any that began meanwhile.
    private func step(to time: CFTimeInterval) {
        stepped = time
        let running = steps
        steps = []
        steps = running.filter { $0(time) } + steps
    }

    public init?(renderer: CanvasRenderer? = nil) {
        guard let renderer = renderer ?? CanvasRenderer.shared else { return nil }
        self.renderer = renderer
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        clipsToBounds = true
    }

    /// Drawn by its surface's frames, never by AppKit: no picture of its own is kept for it.
    override open var wantsUpdateLayer: Bool { true }
    override open func updateLayer() {}

    // MARK: Out of sight it keeps no picture

    /// How long out of sight before it lets go of its picture: what tests shorten.
    static var restAfter: TimeInterval = 1

    /// Out of sight for `restAfter` (hidden, or a view it is in; not shown; out of every window), it lets go of its
    /// picture, as a terminal does (`TerminalSurface.rest`): the Metal layer's buffers, two or three of the canvas's
    /// size, which a layer made smaller or emptied keeps. Its surface goes; the next frame, once it is seen, is drawn
    /// whole on a new one. A window covered or minimised keeps it: a new layer then shows empty until the system says
    /// the window is back, and a minimised window frees nothing anyway.
    private func restSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restAfter) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.window == nil || !self.isShown || self.isHiddenOrHasHiddenAncestor else { return }
                self.rest()
            }
        }
    }

    func rest() {
        guard let surface else { return }
        surface.removeFromSuperview()
        self.surface = nil
        inFlight = [] // the frames it had in flight went with it
        missed = true // drawn whole once seen
    }

    /// Its surface, made where it has none: at the bottom, under the fields over the canvas, the size of the canvas.
    private func makeSurface() -> CAMetalLayer? {
        if let metalLayer { return metalLayer }
        let made = CanvasSurface(frame: surfaceFrame, device: renderer.device)
        made.autoresizingMask = overscan > 0 ? [] : [.width, .height]
        addSubview(made, positioned: .below, relativeTo: nil)
        surface = made
        guard let layer = made.layer as? CAMetalLayer else { return nil }
        layer.presentsWithTransaction = transacts
        layer.contentsScale = window?.backingScaleFactor ?? 2
        return layer
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override open var isFlipped: Bool { true }
    override open var isOpaque: Bool { false }
    /// A list that selects takes the keys, as a table does. Controls take them only by Tab, with Full Keyboard Access, as
    /// the system's buttons do: a click on one leaves the keys where they were (in a text field).
    override open var acceptsFirstResponder: Bool {
        if root?.takesKeys == true { return true }
        let clicked = NSApp?.currentEvent.map { [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains($0.type) } ?? false
        return !clicked && stops.contains { if case .view = $0 { false } else { reachable($0) } }
    }
    /// A press on a canvas is its own, never the window's: a header under the title bar would otherwise move the window.
    override open var mouseDownCanMoveWindow: Bool { false }

    /// Draws a frame once this pass of the run loop is over: as many asks as come in it are one frame. Within a 60th of
    /// the last, at the pacing link's next refresh (`slot`, `least`). (Drawn at a display link's refresh whatever was in flight,
    /// each frame waited 26 ms for its drawable: measured, `SOLTZ_SCROLL`.)
    public func setNeedsFrame() {
        guard !frameOwed else { return }
        frameOwed = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { // the main run loop's
                guard let self, self.frameOwed else { return }
                self.frameOwed = false
                self.drawFrame()
            }
        }
        // A block does not wake a loop that sleeps (CFRunLoopPerformBlock): asked from AppKit's display pass (layout,
        // Core Animation's commit, as the loop is about to sleep) the frame would wait for the next event.
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// Calls `step` with the time of each refresh of the display, until it returns false.
    public func animate(_ step: @escaping @MainActor (CFTimeInterval) -> Bool) {
        steps.append(step)
        startLink()
    }

    private func startLink() {
        guard link == nil, window != nil, !steps.isEmpty else { return }
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = rate
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if driven { drivenUntil = CACurrentMediaTime() + Self.driveHold } // a motion that began under the fingers goes on as fast
        if link.preferredFrameRateRange != rate { link.preferredFrameRateRange = rate }
        step(to: link.targetTimestamp)
        if steps.isEmpty { // nothing moves: the link stops until something does
            link.invalidate()
            self.link = nil
        }
    }

    /// Its surface the canvas's size (and its overscan) after any change of the canvas's: AppKit's autoresizing shares a
    /// change out in proportion to the size before, so a canvas once made 0 tall left its surface 0 for good, its frames
    /// drawn and presented into a layer of no size (the editor's text was blank on screen while its pictures had text).
    override open func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        if let surface, surface.frame != surfaceFrame { surface.frame = surfaceFrame }
    }

    override open func layout() {
        super.layout()
        if let surface, surface.frame != surfaceFrame { surface.frame = surfaceFrame }
        if !keyProxies.isEmpty { linkKeyStops() }
        root?.place(in: bounds)
        setNeedsFrame()
    }

    override open func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        metalLayer?.contentsScale = window?.backingScaleFactor ?? 2
        setNeedsFrame()
    }

    /// Hidden, or a view it is in: at rest after a second of it.
    override open func viewDidHide() {
        super.viewDidHide()
        restSoon()
    }

    /// Shown again, by itself or by a view it is in: what was asked while hidden is drawn.
    override open func viewDidUnhide() {
        super.viewDidUnhide()
        if missed { setNeedsFrame() }
    }

    override open func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setNeedsFrame()
        // And once the change has gone through every view, a frame of its own, shown as drawn: frames drawn in AppKit's
        // display pass of the change (an editor's canvases, `displayNow` from their views) went with a transaction that
        // never showed them, and the old appearance's picture stayed (the editor's text, light on the light glass).
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.frameOwed = false
                self.drawFrame(onTick: true)
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    /// The plain appearance its colours are resolved in now (`scene`).
    var plainAppearance: NSAppearance {
        NSAppearance(named: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .darkAqua : .aqua)!
    }

    override open func becomeFirstResponder() -> Bool {
        setNeedsFrame() // a selection turns to the tint
        // Tabbed into from another view: the first control (or the last, backwards), once this is over.
        if let direction = window?.keyViewSelectionDirection, direction != .directSelection, focusedStop == nil, root?.takesKeys != true {
            RunLoop.main.perform { MainActor.assumeIsolated { self.moveFocus(forward: direction == .selectingNext) } }
        }
        return true
    }

    override open func resignFirstResponder() -> Bool {
        setNeedsFrame()
        return true
    }

    override open func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(keyWindowChanged), name: name, object: window)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged), name: NSWindow.didChangeOcclusionStateNotification,
                                                   object: window)
        }
        metalLayer?.contentsScale = window?.backingScaleFactor ?? 2
        if window == nil { restSoon() } // out of every window: at rest, unless it is only between two
        windowRecalculated = nil
        linkKeyStops()
        link?.invalidate() // a display link is its window's screen's: a new one for the new window
        link = nil
        pacing?.invalidate()
        pacing = nil
        slot = true
        startLink()
        setNeedsFrame()
    }

    /// The scene the root paints now: what a frame draws, and what tests read without a screen.
    public func scene(scale: CGFloat) -> Scene {
        var scene = Scene(bounds: bounds.insetBy(dx: 0, dy: -overscan))
        guard let root else { return scene }
        // Colours in the plain appearance: in the glass a view's is vibrant, whose label greys are opaque values for
        // the window server to blend lighter or darker, which the canvas does not; plainly they are translucent.
        let plain = plainAppearance
        var context = PaintContext(cache: renderer.glyphs, scale: scale, appearance: plain)
        context.focused = window?.isKeyWindow == true && window?.firstResponder === self
        renderer.glyphs.beginFrame()
        let ring = context.focused ? focusedRegion?.region : nil
        func paint(_ scene: inout Scene) {
            plain.performAsCurrentDrawingAppearance { root.paint(&scene, context) }
            if let ring { // a region's focus ring, as a control's (`CanvasControl.paintFocus`)
                let width = ControlLook.focusWidth, radius = ring.focusRadius ?? 4
                scene.shape(ring.rect.insetBy(dx: -width, dy: -width), radius: radius + width,
                            border: context.color(.controlAccentColor).opacity(ControlLook.focusOpacity), width: width)
            }
        }
        paint(&scene)
        if renderer.glyphs.overflowed { // an atlas filled: emptied, and everything asked for again
            renderer.glyphs.beginFrame()
            scene = Scene(bounds: bounds.insetBy(dx: 0, dy: -overscan))
            paint(&scene)
        }
        return scene
    }

    /// Draws a frame now, in this pass, not on the run loop's next: for a canvas that has just moved with the view it is
    /// in (an editor's visible rectangle, in a bounds change), whose next frame, presented with the transaction, would
    /// otherwise show the old picture at the new place. True when it drew; false when it did not: two frames in flight
    /// (the frame is owed, and drawn once one is on screen), out of sight (drawn once seen), or no drawable came. A host
    /// keeps what showed the old picture where it was until a frame is drawn.
    /// `inTransaction` false: shown as soon as drawn, not with the transaction: for a frame drawn in AppKit's display pass
    /// (a view's `updateLayer`), whose transaction is committing already and never showed it (the old picture stayed
    /// until something else made a transaction: the editor's text after the appearance changed).
    @discardableResult
    public func displayNow(inTransaction: Bool = true) -> Bool {
        frameOwed = false
        return drawFrame(paced: false, transaction: inTransaction) // in step with what moves it: an editor's text scrolled by AppKit
    }

    /// Draws a frame: true when one was drawn. Paced, at the link's tick (`onTick`), or at once while no link runs (the
    /// first after a pause), and a refresh at the rate after the last at the soonest.
    @discardableResult
    private func drawFrame(paced: Bool = true, onTick: Bool = false, transaction: Bool = true) -> Bool {
        guard window != nil, isShown, !isHiddenOrHasHiddenAncestor, bounds.width > 0, bounds.height > 0 else {
            missed = true
            return false
        }
        let now = CACurrentMediaTime()
        inFlight.removeAll { now - $0 > 0.1 } // a tenth of a second is long enough to stop believing it will be shown
        if paced, !(onTick || slot || pacing == nil) || now - lastDrawn < least || inFlight.count >= Self.mostInFlight {
            frameOwed = true // drawn at the link's next refresh that has room for it
            pace()
            rescue()
            watchOwed()
            return false
        }
        if inFlight.count >= Self.mostInFlight {
            guard !frameOwed else { return false }
            frameOwed = true // drawn once one in flight is on screen, or after the tenth
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self, self.frameOwed else { return }
                self.frameOwed = false
                self.drawFrame()
            }
            return false
        }
        missed = false
        catchUp() // before laying out: a motion may move what is laid out
        // Laid out first: a list tells its host of a new offset as it is laid out, and what the host lays over it moves
        // before the frame is drawn, not a frame after.
        checkPointer() // what is drawn hovered is under the pointer
        if needsLayout { layoutSubtreeIfNeeded() }
        frameOwed = false // what laying out, or a host told of it, asked for is this frame
        let scale = window?.backingScaleFactor ?? 2
        let pictured = bounds.insetBy(dx: 0, dy: -overscan) // the canvas, and its overscan above and below
        let size = CGSize(width: (pictured.width * scale).rounded(.up), height: (pictured.height * scale).rounded(.up))
        guard let metal = makeSurface() else { return false }
        if metal.drawableSize != size { metal.drawableSize = size }
        let scene = scene(scale: scale)
        if scene.animates { animateSoon() }
        guard let drawable = metal.nextDrawable(), let buffer = renderer.queue.makeCommandBuffer() else {
            missed = true // none to draw in (a covered window holds its drawables): drawn once it is in sight again
            return false
        }
        renderer.encode(scene, into: drawable.texture, size: pictured.size, scale: scale, origin: pictured.origin, on: buffer)
        let moved = overscan > 0 && pictureShift != 0 // a moved picture goes back in place with the new one: one transaction
        if overscan > 0 { (pictureShift, unrounded) = (0, 0) }
        if let surface, surface.frame != surfaceFrame { surface.frame = surfaceFrame } // the size it is drawn for, whatever came before
        (slot, lastDrawn) = (false, now) // the next frame waits for the link's next refresh
        drawnAt?(now)
        pace()
        rescue() // its link, if it never ticks (no display), is stopped once nothing is owed
        let since = CACurrentMediaTime()
        inFlight.append(since)
        drawable.addPresentedHandler { [weak self] drawable in // shown or dropped
            let shown = drawable.presentedTime
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if shown > 0 { self?.onShown?(shown) } // 0: dropped
                    guard let self, let index = self.inFlight.firstIndex(of: since) else { return }
                    self.inFlight.remove(at: index)
                    if self.frameOwed { self.frameOwed = false; self.drawFrame() }
                }
            }
        }
        // In the transaction only where something on screen moves with it in this pass: views over it moved by its host
        // (`displayNow`), or its own surface put back from where a scroll moved it (overscan). Else shown as soon as
        // drawn: a drawable put in a transaction that nothing else made (an appearance change, a motion's step, the
        // window not the key one) or one committing already (AppKit's display pass) was never shown, and every canvas
        // kept its old picture (the light window with the dark appearance's canvases).
        let inTransaction = transacts && (paced ? moved : transaction)
        if metal.presentsWithTransaction != inTransaction { metal.presentsWithTransaction = inTransaction }
        if inTransaction {
            buffer.commit()
            buffer.waitUntilScheduled() // the transaction must not carry a drawable its commands have not reached
            drawable.present()
        } else {
            buffer.present(drawable)
            buffer.commit()
        }
        framesDrawn += 1
        return true
    }

    /// A frame a 24th of a second on, for what moves by itself (`Scene.animates`): slow, as a progress bar needs no
    /// more, and none while the window is covered or out of sight (a hidden canvas draws none, so none is asked).
    private func animateSoon() {
        guard !animationAsked, window?.occlusionState.contains(.visible) == true else { return }
        animationAsked = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 24) { [weak self] in
            MainActor.assumeIsolated {
                self?.animationAsked = false
                self?.setNeedsFrame()
            }
        }
    }
    private var animationAsked = false

    /// The picture a frame would be, for captures and tests.
    public func image(scale: CGFloat = 2) -> CGImage? {
        catchUp()
        if needsLayout { layoutSubtreeIfNeeded() }
        return renderer.image(scene(scale: scale), size: bounds.size, scale: scale)
    }

    // MARK: The mouse and the keys go to the elements

    /// A canvas no one sees (`isShown` false) is not clicked, scrolled, hovered or read by VoiceOver: what is under it is.
    override open func hitTest(_ point: NSPoint) -> NSView? {
        isShown ? super.hitTest(point) : nil
    }

    override open func mouseDown(with event: NSEvent) {
        guard isShown else { return }
        pointerCame = true // a click is a word of where the pointer is
        // ⌃-click is a right click, as on any Mac view: the menu where it is, no click. With none there, a click.
        if event.modifierFlags.intersection([.control, .command, .option]) == .control, let menu = menu(for: event) {
            return Self.popUp(menu, event, self)
        }
        let point = convert(event.locationInWindow, from: nil)
        if root?.mouseDown(at: point, event: event) != true { super.mouseDown(with: event) }
    }

    /// How a ⌃-click's menu is shown: what tests replace, as the system's tracks the menu in a loop of its own.
    static var popUp: @MainActor (NSMenu, NSEvent, NSView) -> Void = { NSMenu.popUpContextMenu($0, with: $1, for: $2) }

    override open func mouseUp(with event: NSEvent) {
        guard isShown else { return }
        let point = convert(event.locationInWindow, from: nil)
        if root?.mouseUp(at: point, event: event) != true { super.mouseUp(with: event) }
    }

    override open func mouseDragged(with event: NSEvent) {
        guard isShown else { return }
        drive()
        let point = convert(event.locationInWindow, from: nil)
        if root?.mouseDragged(at: point, event: event) != true { super.mouseDragged(with: event) }
    }

    override open func scrollWheel(with event: NSEvent) {
        if event.hasPreciseScrollingDeltas { drive() } // a trackpad's (or its momentum's): under the fingers. A wheel's lines are not
        pointerCame = true // what scrolls under the pointer is hovered, as AppKit's tracking areas are told after a scroll
        let point = convert(event.locationInWindow, from: nil)
        if root?.scroll(at: point, event: event) != true { super.scrollWheel(with: event) }
    }

    override open func keyDown(with event: NSEvent) {
        if event.keyCode == 48 { // Tab and ⇧Tab: the next stop, round and round (a list's: its regions, then on)
            let regions = stops.contains { if case .region = $0 { reachable($0) } else { false } }
            if root?.takesKeys == true ? regions || focusedRegion != nil : !stops.isEmpty {
                return moveFocus(forward: !event.modifierFlags.contains(.shift))
            }
        }
        if let stop = focusedRegion, event.keyCode == 49 || [36, 76].contains(event.keyCode) && onDefaultAction == nil,
           event.modifierFlags.intersection([.command, .option, .control]).isEmpty, press(stop) { return } // Space, and Return where the host has no default action (taken before this, as a sheet's)
        if focusedControl?.key(event) == true || root?.key(event) == true { return }
        switch event.keyCode {
        case 36, 76: if performDefaultAction() { return } // Return, Enter
        case 53: if performCancelAction() { return } // Escape
        default: break
        }
        super.keyDown(with: event)
    }

    // MARK: Return and Escape: the host's default and cancel actions, as a sheet's buttons have them

    /// Return (or Enter): the card's main action. Escape or ⌘.: its cancel. Taken from the canvas's keys, as a key
    /// equivalent of the window (a field over the canvas sends its Return to its window's default button), and as the
    /// responder chain's `cancelOperation`.
    public var onDefaultAction: (() -> Void)?, onCancelAction: (() -> Void)?

    @discardableResult
    public func performDefaultAction() -> Bool {
        guard let onDefaultAction else { return false }
        onDefaultAction()
        return true
    }

    @discardableResult
    public func performCancelAction() -> Bool {
        guard let onCancelAction else { return false }
        onCancelAction()
        return true
    }

    override open func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // Return and Escape while an input method composes are its own: they commit or cancel what it has.
        let composing = (window?.firstResponder as? NSTextView)?.hasMarkedText() == true
        if flags.isEmpty, !composing, event.keyCode == 36 || event.keyCode == 76, performDefaultAction() { return true }
        if flags.isEmpty, !composing, event.keyCode == 53, performCancelAction() { return true }
        if flags == .command, event.charactersIgnoringModifiers == ".", performCancelAction() { return true }
        return super.performKeyEquivalent(with: event)
    }

    override open func cancelOperation(_ sender: Any?) {
        if !performCancelAction() { nextResponder?.tryToPerform(#selector(cancelOperation(_:)), with: sender) }
    }

    // MARK: Keyboard focus: the controls and the fields over the canvas, in one order Tab goes round

    /// The order Tab goes through, round and round: controls on the canvas and views over it (its text fields). Empty,
    /// the controls in the elements' order. A control is a stop only with Full Keyboard Access on, as the system's are.
    public var keyStops: [CanvasKeyStop] = [] {
        didSet { placeKeyProxies() }
    }
    /// Where the focus is in `stops`.
    public private(set) var focusedStop: Int?
    /// The region or the control with the focus, by what it is: regions come and go, and the places in `stops` with them.
    private var focusedRegionStop: CanvasRegionStop?
    private weak var focusedControlStop: CanvasControl?
    /// Tab past the last stop goes round to the first. Off, it goes on to the next view of the window (and ⇧Tab before
    /// the first to the one before), as a bar among the window's views should; a card's form goes round. A list that
    /// takes the keys always goes on: its regions are between it and the next view.
    public var tabWraps = true
    /// Each field's two key views, before it and after it: Tab out of the field lands on the one after it, which passes
    /// the focus on from there; ⇧Tab on the one before. A field keeps its own Tab, and the canvas still has the order.
    private var keyProxies: [KeyProxy] = []

    /// Whether Full Keyboard Access is on (System Settings › Keyboard › Keyboard navigation).
    static var fullKeyboardAccess: () -> Bool = { NSApp?.isFullKeyboardAccessEnabled ?? false }

    var stops: [CanvasKeyStop] {
        keyStops.isEmpty ? Self.stops(in: root) : keyStops
    }

    /// The controls and the regions Tab stops at, in the elements' order.
    private static func stops(in element: Element?) -> [CanvasKeyStop] {
        guard let element else { return [] }
        if let control = element as? CanvasControl { return [.control(control)] }
        return element.focusRegions().map { .region(CanvasRegionStop(element, key: $0.key, id: $0.region.id)) }
            + element.children.flatMap { stops(in: $0) }
    }

    /// The region with the keyboard's focus, while the canvas has the keys and the region is still there.
    public var focusedRegion: CanvasRegionStop? {
        guard window?.firstResponder === self, let stop = focusedRegionStop, reachable(.region(stop)) else { return nil }
        return stop
    }

    /// Where the focus is in `stops` now: a region's found again by what it is.
    private var focusIndex: Int? {
        if let stop = focusedRegionStop {
            return stops.firstIndex { if case .region(let other) = $0 { other.same(stop) } else { false } }
        }
        if let control = focusedControlStop {
            return stops.firstIndex { if case .control(let other) = $0 { other === control } else { false } }
        }
        return focusedStop
    }

    /// A region with the focus pressed by the keyboard: its press, or its menu where it has none.
    private func press(_ stop: CanvasRegionStop) -> Bool {
        guard let region = stop.region, region.enabled else { return false }
        if let press = region.press, let click = CanvasAccessibilityElement.click() {
            press(click)
        } else if let menu = region.menu?() {
            menu.popUp(positioning: nil, at: CGPoint(x: region.rect.minX, y: region.rect.maxY), in: self)
        } else {
            return false
        }
        setNeedsFrame()
        return true
    }

    /// The control with the keyboard's focus, while the canvas has the keys.
    public var focusedControl: CanvasControl? {
        guard window?.firstResponder === self, let control = focusedControlStop,
              stops.contains(where: { if case .control(let other) = $0 { other === control } else { false } }) else { return nil }
        return control
    }

    private func reachable(_ stop: CanvasKeyStop) -> Bool {
        switch stop {
        case .control(let control): Self.fullKeyboardAccess() && control.acceptsFocus && control.canvas === self
        case .view(let view): !view.isHiddenOrHasHiddenAncestor && view.acceptsFirstResponder && view.window === window
        case .region(let stop): Self.fullKeyboardAccess() && stop.element?.canvas === self && stop.region?.enabled == true
        }
    }

    /// The focus to the next stop that can take it (or the one before), from `from` (nil: where it is).
    public func moveFocus(forward: Bool, from: Int? = nil) {
        let stops = stops
        guard !stops.isEmpty else { return }
        let list = root?.takesKeys == true // the list itself is the place before its first stop
        let start = from ?? focusIndex
        if list, start == nil, !forward { return window?.selectKeyView(preceding: self) ?? () } // ⇧Tab from its rows: back out
        var index = start ?? (forward ? -1 : stops.count)
        for _ in stops.indices {
            index += forward ? 1 : -1
            if !stops.indices.contains(index) {
                if list, !forward, start != nil { return focus(nil) } // back from its regions to the list's rows
                if list || !tabWraps { // on to the window's next view, or back to the one before
                    focus(nil)
                    if forward { window?.selectKeyView(following: self) } else { window?.selectKeyView(preceding: self) }
                    return
                }
                index = (index + stops.count) % stops.count
            }
            guard reachable(stops[index]) else { continue }
            return focus(index, of: stops)
        }
    }

    /// The focus to stop `index` of `stops`, or none (nil): the canvas keeps the keys.
    private func focus(_ index: Int?, of stops: [CanvasKeyStop] = []) {
        (focusedStop, focusedRegionStop, focusedControlStop) = (index, nil, nil)
        defer { setNeedsFrame() }
        guard let index else { return }
        switch stops[index] {
        case .control(let control):
            focusedControlStop = control
            if window?.firstResponder !== self { window?.makeFirstResponder(self) }
            control.setNeedsFrame()
            if let element = control.keptAccessibilityElement(in: self) { // VoiceOver goes with it
                NSAccessibility.post(element: element, notification: .focusedUIElementChanged)
            }
        case .view(let view): window?.makeFirstResponder(view)
        case .region(let stop):
            focusedRegionStop = stop
            if window?.firstResponder !== self { window?.makeFirstResponder(self) }
        }
    }

    /// The control with the focus has VoiceOver's focus too.
    override open var accessibilityFocusedUIElement: Any? {
        nonisolated(unsafe) var found: Any?
        MainActor.assumeIsolated { found = focusedControl?.keptAccessibilityElement(in: self) } // AppKit asks on the main thread
        return found ?? super.accessibilityFocusedUIElement
    }

    private func placeKeyProxies() {
        keyProxies.forEach { $0.removeFromSuperview() }
        keyProxies = []
        for (index, stop) in keyStops.enumerated() {
            guard case .view = stop else { continue }
            // Each hands the keys on only as Tab leaves the field past it (⇧Tab to the one before, Tab to the one after).
            // Given them any other way (Tab into the card from before it, or the window choosing a first key view as the
            // sheet turns key) it gives them to its own field: from the "before" one backwards, a login card opened with
            // the caret in Password, the field before Username round the end.
            let before = KeyProxy { [weak self] direction in
                if direction == .selectingPrevious { self?.moveFocus(forward: false, from: index) } else { self?.focusField(index) }
            }
            let after = KeyProxy { [weak self] direction in
                if direction == .selectingNext { self?.moveFocus(forward: true, from: index) } else { self?.focusField(index) }
            }
            for proxy in [before, after] { addSubview(proxy) }
            keyProxies += [before, after]
        }
        linkKeyStops()
    }

    /// Stop `index`'s field given the keys, as a key view beside it was given them by neither Tab nor ⇧Tab; one that cannot
    /// take them (hidden: a field the card has just put away) hands them to the stop before it, as before (`moveFocus`).
    private func focusField(_ index: Int) {
        let stops = keyStops
        if stops.indices.contains(index), reachable(stops[index]) { focus(index, of: stops) } else { moveFocus(forward: false, from: index) }
    }

    /// The window's own key-view loop, before the canvas took it over (nil while it has not).
    private var windowRecalculated: Bool?

    /// Each field between its two key views, again: AppKit's recalculated loop, or a field SwiftUI made anew, loses the
    /// links. While fields are stops, the window does not recalculate its loop (it would undo them); it does again as
    /// it did once there are none.
    private func linkKeyStops() {
        let views = keyStops.compactMap { if case .view(let view) = $0 { view } else { nil } }
        for (view, pair) in zip(views, stride(from: 0, to: keyProxies.count, by: 2)) {
            keyProxies[pair].nextKeyView = view // ⇧Tab from the field: the one before it
            view.nextKeyView = keyProxies[pair + 1]
        }
        guard let window else { return }
        if !views.isEmpty {
            if windowRecalculated == nil { windowRecalculated = window.autorecalculatesKeyViewLoop }
            window.autorecalculatesKeyViewLoop = false
        } else if let was = windowRecalculated {
            window.autorecalculatesKeyViewLoop = was
            windowRecalculated = nil
        }
    }

    override open func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override open func mouseMoved(with event: NSEvent) {
        guard isShown else { return }
        pointerCame = true
        lastPointer = convert(event.locationInWindow, from: nil)
        root?.hover(at: lastPointer)
    }

    /// Entered says nothing hovers: AppKit sends it as a window comes up under a pointer standing still, where SwiftUI lit
    /// nothing (the sidebar's Needs You row in captures). The first move over it hovers.
    override open func mouseEntered(with event: NSEvent) {}

    override open func mouseExited(with _: NSEvent) {
        pointerCame = false
        lastPointer = nil
        root?.hover(at: nil)
    }

    @objc private func keyWindowChanged(_ note: Notification) {
        // Resigned, the pointer's word is gone. Made the key one, nothing is hovered until the pointer moves or AppKit says
        // it entered (as SwiftUI's onHover: a window made key under a still pointer lit the sidebar's row in captures).
        if note.name == NSWindow.didResignKeyNotification { pointerCame = false }
        checkPointer()
        setNeedsFrame()
    }

    // MARK: The pointer where it really is

    /// Where the elements were last told the pointer is.
    private var lastPointer: CGPoint?
    /// The pointer moved over the canvas (or clicked, or scrolled there) and has not left:
    /// only then is anything hovered, as AppKit's tracking areas hover. A window that moves, or a canvas laid out, under
    /// a pointer standing still hovers nothing until it moves.
    private var pointerCame = false
    /// Where the pointer is, in the window, and whether the window is the key one: what tests give instead.
    static var pointerSource: (NSWindow) -> (location: CGPoint, key: Bool) = { ($0.mouseLocationOutsideOfEventStream, $0.isKeyWindow) }

    /// The pointer as it is now, in the canvas: nil when it is not over it, or the window is not the key one (hover is
    /// tracked only there). Unknown (the outer nil) out of any window.
    func realPointer() -> CGPoint?? {
        guard let window else { return nil }
        let (location, key) = Self.pointerSource(window)
        let point = convert(location, from: nil)
        return .some(key && isShown && !isHiddenOrHasHiddenAncestor && bounds.contains(point) ? point : nil)
    }

    /// The elements' hover against the real pointer: what they last heard goes stale when rows move under an old point,
    /// the window moves away under a pointer standing still, or the pointer leaves without a word (no mouseExited while
    /// the window is not the key one). Before each frame, and as the window gains or loses the keys.
    private func checkPointer() {
        guard var real = realPointer() else { return }
        if real == nil { pointerCame = false } // gone: a word of its coming is needed again
        if !pointerCame { real = nil }
        guard real != lastPointer else { return }
        lastPointer = real
        root?.hover(at: real)
    }

    override open func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = root?.menu(at: convert(event.locationInWindow, from: nil), event: event) else { return super.menu(for: event) }
        // When it closes, the row it was for is no longer outlined.
        NotificationCenter.default.addObserver(self, selector: #selector(menuEnded(_:)), name: NSMenu.didEndTrackingNotification, object: menu)
        return menu
    }

    @objc private func menuEnded(_ note: Notification) {
        NotificationCenter.default.removeObserver(self, name: NSMenu.didEndTrackingNotification, object: note.object)
        root?.menuClosed()
    }

    // MARK: Dragging out

    /// What the drag begun last may do where it is dropped.
    private var dragOperation: NSDragOperation = .copy

    /// A drag of `items` begun by `event`, each from its rectangle in the canvas, showing its picture in `images` (none,
    /// the system's), and doing `operation` where it is dropped: copied by default, never moved, as a file is.
    public func beginDrag(_ items: [any NSPasteboardWriting], from rects: [CGRect], images: [NSImage?] = [],
                          operation: NSDragOperation = .copy, event: NSEvent) {
        guard window != nil else { return } // a drag begins in a window
        let rects = rects + Array(repeating: rects.last ?? .zero, count: max(0, items.count - rects.count))
        let dragged = items.indices.map { index in
            let one = NSDraggingItem(pasteboardWriter: items[index])
            one.setDraggingFrame(rects[index], contents: index < images.count ? images[index] : nil)
            return one
        }
        dragOperation = operation
        beginDraggingSession(with: dragged, event: event, source: self)
    }

    // MARK: Dropping in: the elements say what a drag over them would be

    /// A drag carrying one of `types` is offered to the elements under it (`Element.drop`).
    public func acceptsDrops(of types: [NSPasteboard.PasteboardType]) {
        registerForDraggedTypes(types)
    }

    /// A drag is over the view: its elements are told `.exited` once, whether it leaves or ends.
    private var dropping = false

    private func drop(_ phase: DropPhase, _ info: any NSDraggingInfo) -> NSDragOperation {
        root?.drop(phase, info, at: convert(info.draggingLocation, from: nil)) ?? []
    }

    override open func draggingEntered(_ info: any NSDraggingInfo) -> NSDragOperation {
        guard isShown else { return [] }
        dropping = true
        return drop(.entered, info)
    }

    override open func draggingUpdated(_ info: any NSDraggingInfo) -> NSDragOperation {
        drop(.updated, info)
    }

    override open func draggingExited(_ info: (any NSDraggingInfo)?) {
        guard let info else { return } // told again with it as the drag ends
        dropEnded(info)
    }

    override open func performDragOperation(_ info: any NSDraggingInfo) -> Bool {
        !drop(.performed, info).isEmpty
    }

    /// After a drop, or a drag let go elsewhere. Never `super`: NSView is declared to have it, and has none.
    override open func draggingEnded(_ info: any NSDraggingInfo) {
        dropEnded(info)
    }

    private func dropEnded(_ info: any NSDraggingInfo) {
        guard dropping else { return }
        dropping = false
        _ = drop(.exited, info)
    }

    override open func wantsPeriodicDraggingUpdates() -> Bool { false } // told as the pointer moves, not while it stands

    // MARK: A field to type in over the canvas

    private var field: NSTextField?
    private var fieldEnded: ((String?) -> Void)?

    /// A field over `frame` holding `text`, all of it selected, taking the keys, `placeholder` in it while it is empty:
    /// Return or a click away gives what was typed, Escape nil. As a table's cell is edited in place.
    public func edit(_ text: String, in frame: CGRect, font: NSFont, placeholder: String? = nil, ended: @escaping (String?) -> Void) {
        endEditing(commit: false)
        let field = NSTextField(string: text)
        field.placeholderString = placeholder
        (field.font, field.isBordered, field.drawsBackground, field.focusRingType) = (font, false, false, .none)
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.frame = frame
        field.delegate = self
        addSubview(field)
        (self.field, fieldEnded) = (field, ended)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// The field ends: with what was typed (`commit`), else nil.
    public func endEditing(commit: Bool) {
        guard let field else { return }
        let ended = fieldEnded, typed = field.stringValue
        (self.field, fieldEnded) = (nil, nil)
        field.delegate = nil
        let hadKeys = field.currentEditor() != nil
        field.abortEditing()
        field.removeFromSuperview()
        if hadKeys { window?.makeFirstResponder(self) }
        ended?(commit ? typed : nil)
    }

    public var isEditing: Bool { field != nil }

    // MARK: Accessibility: the elements that can be read or pressed are the view's children

    override open func isAccessibilityElement() -> Bool { false }

    /// Its elements, then what VoiceOver reads of the views over it that they did not list (a field `edit` put over a
    /// row, a text view over a line): never its surface or the key views round its fields.
    override open func accessibilityChildren() -> [Any]? {
        guard isShown, !isHiddenOrHasHiddenAncestor else { return [] }
        let elements = root?.accessibilityElements(in: self) ?? []
        let listed = Set(elements.compactMap { ($0 as AnyObject?).map(ObjectIdentifier.init) })
        let over = subviews.filter { !($0 is CanvasSurface) && !($0 is KeyProxy) && !$0.isHidden }
        return elements + NSAccessibility.unignoredChildren(from: over).filter { !listed.contains(ObjectIdentifier($0 as AnyObject)) }
    }
}

/// The view a canvas's frames are drawn in: flipped as the canvas is, its layer the Metal layer, never under the pointer,
/// never read by VoiceOver. A view and not a sublayer, so AppKit places and flips its layer as it did the canvas's own.
@MainActor
final class CanvasSurface: NSView {
    private let device: MTLDevice

    init(frame: CGRect, device: MTLDevice) {
        self.device = device
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = CanvasRenderer.pixelFormat
        layer.isOpaque = false
        layer.framebufferOnly = true
        // Display P3, its values gamma-encoded in 8 bits as sRGB's were: blended premultiplied in that encoding, as AppKit
        // composites, not in linear light (an extended linear space would need half floats and blend otherwise).
        layer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        layer.needsDisplayOnBoundsChange = false
        return layer
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    override func hitTest(_: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

/// A stop of the canvas's Tab order: a control on it, a view over it, or a region of an element's (a row's button).
@MainActor
public enum CanvasKeyStop {
    case control(CanvasControl), view(NSView), region(CanvasRegionStop)
}

/// A region as a stop of the Tab order: by its element, its row (0 for a bar) and its id, found again among the
/// element's `focusRegions()` each time, as regions are made anew.
@MainActor
public struct CanvasRegionStop {
    public private(set) weak var element: Element?
    public let key: Int, id: String

    public init(_ element: Element, key: Int = 0, id: String) {
        (self.element, self.key, self.id) = (element, key, id)
    }

    /// The region as it is now; nil once its element no longer offers it.
    public var region: RowRegion? { element?.focusRegions().first { $0.key == key && $0.region.id == id }?.region }

    func same(_ other: CanvasRegionStop) -> Bool { element === other.element && key == other.key && id == other.id }
}

/// A key view no one sees, between a field and the next stop: given the keys by Tab, it hands them on.
@MainActor
final class KeyProxy: NSView {
    private let focused: (NSWindow.SelectionDirection) -> Void

    init(focused: @escaping (NSWindow.SelectionDirection) -> Void) {
        self.focused = focused
        super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func hitTest(_: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func becomeFirstResponder() -> Bool {
        let direction = window?.keyViewSelectionDirection ?? .directSelection // how it came: Tab, ⇧Tab, or neither
        RunLoop.main.perform { MainActor.assumeIsolated { self.focused(direction) } } // once AppKit is done making it so
        return true
    }
}

extension CanvasView: NSDraggingSource {
    public func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation { dragOperation }
}

extension CanvasView: NSTextFieldDelegate {
    /// Return or a click away: what was typed.
    public func controlTextDidEndEditing(_ note: Notification) {
        guard (note.object as? NSTextField) === field else { return }
        endEditing(commit: true)
    }

    /// Escape: nothing.
    public func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.cancelOperation(_:)), field != nil else { return false }
        endEditing(commit: false)
        return true
    }
}
