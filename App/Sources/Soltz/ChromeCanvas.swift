// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// The window's small pieces of chrome on the canvas (docs/gpu-interface.md): a pane's connecting or ended capsule
/// (`PaneState`), the hint of an empty workspace, the strip's "+" and the active session's state beside it, a minimized
/// floating pane's capsule, and the sidebar's footer. Each is one small canvas, as large as what it shows; the glass
/// round it, its place and its fade stay SwiftUI's. A frame is drawn when what it shows changes, and none at rest: the
/// spinner alone draws while it is in sight, eight frames a second.
struct ChromeCanvas: NSViewRepresentable {
    /// Its canvas's identifier, what the smoke checks find it by.
    let name: String
    /// What it shows: a frame is drawn when this changes.
    let shows: AnyHashable
    /// Its size: as wide as it is given at most (text in it is cut to that).
    let size: CGSize
    /// Seen: false while its pane is in the window unseen, and it draws nothing.
    var shown = true
    var regions: @MainActor (CGRect) -> [RowRegion] = { _ in [] }
    let paint: @MainActor (CGRect, RowState, inout SoltzCanvas.Scene, PaintContext, CanvasView) -> Void

    final class Coordinator {
        var regions: @MainActor (CGRect) -> [RowRegion] = { _ in [] }
        var paint: @MainActor (CGRect, RowState, inout SoltzCanvas.Scene, PaintContext, CanvasView) -> Void = { _, _, _, _, _ in }
        var shows: AnyHashable?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        view.identifier = NSUserInterfaceItemIdentifier(name)
        view.tabWraps = false // Tab goes on to the window's next view
        let parts = RegionsElement(), coordinator = context.coordinator
        parts.regions = { [weak coordinator, weak view] in
            guard let coordinator, let view else { return [] }
            return coordinator.regions(view.bounds)
        }
        parts.paint = { [weak coordinator, weak view] rect, state, scene, paint in
            guard let coordinator, let view else { return }
            coordinator.paint(rect, state, &scene, paint, view)
        }
        view.root = parts
        view.isShown = shown
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.regions, coordinator.paint) = (regions, paint)
        if view.isShown != shown { view.isShown = shown }
        if coordinator.shows != shows {
            coordinator.shows = shows
            (view.root as? RegionsElement)?.rehover() // its parts moved under a pointer standing still
            view.setNeedsFrame()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        CGSize(width: min(size.width, proposal.width ?? size.width), height: size.height)
    }
}

// MARK: - What they draw with

@MainActor
enum Chrome {
    static let body = NSFont.systemFont(ofSize: 11), bodyMedium = NSFont.systemFont(ofSize: 11, weight: .medium)
    private static let texts = CanvasStrip()

    static var scale: CGFloat { NSScreen.main?.backingScaleFactor ?? 2 }

    /// `text` on one line, cut at its end to `width`.
    static func text(_ text: String, _ font: NSFont, _ color: NSColor = .labelColor, width: CGFloat? = nil) -> TextLayout {
        texts.text(text, font, color, width: width)
    }

    /// How far a `Text` of it reaches, as SwiftUI places one after another.
    static func advance(_ text: String, _ font: NSFont) -> CGFloat { Chrome.text(text, font).advance(scale: scale) }

    /// A line's height in `font`, as `TextLayout` (and AppKit) rounds it.
    static func lineHeight(_ font: NSFont) -> CGFloat { Chrome.text("Ag", font).size.height }

    /// A symbol's size as SwiftUI lays an `Image(systemName:)` out at that point size and weight.
    static func symbolSize(_ name: String, size: CGFloat, weight: NSFont.Weight) -> CGSize {
        let key = "\(name)\u{0}\(size)\u{0}\(weight.rawValue)"
        if let have = symbols[key] { return have }
        let made = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: weight))?.size ?? CGSize(width: size, height: size)
        symbols[key] = made
        return made
    }
    private static var symbols: [String: CGSize] = [:]

    /// `laid` in `rect`, its left edge at `x`, centred on the rect's middle as SwiftUI centres a `Text`.
    static func draw(_ laid: TextLayout, x: CGFloat, in rect: CGRect, font: NSFont, ink: Float,
                     _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        scene.text(laid, at: CGPoint(x: x, y: CanvasStrip.top(laid, in: rect, font: font)), cache: paint.cache, scale: paint.scale,
                   appearance: paint.appearance, opacity: ink)
    }

    /// SwiftUI's `Label`: `symbol` at the font's size and weight, `CanvasControls.labelGap` before `title`, cut to
    /// `width` in all; drawn from `x`, centred on `rect`'s middle. Returns how wide it is.
    static func labelWidth(symbol: String, title: String, font: NSFont, weight: NSFont.Weight) -> CGFloat {
        symbolSize(symbol, size: font.pointSize, weight: weight).width + CanvasControls.labelGap + advance(title, font)
    }

    /// `lead`: where SwiftUI puts a `Label` whose leading edge is placed: half a point left of it (home-update.png); a
    /// centred one, where it is (floating-minimized.png).
    static func label(symbol: String, title: String, font: NSFont, weight: NSFont.Weight, x: CGFloat, lead: CGFloat = -0.5, width: CGFloat? = nil,
                      in rect: CGRect, ink: Float, symbolInk: Float, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        let icon = symbolSize(symbol, size: font.pointSize, weight: weight).width
        scene.symbol(symbol, center: CGPoint(x: x + lead + icon / 2, y: rect.midY - symbolRaise), size: font.pointSize, weight: weight,
                     color: paint.color(.labelColor).opacity(symbolInk), cache: paint.cache, scale: paint.scale, monochrome: true)
        let words = Chrome.text(title, font, width: width.map { max($0 - icon - CanvasControls.labelGap, 1) })
        draw(words, x: x + lead + icon + CanvasControls.labelGap, in: rect, font: font, ink: ink, &scene, paint)
    }

    /// A `Label`'s symbol sits this much higher than its middle (a pixel at 2×; home-update.png, files-offline.png,
    /// floating-minimized.png).
    static let symbolRaise: CGFloat = 0.5

    /// A press's look on a plain button: dimmed while held.
    static func pressed(_ state: RowState, _ id: String) -> Float { state.pressedRegion == id ? CanvasControls.iconPressedOpacity : 1 }

    /// More light under the pointer, inside a glass capsule or circle `rect` (`.interactive()` glass brightens).
    static func hover(_ rect: CGRect, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        let tone: Float = paint.isDark ? 1 : 0
        scene.shape(rect, radius: min(rect.width, rect.height) / 2, fill: CanvasColor(r: tone, g: tone, b: tone, a: CanvasControls.pillHoverExtra))
    }
}

/// The small spinner (SwiftUI's `ProgressView` at `.controlSize(.small)`, AppKit's spinning indicator): eight spokes,
/// the lit one going round once a second, a spoke a step, eight frames a second. It asks its canvas for the next step
/// only as it is drawn, so it costs nothing while its canvas draws nothing (out of sight, or its pane unseen).
@MainActor
enum Spinner {
    static let side: CGFloat = 16
    /// Steps a second, and spokes round.
    static let rate = 8.0, spokes = 8
    private static var asked = Set<ObjectIdentifier>()

    /// The step at `time`: which spoke is lit.
    static func step(at time: CFTimeInterval) -> Int { Int(time * rate) % spokes }

    static func paint(center: CGPoint, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext, canvas: CanvasView?,
                      time: CFTimeInterval = CACurrentMediaTime()) {
        let step = step(at: time)
        let rect = CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        scene.image("chrome-spinner-\(step)", in: rect, tint: paint.color(.labelColor).opacity(CanvasInk.swiftUI(.primarySymbol, paint)),
                    cache: paint.cache, scale: paint.scale) { image(step) }
        if let canvas { next(canvas, after: time) }
    }

    /// The spokes with the one at `step` lit, the others fading behind it.
    private static func image(_ step: Int) -> NSImage {
        NSImage(size: CGSize(width: side, height: side), flipped: true) { _ in
            for index in 0..<spokes {
                let behind = (step - index + spokes) % spokes
                let angle = CGFloat(index) * 2 * .pi / CGFloat(spokes)
                let (dx, dy) = (sin(angle), -cos(angle)) // 0 up, clockwise
                let path = NSBezierPath()
                path.move(to: CGPoint(x: 8 + 4.5 * dx, y: 8 + 4.5 * dy))
                path.line(to: CGPoint(x: 8 + 7 * dx, y: 8 + 7 * dy))
                (path.lineWidth, path.lineCapStyle) = (2, .round)
                NSColor(white: 0, alpha: 1 - 0.1 * CGFloat(behind)).setStroke()
                path.stroke()
            }
            return true
        }
    }

    /// A frame at the next step. A window covered draws none it can show: once a second then, so the spinner is going
    /// once it is uncovered.
    private static func next(_ canvas: CanvasView, after time: CFTimeInterval) {
        let id = ObjectIdentifier(canvas)
        guard !asked.contains(id) else { return }
        asked.insert(id)
        let seen = canvas.window?.occlusionState.contains(.visible) == true
        let wait = seen ? (floor(time * rate) + 1) / rate - time : 1
        DispatchQueue.main.asyncAfter(deadline: .now() + max(wait, 0.01)) { [weak canvas] in
            MainActor.assumeIsolated {
                asked.remove(id)
                canvas?.setNeedsFrame()
            }
        }
    }
}

// MARK: - A pane's connecting or ended capsule

/// What a pane says while it connects or once its session ended (`PaneStateCanvas`): nil while it is attached.
struct PaneState: Hashable {
    enum Action: String { case reconnect, cancel }
    var title: String
    /// Connecting: the spinner; else the ended session's stop sign.
    var spinning: Bool
    /// Why it waits, in the secondary colour.
    var note: String?
    var actions: [Action] = []
    /// Reconnect while the automatic one waits: it starts the retries over, and says so.
    var startsOver = false

    init(title: String, spinning: Bool, note: String? = nil, actions: [Action] = [], startsOver: Bool = false) {
        (self.title, self.spinning, self.note, self.actions, self.startsOver) = (title, spinning, note, actions, startsOver)
    }

    @MainActor init?(_ session: TerminalSession) {
        guard session.ended || !session.isAttached else { return nil }
        if session.ended {
            // An SSH tab whose shell exited has closed; a failed or given-up one offers Reconnect.
            let reconnectable = session.dropped && session.args != nil
            self.init(title: reconnectable ? "Disconnected" : "Session ended", spinning: false, actions: reconnectable ? [.reconnect] : [])
        } else {
            // upstream's overlay while connecting, the automatic reconnect's waits included (ConnectionStatusPanel).
            let note: String? = switch session.reconnectWait {
            case .offline?: "You’re offline — reconnecting when the network is back"
            case .slow?: "Host still unreachable — retrying every 30 seconds"
            case nil: nil
            }
            self.init(title: QuickConnectView.label(for: session.step), spinning: true, note: note,
                      actions: (session.autoReconnecting ? [.reconnect] : []) + (session.args != nil ? [.cancel] : []),
                      startsOver: session.autoReconnecting)
        }
    }

    // The SwiftUI capsule's measures: an HStack 10 apart in `Theme.chrome`, small buttons.
    @MainActor static var font: NSFont { CanvasFonts.chrome }
    static let spacing: CGFloat = 10, button: CGFloat = 20, symbol = "stop.circle"

    static func title(_ action: Action) -> String { action == .reconnect ? "Reconnect" : "Cancel" }

    /// Its parts from the left, in a capsule's content `height` tall.
    @MainActor func layout() -> (size: CGSize, icon: CGRect, title: CGRect, note: CGRect?, actions: [(Action, CGRect)]) {
        let font = Self.font
        let sign = Chrome.symbolSize(Self.symbol, size: font.pointSize, weight: .medium).height.rounded(.up) // the stop sign's 13 (files-offline.png: a capsule 25 tall)
        let height = max(Chrome.lineHeight(font), spinning ? Spinner.side : sign, actions.isEmpty ? 0 : Self.button)
        var x: CGFloat = 0
        func next(_ width: CGFloat) -> CGRect {
            defer { x += width + Self.spacing }
            return CGRect(x: x, y: 0, width: width, height: height)
        }
        let iconWidth = spinning ? Spinner.side : Chrome.symbolSize(Self.symbol, size: font.pointSize, weight: .medium).width
        let icon = CGRect(x: 0, y: 0, width: iconWidth, height: height)
        x = iconWidth + CanvasControls.labelGap
        let title = next(Chrome.advance(title, font))
        let note = self.note.map { next(Chrome.advance($0, font)) }
        let actions = actions.map { ($0, next(CanvasControls.pillSize(.title(Self.title($0)), font: font, height: Self.button).width)) }
        // SwiftUI's label is half a point narrower than its parts (files-offline.png): each part half a point left.
        let shift = { (rect: CGRect) in rect.offsetBy(dx: -0.5, dy: 0) }
        return (CGSize(width: max(x - Self.spacing - 0.5, 0), height: height), shift(icon), shift(title), note.map(shift), actions.map { ($0.0, shift($0.1)) })
    }

    @MainActor func regions(_ act: @escaping @MainActor (Action) -> Void) -> [RowRegion] {
        let laid = layout()
        var regions = [RowRegion(id: "title", rect: laid.title, accessibilityLabel: title, accessibilityRole: .staticText)]
        if let note, let rect = laid.note { regions.append(RowRegion(id: "note", rect: rect, accessibilityLabel: note, accessibilityRole: .staticText)) }
        for (action, rect) in laid.actions {
            let tip = action == .reconnect && startsOver ? "Try now; the retries start over from the shortest wait" : nil
            regions.append(RowRegion(id: action.rawValue, rect: CGRect(x: rect.minX, y: rect.midY - Self.button / 2, width: rect.width, height: Self.button),
                                     toolTip: tip, accessibilityLabel: Self.title(action), press: { _ in act(action) }, keyFocus: true,
                                     focusRadius: Self.button / 2))
        }
        return regions
    }

    @MainActor func paint(_ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext, canvas: CanvasView?) {
        let laid = layout(), font = Self.font
        let row = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
        if spinning {
            Spinner.paint(center: CGPoint(x: rect.minX + laid.icon.midX, y: row.midY), &scene, paint, canvas: canvas)
        } else {
            scene.symbol(Self.symbol, center: CGPoint(x: rect.minX + laid.icon.midX, y: row.midY - Chrome.symbolRaise), size: font.pointSize, weight: .medium,
                         color: paint.color(.labelColor).opacity(CanvasInk.swiftUI(.primarySymbol, paint)), cache: paint.cache,
                         scale: paint.scale, monochrome: true)
        }
        Chrome.draw(Chrome.text(title, font), x: rect.minX + laid.title.minX, in: row, font: font, ink: CanvasInk.swiftUI(.primary, paint), &scene, paint)
        if let note, let at = laid.note {
            Chrome.draw(Chrome.text(note, font, .secondaryLabelColor), x: rect.minX + at.minX, in: row, font: font,
                        ink: CanvasInk.swiftUI(.secondary, paint), &scene, paint)
        }
        for (action, box) in laid.actions {
            let pill = CGRect(x: rect.minX + box.minX, y: row.midY - Self.button / 2, width: box.width, height: Self.button)
            CanvasControls.pill(.title(Self.title(action)), font: font, in: pill,
                                state: ControlState(hovered: state.hoveredRegion == action.rawValue, pressed: state.pressedRegion == action.rawValue),
                                &scene, paint)
        }
    }
}

/// A pane's connecting or ended capsule on the canvas, over the pane's bottom: glass round it (SwiftUI's), fading in
/// and out. Its spinner turns only while the pane is seen.
struct PaneStateCanvas: View {
    let session: TerminalSession
    var hidden = false
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let state = PaneState(session)
        Group {
            if let state {
                let size = state.layout().size
                ChromeCanvas(name: "pane-state", shows: state, size: size, shown: !hidden,
                             regions: { _ in state.regions(act) },
                             paint: { rect, row, scene, paint, canvas in state.paint(rect, row, &scene, paint, canvas: canvas) })
                    .frame(width: size.width, height: size.height)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
                    .padding(12)
                    .transition(Theme.paneArrival) // a fade: a scale gave the canvas a new size each frame
            }
        }
        .animation(Theme.motion, value: state != nil)
    }

    private func act(_ action: PaneState.Action) {
        switch action {
        case .reconnect: workspace.reconnect(session)
        case .cancel: session.connectTask?.cancel()
        }
    }
}

// MARK: - The empty workspace's hint

struct EmptyHintCanvas: View {
    static let words = "Double-click a host to connect, or drag it here"

    var body: some View {
        let laid = Chrome.text(Self.words, Chrome.body, .secondaryLabelColor)
        ChromeCanvas(name: "empty-hint", shows: Self.words, size: CGSize(width: laid.advance(scale: Chrome.scale), height: laid.size.height),
                     regions: { rect in [RowRegion(id: "hint", rect: rect, accessibilityLabel: Self.words, accessibilityRole: .staticText)] },
                     paint: { rect, _, scene, paint, _ in
                         // On the window's glass, not a card's: its vibrancy draws the grey stronger (home.png: the old's ink 1.51 of
                         // `.secondary`'s in dark, 1.2 in light).
                         Chrome.draw(laid, x: rect.minX, in: rect, font: Chrome.body, ink: 1.03, &scene, paint)
                     })
            .fixedSize()
    }
}

// MARK: - The strip's "+" and the session's state

/// "+" beside the strip: a click asks what to open (`Workspace.askNewTab`, the menu ⇧⌘+ shows); the tint ring while a
/// drag would land at the strip's end.
struct NewTabCanvas: View {
    let atEnd: Bool
    let ask: @MainActor () -> Void

    var body: some View {
        let side = Theme.tabBar
        ChromeCanvas(name: "new-tab", shows: atEnd, size: CGSize(width: side, height: side),
                     regions: { rect in
                         [RowRegion(id: "plus", rect: rect, toolTip: "New tab where the pane on screen is: a terminal, an agent, an editor, files or a page (⇧⌘+)",
                                    accessibilityLabel: "New Tab", accessibilityRole: .menuButton, press: { _ in ask() },
                                    pressesOnMouseDown: true, keyFocus: true, focusRadius: side / 2)]
                     },
                     paint: { rect, state, scene, paint, _ in
                         if state.hoveredRegion == "plus" { Chrome.hover(rect, &scene, paint) }
                         scene.symbol("plus", center: CGPoint(x: rect.midX, y: rect.midY), size: CanvasFonts.chromeStrong.pointSize, weight: .semibold,
                                      color: paint.color(.labelColor).opacity(CanvasInk.swiftUI(.primarySymbol, paint) * Chrome.pressed(state, "plus")),
                                      cache: paint.cache, scale: paint.scale, monochrome: true)
                         if atEnd { scene.shape(rect, radius: rect.width / 2, border: paint.color(.controlAccentColor), width: 2) }
                     })
            .frame(width: side, height: side)
    }
}

/// The active session's state at the bar's end: its connection, or the multiplexer it attached.
struct StatusCanvas: View {
    let status: String

    var body: some View {
        let font = CanvasFonts.chromeRegular, laid = Chrome.text(status, font, .secondaryLabelColor)
        ChromeCanvas(name: "bar-status", shows: status, size: CGSize(width: laid.advance(scale: Chrome.scale), height: laid.size.height),
                     regions: { rect in [RowRegion(id: "status", rect: rect, accessibilityLabel: status, accessibilityRole: .staticText)] },
                     paint: { rect, _, scene, paint, _ in
                         // Cut to the room the bar leaves it, as a `Text` of one line is.
                         let cut = rect.width + 0.5 < laid.advance(scale: paint.scale) ? Chrome.text(status, font, .secondaryLabelColor, width: rect.width) : laid
                         Chrome.draw(cut, x: rect.minX, in: rect, font: font, ink: CanvasInk.swiftUI(.secondary, paint), &scene, paint)
                     })
    }
}

// MARK: - A minimized floating pane

/// A minimized floating pane's capsule: its symbol and name in glass (`Pill`'s), a click brings its card back.
struct MinimizedCapsuleCanvas: View {
    let title: String
    let symbol: String
    let show: @MainActor () -> Void

    static let font = CanvasFonts.chrome

    var body: some View {
        let height = Theme.capsuleHeight, font = Self.font
        let label = min(Chrome.labelWidth(symbol: symbol, title: title, font: font, weight: .medium), Theme.floatingCapsule)
        ChromeCanvas(name: "floating-capsule", shows: [title, symbol], size: CGSize(width: (label + height).rounded(.up), height: height),
                     regions: { rect in
                         [RowRegion(id: "show", rect: rect, toolTip: "Show \(title)", accessibilityLabel: title, press: { _ in show() },
                                    keyFocus: true, focusRadius: height / 2)]
                     },
                     paint: { rect, state, scene, paint, _ in
                         if state.hoveredRegion == "show" { Chrome.hover(rect, &scene, paint) }
                         let dim = state.pressedRegion == "show" ? CanvasControls.pressedOpacity : 1
                         Chrome.label(symbol: symbol, title: title, font: font, weight: .medium, x: rect.minX + (rect.width - label) / 2, lead: 0, width: label,
                                      in: rect, ink: CanvasInk.swiftUI(.primary, paint) * dim,
                                      symbolInk: CanvasInk.swiftUI(.primarySymbol, paint) * 0.89 * dim, &scene, paint) // a Pill's symbol: 1.12 of the old's ink at .primarySymbol
                     })
            .frame(height: height)
            .glassEffect(.regular, in: .capsule)
    }
}

// MARK: - The sidebar's footer

/// Under the hosts: a line, then the update on offer or the app's promise, and Settings.
struct HomeFooterCanvas: View {
    @Environment(Workspace.self) private var workspace

    static let line: CGFloat = 7, note = "No account. Free, forever.", updateSymbol = "arrow.down.circle.fill"

    var body: some View {
        let release = workspace.updates.available
        let size = CGSize(width: Theme.sidebarWidth, height: Self.line + 1 + Theme.footerHeight)
        ChromeCanvas(name: "home-footer", shows: release?.version, size: size,
                     regions: { rect in regions(rect, release) },
                     paint: { rect, state, scene, paint, _ in draw(rect, state, release?.version, &scene, paint) })
            .frame(width: size.width, height: size.height)
    }

    private static func row(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: rect.minY + line + 1, width: rect.width, height: Theme.footerHeight)
    }

    /// Where a plain button's label is: its words' line, centred in the row.
    private static func label(x: CGFloat, width: CGFloat, in row: CGRect) -> CGRect {
        let height = Chrome.lineHeight(Chrome.bodyMedium)
        return CGRect(x: x, y: row.midY - height / 2, width: width, height: height)
    }

    private func regions(_ rect: CGRect, _ release: Updates.Release?) -> [RowRegion] {
        let row = Self.row(rect), inset = Theme.cardInset
        let settings = Chrome.advance("Settings", Chrome.bodyMedium)
        var regions: [RowRegion] = []
        if let release {
            let width = Chrome.labelWidth(symbol: Self.updateSymbol, title: "Update to \(release.version)", font: Chrome.bodyMedium, weight: .medium)
            regions.append(RowRegion(id: "update", rect: Self.label(x: row.minX + inset, width: width, in: row),
                                     toolTip: "Soltz \(release.version) is available; opens its download page",
                                     accessibilityLabel: "Update to \(release.version)", press: { [workspace] _ in workspace.updates.open(release) },
                                     keyFocus: true))
        } else {
            regions.append(RowRegion(id: "note", rect: Self.label(x: row.minX + inset, width: Chrome.advance(Self.note, Chrome.body), in: row),
                                     accessibilityLabel: Self.note, accessibilityRole: .staticText))
        }
        regions.append(RowRegion(id: "settings", rect: Self.label(x: row.maxX - inset - settings, width: settings, in: row),
                                 toolTip: "Terminal font and size", accessibilityLabel: "Settings",
                                 press: { [workspace] _ in workspace.showingSettings = true }, keyFocus: true))
        return regions
    }

    private func draw(_ rect: CGRect, _ state: RowState, _ version: String?, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        // SwiftUI's Divider on the card, measured on home.png: 67 on 47 in dark, 222 on 242 in light.
        let tone: Float = paint.isDark ? 1 : 0
        scene.shape(CGRect(x: rect.minX + Theme.rowInset, y: rect.minY + Self.line, width: rect.width - 2 * Theme.rowInset, height: 1),
                    fill: CanvasColor(r: tone, g: tone, b: tone, a: paint.isDark ? 0.096 : 0.083))
        let row = Self.row(rect), inset = Theme.cardInset, primary = CanvasInk.swiftUI(.primary, paint)
        if let version {
            let dim = Chrome.pressed(state, "update")
            Chrome.label(symbol: Self.updateSymbol, title: "Update to \(version)", font: Chrome.bodyMedium, weight: .medium, x: row.minX + inset,
                         in: row, ink: primary * dim, symbolInk: CanvasInk.swiftUI(.primarySymbol, paint) * dim, &scene, paint)
        } else {
            Chrome.draw(Chrome.text(Self.note, Chrome.body, .secondaryLabelColor), x: row.minX + inset, in: row, font: Chrome.body,
                        ink: CanvasInk.swiftUI(.secondary, paint), &scene, paint)
        }
        let settings = Chrome.text("Settings", Chrome.bodyMedium)
        Chrome.draw(settings, x: row.maxX - inset - settings.advance(scale: paint.scale), in: row, font: Chrome.bodyMedium,
                    ink: primary * Chrome.pressed(state, "settings"), &scene, paint)
    }
}
