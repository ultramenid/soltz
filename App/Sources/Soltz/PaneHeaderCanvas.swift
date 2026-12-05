// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// Theme's type as the canvas lays it out: the same faces and sizes as the SwiftUI fonts it stands for.
@MainActor
enum CanvasFonts {
    static let chrome = NSFont.systemFont(ofSize: 10, weight: .medium)
    static let chromeStrong = NSFont.systemFont(ofSize: 10, weight: .semibold)
    static let chromeRegular = NSFont.systemFont(ofSize: 10)
    /// `Theme.chromeRegular.monospaced()`.
    static let chromeMono = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
    /// `Theme.chrome.monospacedDigit()`.
    static let chromeDigits = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)

    /// `font` in italics, as SwiftUI's `.italic()`.
    static func italic(_ font: NSFont) -> NSFont {
        NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.italic), size: font.pointSize) ?? font
    }
}

/// What the bars and headers on the canvas share: text laid out once for a string, a font, a colour and a width; widths
/// shared as SwiftUI's HStack shares them; and values that glide as `Theme.motion` moves them.
@MainActor
final class CanvasStrip {
    weak var canvas: CanvasView?
    private var texts: [String: TextLayout] = [:]
    private var springs: [String: SoltzCanvas.Spring<CGFloat>] = [:]
    /// While a frame is painted, a spring set to its target at once asks no frame more.
    private var painting = false

    /// `text` on one line, cut by `truncation` to `width` (nil: as long as it is).
    func text(_ text: String, _ font: NSFont, _ color: NSColor, width: CGFloat? = nil, truncation: Truncation = .tail) -> TextLayout {
        let key = "\(text)\u{0}\(font.fontName)\u{0}\(font.pointSize)\u{0}\(color)\u{0}\(width.map { Int(($0 * 4).rounded()) } ?? -1)\u{0}\(truncation)"
        if let have = texts[key] { return have }
        if texts.count > 600 { texts.removeAll(keepingCapacity: true) }
        let made = TextLayout(text, font: font, color: color, width: width.map { max($0, 1) }, truncation: truncation)
        texts[key] = made
        return made
    }

    /// How wide SwiftUI makes a one-line `Text` of `string` in `font` (`TextLayout.advance(scale:)`: rounded up to the
    /// pixel), its layout the one `text` keeps.
    func advance(_ string: String, _ font: NSFont) -> CGFloat {
        text(string, font, .labelColor).advance(scale: canvas?.window?.backingScaleFactor ?? 2)
    }

    static func advance(_ string: String, _ font: NSFont, scale: CGFloat) -> CGFloat {
        TextLayout(string, font: font).advance(scale: scale)
    }

    /// A cut text's width in a row: its advance, rounded up to the pixel (`TextLayout.advance(scale:)`).
    func advance(of laid: TextLayout) -> CGFloat { laid.advance(scale: canvas?.window?.backingScaleFactor ?? 2) }

    /// Where a line's top goes for it to be centred in `rect` as SwiftUI centres a `Text`: its line box, no more.
    static func top(_ text: TextLayout, in rect: CGRect, font: NSFont = CanvasFonts.chrome) -> CGFloat {
        rect.midY - text.size.height / 2 - raise(font)
    }

    /// How much higher SwiftUI puts a `Text`'s baseline than `TextLayout`: its ascent as it is, where the layout rounds
    /// it up to the point (10 points of the system font: 9.67 against 10, a pixel lower at 2×).
    static func raise(_ font: NSFont) -> CGFloat { font.ascender.rounded(.up) - font.ascender }

    /// The widths SwiftUI's HStack gives views that share `room`: the least flexible (the shortest) first, each offered
    /// an equal part of what is left, and taking what `take` says it takes of that offer.
    static func share(_ ideals: [CGFloat], room: CGFloat, take: (Int, CGFloat) -> CGFloat) -> [CGFloat] {
        var left = max(room, 0), widths = ideals.map { _ in CGFloat(0) }
        let order = ideals.indices.sorted { ideals[$0] < ideals[$1] }
        for (done, index) in order.enumerated() {
            let offer = left / CGFloat(order.count - done)
            widths[index] = ideals[index] <= offer ? ideals[index] : min(take(index, offer), offer.rounded(.up))
            left = max(left - widths[index], 0)
        }
        return widths
    }

    /// The value named `id`, gliding to `target` as `Theme.motion` does (at once under Reduce Motion and in tests).
    /// It starts at `from` the first time it is asked.
    func glide(_ id: String, to target: CGFloat, from: CGFloat? = nil) -> CGFloat {
        let spring = springs[id] ?? {
            let made = SoltzCanvas.Spring<CGFloat>(from ?? target)
            made.onChange = { [weak self] _ in
                guard let self, !painting else { return }
                canvas?.setNeedsFrame()
            }
            springs[id] = made
            return made
        }()
        if spring.target != target {
            spring.response = Theme.motion == nil ? nil : 0.3
            spring.move(to: target, in: canvas)
        }
        return spring.value
    }

    /// Starts a glide from `from` to `to` again.
    func restart(_ id: String, from: CGFloat, to: CGFloat) {
        springs[id]?.jump(to: from)
        _ = glide(id, to: to, from: from)
    }

    func paint(_ body: () -> Void) {
        painting = true
        body()
        painting = false
    }

    // MARK: Painters of the app's own looks

    /// `PaneButton`: its symbol at 11 points, 0.6 strong and whole under the pointer, a quiet circle arriving under it
    /// (`Theme.arrival`), a little smaller while pressed; faint and still while disabled. `replacing` a symbol, the old
    /// one goes smaller and fainter as the new one comes (`.contentTransition(.symbolEffect(.replace))`).
    static func paneButton(_ symbol: String, in rect: CGRect, hover: CGFloat, press: CGFloat, enabled: Bool,
                           replacing: (symbol: String, done: CGFloat)? = nil, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        // The app's one look (`CanvasControls.paneButton`); only Maximize turning into Restore is drawn here.
        guard let replacing, replacing.done < 0.99 else {
            CanvasControls.paneButton(symbol, in: rect, hover: hover, press: press, enabled: enabled, &scene, paint)
            return
        }
        let scale = 1 - 0.1 * press
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if enabled, hover > 0.01 {
            let side = Theme.paneButton * scale * (0.97 + 0.03 * hover)
            scene.shape(CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), radius: side / 2,
                        fill: paint.color(.tertiarySystemFill).opacity(Float(hover)))
        }
        let ink = (enabled ? 0.6 + 0.4 * Float(hover) : 0.3) * CanvasInk.swiftUI(.primarySymbol, paint)
        func draw(_ name: String, _ size: CGFloat, _ opacity: Float) {
            scene.symbol(name, center: center, size: Theme.paneIcon * size, weight: .regular, color: paint.color(.labelColor).opacity(ink * opacity),
                         cache: paint.cache, scale: paint.scale, monochrome: true)
        }
        draw(replacing.symbol, scale * (1 - 0.2 * replacing.done), Float(1 - replacing.done))
        draw(symbol, scale * (0.8 + 0.2 * replacing.done), Float(replacing.done))
    }

    /// The menu of what a new pane is to be, asked from `session` for `placement`: `newTabMenu`'s items.
    static func newMenu(_ workspace: Workspace, from session: TerminalSession, _ placement: Placement) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for choice in workspace.newChoices(from: session, placement) {
            if choice.parted { menu.addItem(.separator()) }
            let action = MenuAction(choice.run)
            let item = NSMenuItem(title: choice.title, action: #selector(MenuAction.run), keyEquivalent: "")
            (item.target, item.representedObject) = (action, action) // the item keeps it: a target is not retained
            item.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
            item.isEnabled = choice.enabled
            menu.addItem(item)
        }
        return menu
    }

    /// The drag of a pane by its header: the app's `Dragged`, with its chip at the pointer, as a file's is.
    static func paneDrag(_ id: String, title: String, symbol: String, at point: CGPoint, in view: NSView) -> CanvasDrag? {
        guard let data = try? JSONEncoder().encode(Dragged(kind: .pane, id: id)) else { return nil }
        let item = NSPasteboardItem()
        item.setData(data, forType: Dragged.pasteboardType)
        var image: NSImage?
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let renderer = ImageRenderer(content: DragChip(title: title, systemImage: symbol).environment(\.colorScheme, dark ? .dark : .light))
            renderer.scale = view.window?.backingScaleFactor ?? 2
            image = renderer.nsImage
        }
        let size = image?.size ?? CGSize(width: 1, height: 1)
        return CanvasDrag(items: [item], image: image, frame: CGRect(x: point.x - 8, y: point.y - size.height / 2, width: size.width, height: size.height))
    }
}

/// Its children as they are, and what VoiceOver says of their parts made right where a region cannot say it: one that
/// is on (selected), the actions a part has (`tune`). It keeps where the pointer is, to tell its children again once
/// what is under it has changed though the pointer has not moved (`rehover`).
@MainActor
final class AccessibilityTuning: Element {
    var tune: (CanvasAccessibilityElement) -> Void = { _ in }
    private var pointer: CGPoint?

    override func hover(at point: CGPoint?) {
        pointer = point
        super.hover(at: point)
    }

    /// What is under a pointer standing still changed: the hovered part, its look and its tooltip follow.
    func rehover() { if pointer != nil { super.hover(at: pointer) } }

    override func accessibilityElements(in view: NSView) -> [Any] {
        let elements = super.accessibilityElements(in: view)
        for case let element as CanvasAccessibilityElement in elements { tune(element) }
        return elements
    }
}

/// What a pane's header shows: the terminal's (`PaneHeader`) or the editor's (`EditorPane.header`). What it shows is
/// read in a view's body (`PaneHeaderCanvas`, `EditorHeaderCanvas`), so that a change of it updates the header.
struct HeaderShows: Equatable {
    enum Lead: Equatable {
        /// The terminal's: its agent's mark, else a chevron.
        case mark(TerminalSession.Agent?, program: String?)
        /// The editor's: a `Label`'s icon before the title, the title and it the drag handle.
        case icon(String)
    }

    var lead: Lead
    /// The pane's id (`shortID`), before the title.
    var id: String?
    var title: String
    /// The folder (head first cut), or the file shown.
    var detail: String?
    /// The drag chip's symbol.
    var chip: String
    var ports: [Int] = []
    var floating = false
    var isSplit = false
    /// Nil: told by the header's own width (`Theme.paneNarrow`).
    var narrow: Bool?
    var maximized = false
    /// A page's Back, Forward and Reload, after its title (`WebPane`).
    var nav: [NavItem] = []
    /// A page's address field takes the room between them and the pane's buttons: it is SwiftUI's, laid over it.
    var field = false
    /// The title's tooltip (a Files pane's `label · SFTP`).
    var help: String?

    /// A button of the page's own, pressed through `HeaderCanvas.navigate`.
    struct NavItem: Equatable {
        let id: String
        let symbol: String
        let title: String
        var enabled = true
    }

    var isEditor: Bool {
        if case .icon = lead { return true }
        return false
    }
}

/// A pane's header on the canvas (`PaneHeader`): its agent's mark, its id, title and folder (the handle a pane is
/// dragged by), a page on a port its programs serve, and its buttons. Drawn when what it shows changes, not otherwise.
struct PaneHeaderCanvas: View {
    let session: TerminalSession
    let floating: Bool
    let isSplit: Bool
    let narrow: Bool
    let hidden: Bool
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let shows = HeaderShows(lead: .mark(session.agent, program: session.program), id: session.shortID, title: workspace.label(of: session),
                                detail: session.cwd.map(PaneCard.abbreviated), chip: "terminal",
                                ports: narrow || floating ? [] : Array(session.ports.prefix(2)), floating: floating, isSplit: isSplit,
                                narrow: narrow, maximized: workspace.layout.maximizedPaneId != nil)
        HeaderCanvas(shows: shows, hidden: hidden, session: session, workspace: workspace).frame(height: Theme.paneHeader)
    }
}

/// The editor pane's own header (`EditorPane.header`) on the canvas: its name (the handle), the file shown, its buttons.
struct EditorHeaderCanvas: View {
    let session: TerminalSession
    let page: EditorPage
    @Environment(Workspace.self) private var workspace

    var body: some View {
        let file = page.current.map { page.open[$0] } ?? nil
        let floating = workspace.floating.contains(session.id)
        let shows = HeaderShows(lead: .icon(TerminalSession.editorSymbol), title: session.name ?? fileName(page.root),
                                detail: file.map { EditorPane.relative($0.path, to: page.root) + ($0.dirty ? " ●" : "") },
                                chip: TerminalSession.editorSymbol, floating: floating,
                                isSplit: !floating && workspace.layout.root?.isSplit == true, narrow: nil,
                                maximized: workspace.layout.maximizedPaneId != nil)
        HeaderCanvas(shows: shows, hidden: false, session: session, workspace: workspace).frame(height: Theme.paneHeader)
    }
}

struct HeaderCanvas: NSViewRepresentable {
    let shows: HeaderShows
    let hidden: Bool
    let session: TerminalSession
    let workspace: Workspace
    /// A press of one of `shows.nav`, by its id.
    var navigate: @MainActor (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        view.tabWraps = false // Tab past the last button goes on to the window's next view, as past a SwiftUI button
        let coordinator = context.coordinator
        let element = RegionsElement()
        element.regions = { [weak coordinator] in coordinator?.regions() ?? [] }
        element.paint = { [weak coordinator] rect, state, scene, paint in coordinator?.paint(rect, state, &scene, paint) }
        element.drag = { [weak coordinator, weak view] point in
            guard let coordinator, let view else { return nil }
            return coordinator.drag(at: point, in: view)
        }
        view.root = AccessibilityTuning(children: [element])
        coordinator.strip.canvas = view
        coordinator.element = element
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.session, coordinator.workspace, coordinator.navigate) = (session, workspace, navigate)
        (coordinator.part.session, coordinator.part.workspace) = (session, workspace)
        if view.isShown == hidden { view.isShown = !hidden }
        coordinator.unseen(hidden, view)
        guard shows != coordinator.shows else { return }
        coordinator.update(shows)
        view.setNeedsFrame()
        (view.root as? AccessibilityTuning)?.rehover()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: Theme.paneHeader)
    }

    typealias Button = PaneButtonsPart.Button

    /// Where everything is, for a width: what is painted and what is hit are one place.
    struct Laid {
        var width: CGFloat = -1
        /// The window's scale it was laid out at: texts advance by whole pixels (`TextLayout.advance(scale:)`).
        var scale: CGFloat = 0
        var mark = CGRect.zero
        var id: (rect: CGRect, text: TextLayout)?
        var title: (rect: CGRect, text: TextLayout)?
        var detail: (rect: CGRect, text: TextLayout)?
        var ports: [(port: Int, rect: CGRect)] = []
        var nav: [(item: HeaderShows.NavItem, rect: CGRect)] = []
        /// The page's address field, laid over this by SwiftUI.
        var field: CGRect?
        var buttons: [(button: Button, rect: CGRect)] = []
        /// What drags the pane.
        var handle = CGRect.zero
    }

    @MainActor final class Coordinator {
        #if SOLTZ_HARNESS
        /// Every header made, for the smoke check: a pane floated or brought back is a header made anew, beside the old
        /// one until SwiftUI lets it go.
        static let all = NSHashTable<Coordinator>.weakObjects()

        /// The header of the pane of session `id` that is in a window and seen.
        static func find(_ id: String) -> Coordinator? {
            all.allObjects.last { coordinator in
                guard coordinator.session?.id == id, let canvas = coordinator.strip.canvas else { return false }
                return canvas.window != nil && !canvas.isHiddenOrHasHiddenAncestor && canvas.isShown
            }
        }
        #endif
        var shows: HeaderShows?
        var session: TerminalSession?
        var workspace: Workspace?
        var navigate: @MainActor (String) -> Void = { _ in }
        let strip = CanvasStrip()
        lazy var part = PaneButtonsPart(strip: strip)
        weak var element: RegionsElement?
        private(set) var laid = Laid()
        /// The folder before the last change, fading out while the new one fades in.
        private var leaving: String?
        private var bounceStart: CFTimeInterval?
        private(set) var bounce: CGFloat = 1

        static let padding = (leading: CGFloat(12), trailing: CGFloat(4)), spacing: CGFloat = 6, buttonGap: CGFloat = 2
        static let portHeight: CGFloat = 18
        /// A page's title, with its icon, at most (`WebPane`'s `.frame(maxWidth: 160)`).
        static let webTitle: CGFloat = 160
        /// SwiftUI's `Label`: its icon, then this much room, then its title (measured).
        static let labelGap: CGFloat = 8

        private var hiding: DispatchWorkItem?

        /// A pane out of sight (another tab's, one behind a maximized pane): its header hidden from AppKit too, once it
        /// has faded, so VoiceOver, the pointer and tooltips do not find it; seen again, at once. As `ClickObserving`.
        func unseen(_ hidden: Bool, _ view: CanvasView) {
            hiding?.cancel()
            hiding = nil
            guard hidden else {
                if view.isHidden { view.isHidden = false }
                return
            }
            guard !view.isHidden else { return }
            guard Theme.motion != nil else { return view.isHidden = true }
            let work = DispatchWorkItem { [weak view] in view?.isHidden = true }
            hiding = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }

        func update(_ new: HeaderShows) {
            let old = shows
            shows = new
            laid.width = -1
            #if SOLTZ_HARNESS
            Self.all.add(self)
            #endif
            guard let old else { return }
            if old.detail != new.detail {
                leaving = old.detail
                strip.restart("detail", from: 0, to: 1)
            }
            part.changed(maximized: old.maximized, to: new.maximized)
            // One bounce as an agent starts to ask, and as it stops (`AgentMark`'s keyframes), not under Reduce Motion.
            if Self.asking(old) != Self.asking(new), Theme.motion != nil, let canvas = strip.canvas {
                let start = CACurrentMediaTime()
                bounceStart = start
                canvas.animate { [weak self] now in
                    guard let self, bounceStart == start else { return false }
                    let t = now - start
                    bounce = Self.bounce(at: t)
                    canvas.setNeedsFrame()
                    if t >= 0.34 { bounceStart = nil }
                    return bounceStart != nil
                }
            }
        }

        private static func asking(_ shows: HeaderShows) -> Bool {
            if case .mark(let agent, _) = shows.lead { return agent == .asking }
            return false
        }

        /// `AgentMark`'s bounce: to 1.3 in 0.12 s, back to 1 in 0.22.
        static func bounce(at t: CFTimeInterval) -> CGFloat {
            func ease(_ x: Double) -> Double { let x = min(max(x, 0), 1); return x * x * (3 - 2 * x) }
            return CGFloat(t < 0.12 ? 1 + 0.3 * ease(t / 0.12) : 1.3 - 0.3 * ease((t - 0.12) / 0.22))
        }

        /// `PaneButtons` for this pane as it is now.
        func buttons(narrow: Bool) -> [Button] {
            guard let shows else { return [] }
            return part.buttons(floating: shows.floating, isSplit: shows.isSplit, narrow: narrow, maximized: shows.maximized)
        }

        /// Lays the header out in `rect`, as the SwiftUI header was: HStacks of 6 points, the buttons 2 apart at the right.
        func layout(_ rect: CGRect) -> Laid {
            let scale = strip.canvas?.window?.backingScaleFactor ?? 2
            if laid.width == rect.width, laid.scale == scale { return laid }
            guard let shows else { return Laid() }
            var made = Laid(width: rect.width, scale: scale)
            let narrow = shows.narrow ?? (rect.width < Theme.paneNarrow)
            let midY = rect.midY
            made.buttons = PaneButtonsPart.layout(buttons(narrow: narrow), trailing: rect.maxX - Self.padding.trailing, midY: midY)
            var right = made.buttons.first?.rect.minX ?? rect.maxX - Self.padding.trailing
            for port in shows.ports.reversed() {
                let rect = CanvasControls.pillRect(Self.portLabel(port), font: CanvasFonts.chromeDigits, height: Self.portHeight,
                                                   trailing: right - Self.spacing, midY: midY)
                made.ports.insert((port, rect), at: 0)
                right = rect.minX
            }
            // The handle: what is left of the row, the gap before the ports or the buttons taken.
            var x = rect.minX + Self.padding.leading
            let end = right - Self.spacing
            var texts: [(String, NSFont, NSColor, Truncation)] = []
            switch shows.lead {
            case .mark:
                made.mark = CGRect(x: x, y: midY - AgentMark.side(Theme.paneIcon) / 2, width: AgentMark.side(Theme.paneIcon),
                                   height: AgentMark.side(Theme.paneIcon))
                x = made.mark.maxX + Self.spacing
                if let id = shows.id {
                    let text = strip.text(id, CanvasFonts.chromeMono, .secondaryLabelColor)
                    let width = strip.advance(id, CanvasFonts.chromeMono)
                    made.id = (CGRect(x: x, y: midY - text.size.height / 2 - CanvasStrip.raise(CanvasFonts.chromeMono), width: width,
                                      height: text.size.height), text)
                    x += width + Self.spacing
                }
            case .icon(let symbol):
                made.mark = CGRect(origin: CGPoint(x: x, y: midY), size: Self.symbolSize(symbol, size: 10, weight: .semibold))
                made.mark.origin.y -= made.mark.height / 2 - Self.symbolLift(symbol, size: 10, weight: .semibold)
            }
            texts.append((shows.title, CanvasFonts.chromeStrong, .labelColor, .tail))
            if let detail = shows.detail { texts.append((detail, CanvasFonts.chromeRegular, .secondaryLabelColor, .head)) }
            // The editor's title is a Label's: its icon and the room after it are its own.
            let iconWidth = shows.isEditor ? Self.symbolAdvance(shows.lead) + Self.labelGap : 0
            let natural = texts.enumerated().map { index, text in strip.advance(text.0, text.1) + (index == 0 ? iconWidth : 0) }
            var ideals = natural
            var room = end - x - CGFloat(texts.count - 1) * Self.spacing - Self.spacing - 2 // the gap before the Spacer, and its least
            var widths = CanvasStrip.share(ideals, room: room) { index, offer in
                let text = texts[index], extra = index == 0 ? iconWidth : 0
                return strip.advance(of: strip.text(text.0, text.1, text.2, width: offer - extra, truncation: text.3)) + extra
            }
            if shows.field {
                // A page's title is a `.frame(maxWidth: 160)`: as flexible as the address beside it, and offered half of
                // what the two share, it takes 160 whatever its words' width; the address has the rest.
                let both = end - x - Self.spacing - CGFloat(shows.nav.count) * Theme.paneButton - Self.spacing
                widths = [min(Self.webTitle, max(both / 2, 0))]
                ideals = [min(natural[0], widths[0])]
                room = both
            }
            for (index, text) in texts.enumerated() {
                let extra = index == 0 ? iconWidth : 0
                let laidText = strip.text(text.0, text.1, text.2, width: widths[index] < natural[index] ? max(widths[index] - extra, 1) : nil, truncation: text.3)
                let textWidth = widths[index] < natural[index] ? strip.advance(of: laidText) : natural[index] - extra
                let frame = CGRect(x: x + extra, y: midY - laidText.size.height / 2 - CanvasStrip.raise(text.1), width: textWidth,
                                   height: laidText.size.height)
                if index == 0 {
                    made.title = (frame, laidText)
                } else {
                    made.detail = (frame, laidText)
                }
                x += widths[index] + Self.spacing
            }
            if shows.field {
                made.handle = CGRect(x: rect.minX + Self.padding.leading, y: rect.minY, width: widths[0], height: rect.height) // the title's whole frame
                x -= Self.spacing
                var navX = x + Self.spacing
                for item in shows.nav {
                    made.nav.append((item, CGRect(x: navX, y: midY - Theme.paneButton / 2, width: Theme.paneButton, height: Theme.paneButton)))
                    navX += Theme.paneButton
                }
                let fieldX = navX + Self.spacing
                made.field = CGRect(x: fieldX, y: midY - Theme.paneButton / 2, width: max(end - fieldX, 0), height: Theme.paneButton)
            }
            if shows.field {
                // its handle is the title's frame (above)
            } else if shows.isEditor, let title = made.title {
                made.handle = CGRect(x: made.mark.minX, y: rect.minY, width: title.rect.maxX - made.mark.minX, height: rect.height)
            } else {
                made.handle = CGRect(x: rect.minX, y: rect.minY, width: max(end - rect.minX, 0), height: rect.height)
            }
            laid = made
            return made
        }

        static func portLabel(_ port: Int) -> ControlLabel { .labeled(symbol: "globe", title: ":\(port)") }

        private static var symbolSizes: [String: (size: CGSize, advance: CGFloat, lift: CGFloat)] = [:]

        private static func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight) -> (size: CGSize, advance: CGFloat, lift: CGFloat) {
            let key = "\(name)\u{0}\(size)\u{0}\(weight.rawValue)"
            if let have = symbolSizes[key] { return have }
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
            let measured = (image?.size ?? CGSize(width: size, height: size), image?.alignmentRect.width ?? size,
                            image.map { $0.alignmentRect.midY - $0.size.height / 2 } ?? 0)
            symbolSizes[key] = measured
            return measured
        }

        /// An SF Symbol's picture's size in a font: where it is drawn.
        static func symbolSize(_ name: String, size: CGFloat, weight: NSFont.Weight) -> CGSize { symbol(name, size: size, weight: weight).size }

        /// How far an SF Symbol takes the next view on in SwiftUI's stacks: its alignment rectangle's width (half a point
        /// under the picture's for most: `arrow.triangle.branch` 11.5 of 12).
        static func symbolAdvance(_ name: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat { symbol(name, size: size, weight: weight).advance }

        /// How far down a `Label`'s icon is drawn from centred: SwiftUI centres its alignment rectangle (baseline to cap
        /// height), which sits half a point under the picture's middle for `globe` and `list.bullet.rectangle`.
        static func symbolLift(_ name: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat { symbol(name, size: size, weight: weight).lift }

        private static func symbolAdvance(_ lead: HeaderShows.Lead) -> CGFloat {
            if case .icon(let symbol) = lead { return symbolAdvance(symbol, size: 10, weight: .semibold) }
            return 0
        }

        private var rect: CGRect { element?.frame ?? .zero }

        func regions() -> [RowRegion] {
            guard let shows, let canvas = strip.canvas else { return [] }
            let laid = layout(rect)
            var regions: [RowRegion] = []
            switch shows.lead {
            case .mark(let agent, let program):
                if let agent {
                    regions.append(RowRegion(id: "mark", rect: laid.mark, toolTip: "\(program ?? "Agent"): \(agent.rawValue)",
                                             accessibilityLabel: "\(program ?? "Agent") \(agent.rawValue)", accessibilityRole: .image))
                }
            case .icon: break
            }
            if let id = laid.id {
                regions.append(RowRegion(id: "id", rect: id.rect, toolTip: "This pane’s id: an agent told it can name this pane",
                                         accessibilityLabel: shows.id, accessibilityRole: .staticText))
            }
            if let title = laid.title {
                let rect = shows.isEditor ? title.rect.union(laid.mark) : title.rect
                regions.append(RowRegion(id: "title", rect: rect, toolTip: shows.help, accessibilityLabel: shows.title, accessibilityRole: .staticText))
            }
            if let detail = laid.detail {
                regions.append(RowRegion(id: "detail", rect: detail.rect, accessibilityLabel: shows.detail, accessibilityRole: .staticText))
            }
            for (port, rect) in laid.ports {
                regions.append(RowRegion(id: "port\(port)", rect: rect,
                                         toolTip: "A program in this pane serves localhost:\(port). Open it in a page beside the pane",
                                         accessibilityLabel: ":\(port)", press: { [weak self] _ in
                    guard let self, let workspace, let session else { return }
                    workspace.preview(port, beside: session)
                }, keyFocus: true, focusRadius: rect.height / 2))
            }
            for (item, rect) in laid.nav {
                let navigate = navigate, id = item.id
                regions.append(RowRegion(id: "nav." + id, rect: rect, accessibilityLabel: item.title, press: { _ in navigate(id) }, enabled: item.enabled,
                                         keyFocus: item.enabled, focusRadius: rect.height / 2))
            }
            regions += part.regions(laid.buttons, in: canvas)
            return regions
        }

        func drag(at point: CGPoint, in view: NSView) -> CanvasDrag? {
            guard let shows, let session, layout(rect).handle.contains(point) else { return nil }
            return CanvasStrip.paneDrag(session.id, title: shows.title, symbol: shows.chip, at: point, in: view)
        }

        func paint(_ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard let shows else { return }
            let laid = layout(rect)
            scene.pushClip(rect) // what does not fit a very narrow pane is cut, not drawn over the pane beside it
            strip.paint {
                paintLead(shows.lead, laid, &scene, paint)
                if let id = laid.id {
                    scene.text(id.text, at: id.rect.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                               opacity: CanvasInk.swiftUI(.secondary, paint))
                }
                if let title = laid.title {
                    scene.text(title.text, at: title.rect.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                               opacity: CanvasInk.swiftUI(.primary, paint))
                }
                paintDetail(laid, rect, &scene, paint)
                for (port, rect) in laid.ports {
                    let id = "port\(port)"
                    CanvasControls.pill(Self.portLabel(port), font: CanvasFonts.chromeDigits, in: rect,
                                        state: ControlState(hovered: state.hoveredRegion == id, pressed: state.pressedRegion == id), &scene, paint)
                }
                for (item, rect) in laid.nav { // a page's own, as `PaneButton`s
                    let id = "nav." + item.id
                    CanvasStrip.paneButton(item.symbol, in: rect, hover: strip.glide("hover." + id, to: state.hoveredRegion == id && item.enabled ? 1 : 0),
                                           press: strip.glide("press." + id, to: state.pressedRegion == id ? 1 : 0), enabled: item.enabled, &scene, paint)
                }
                part.paint(laid.buttons, state, &scene, paint)
            }
            scene.popClip()
        }

        /// The folder, cut at its head; while it changes, the old one fades out over the new one fading in.
        private func paintDetail(_ laid: Laid, _ rect: CGRect, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            let shown = strip.glide("detail", to: 1)
            if let detail = laid.detail {
                scene.text(detail.text, at: detail.rect.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                           opacity: CanvasInk.swiftUI(.secondary, paint) * Float(shown))
            }
            guard let leaving, shown < 0.99 else {
                leaving = nil
                return
            }
            let x = laid.detail?.rect.minX ?? ((laid.title?.rect.maxX ?? rect.minX) + Self.spacing)
            let room = laid.detail?.rect.width ?? max(laid.handle.maxX - x - Self.spacing - 2, 1)
            let text = strip.text(leaving, CanvasFonts.chromeRegular, .secondaryLabelColor, width: room, truncation: .head)
            scene.text(text, at: CGPoint(x: x, y: CanvasStrip.top(text, in: rect, font: CanvasFonts.chromeRegular)), cache: paint.cache, scale: paint.scale,
                       appearance: paint.appearance, opacity: CanvasInk.swiftUI(.secondary, paint) * Float(1 - shown))
        }

        /// The agent's mark (`AgentMark`): a badge of the tint at work, orange asking, its glyph in white; waiting, the
        /// glyph alone, quiet; no agent, a chevron. The editor's: its `Label`'s icon, in the title's colour.
        private func paintLead(_ lead: HeaderShows.Lead, _ laid: Laid, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            let center = CGPoint(x: laid.mark.midX, y: laid.mark.midY)
            switch lead {
            case .icon(let symbol):
                scene.symbol(symbol, center: center, size: CanvasFonts.chromeStrong.pointSize, weight: .semibold,
                             color: paint.color(.labelColor).opacity(CanvasInk.swiftUI(.primarySymbol, paint)), cache: paint.cache, scale: paint.scale, monochrome: true)
            case .mark(nil, _):
                scene.symbol("chevron.right", center: center, size: Theme.paneIcon - 2, weight: .semibold,
                             color: paint.color(.secondaryLabelColor).opacity(CanvasInk.swiftUI(.secondary, paint)), cache: paint.cache, scale: paint.scale, monochrome: true)
            case .mark(let agent?, let program):
                let badge = agent != .waiting, size = Theme.paneIcon * bounce
                if badge {
                    let side = AgentMark.side(Theme.paneIcon) * bounce
                    scene.shape(CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), radius: side / 2,
                                fill: agent == .asking ? CanvasInk.askingOrange(dark: paint.isDark) : paint.color(.controlAccentColor))
                }
                let glyph = size * (badge ? 0.72 : 1)
                let color = badge ? CanvasColor(r: 1, g: 1, b: 1) : paint.color(.secondaryLabelColor).opacity(CanvasInk.swiftUI(.secondary, paint))
                if agent != .asking, let program, AgentGlyph.image(program) != nil {
                    let side = glyph + 1
                    scene.image("agent:" + program, in: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side),
                                tint: color, cache: paint.cache, scale: paint.scale) { AgentGlyph.image(program) }
                } else {
                    scene.symbol(agent == .asking ? "questionmark" : "sparkle", center: center, size: glyph, weight: badge ? .bold : .semibold,
                                 color: color, cache: paint.cache, scale: paint.scale, monochrome: true)
                }
            }
        }
    }
}

/// A pane's own buttons (`PaneButtons`), for every header that has them: each acts on its pane, which takes the keys
/// first. Their look glides as `PaneButton`'s does; the split buttons are menus, opening as the mouse goes down;
/// Maximize is unavailable in a pane alone, and turns into Restore with its symbol replaced.
@MainActor
final class PaneButtonsPart {
    /// A header button: a press, or a menu of what a new pane is to be.
    struct Button {
        let id: String
        let symbol: String
        let title: String
        let help: String
        var enabled = true
        /// A split's menu (`Placement`): plain, as SwiftUI's `Menu` in a `.plain` style is.
        var placement: Placement?
        var run: @MainActor () -> Void = {}
    }

    weak var session: TerminalSession?
    weak var workspace: Workspace?
    let strip: CanvasStrip
    /// The symbol Maximize had before it turned into Restore, or back.
    private var swapped: String?

    init(strip: CanvasStrip) { self.strip = strip }

    static let gap: CGFloat = 2

    static func maximizeSymbol(_ maximized: Bool) -> String {
        maximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
    }

    /// The panes were maximized or given back: Maximize's symbol is replaced.
    func changed(maximized old: Bool, to new: Bool) {
        guard old != new else { return }
        swapped = Self.maximizeSymbol(old)
        strip.restart("swap", from: 0, to: 1)
    }

    func buttons(floating: Bool, isSplit: Bool, narrow: Bool, maximized: Bool) -> [Button] {
        guard let session else { return [] }
        let id = session.id
        let workspace = workspace
        func act(_ run: @escaping @MainActor (Workspace) -> Void) -> @MainActor () -> Void {
            { [weak workspace] in
                guard let workspace else { return }
                workspace.activatePane(of: id)
                run(workspace)
            }
        }
        var buttons: [Button] = []
        if floating {
            buttons.append(Button(id: "back", symbol: "pip.exit", title: "Back Among the Panes", help: "Back Among the Panes",
                                  run: act { $0.restore(id) }))
            buttons.append(Button(id: "minimize", symbol: "minus", title: "Minimize", help: "Minimize", run: act { $0.setMinimized(id, true) }))
        } else {
            if !narrow {
                for (key, title, symbol, placement) in [("right", "New Pane at the Right", "rectangle.split.2x1", Placement.right),
                                                        ("below", "New Pane Below", "rectangle.split.1x2", Placement.below)] {
                    buttons.append(Button(id: key, symbol: symbol, title: title, help: title + ": a terminal, an agent, an editor, files or a page",
                                          placement: placement))
                }
            }
            let title = maximized ? "Restore Pane" : "Maximize Pane"
            buttons.append(Button(id: "maximize", symbol: Self.maximizeSymbol(maximized), title: title, help: title,
                                  enabled: isSplit, run: act { $0.toggleMaximize() }))
            buttons.append(Button(id: "float", symbol: "pip.enter", title: "Float Pane", help: "Float Pane", run: act { $0.float(id) }))
        }
        buttons.append(Button(id: "close", symbol: "xmark", title: "Close Pane", help: "Close Pane", run: act { $0.close(id) }))
        return buttons
    }

    /// How wide `count` buttons are, 2 apart.
    static func width(_ count: Int) -> CGFloat { count == 0 ? 0 : CGFloat(count) * Theme.paneButton + CGFloat(count - 1) * gap }

    /// The buttons laid out from the right, ending at `trailing`.
    static func layout(_ buttons: [Button], trailing: CGFloat, midY: CGFloat) -> [(button: Button, rect: CGRect)] {
        var x = trailing - width(buttons.count)
        return buttons.map { button in
            defer { x += Theme.paneButton + gap }
            return (button, CGRect(x: x, y: midY - Theme.paneButton / 2, width: Theme.paneButton, height: Theme.paneButton))
        }
    }

    func regions(_ laid: [(button: Button, rect: CGRect)], in canvas: CanvasView) -> [RowRegion] {
        laid.map { button, rect in
            var press: @MainActor (NSEvent) -> Void
            if let placement = button.placement {
                press = { [weak self, weak canvas] _ in
                    guard let self, let workspace, let session, let canvas else { return }
                    CanvasStrip.newMenu(workspace, from: session, placement).popUp(positioning: nil, at: CGPoint(x: rect.minX, y: rect.maxY), in: canvas)
                }
            } else {
                let run = button.run
                press = { _ in run() }
            }
            // A menu opens as the mouse goes down, as SwiftUI's `Menu` does.
            return RowRegion(id: button.id, rect: rect, toolTip: button.help, accessibilityLabel: button.title,
                             accessibilityRole: button.placement == nil ? .button : .menuButton, press: press,
                             pressesOnMouseDown: button.placement != nil, enabled: button.enabled,
                             keyFocus: button.enabled, focusRadius: button.placement == nil ? rect.height / 2 : nil)
        }
    }

    func paint(_ laid: [(button: Button, rect: CGRect)], _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        for (button, rect) in laid {
            if button.placement != nil { // a plain symbol, no circle and no press
                scene.symbol(button.symbol, center: CGPoint(x: rect.midX, y: rect.midY), size: Theme.paneIcon, weight: .regular,
                             color: paint.color(.secondaryLabelColor).opacity(CanvasInk.swiftUI(.secondary, paint)), cache: paint.cache, scale: paint.scale, monochrome: true)
                continue
            }
            let hover = strip.glide("hover." + button.id, to: state.hoveredRegion == button.id && button.enabled ? 1 : 0)
            let press = strip.glide("press." + button.id, to: state.pressedRegion == button.id ? 1 : 0)
            var replacing: (symbol: String, done: CGFloat)?
            if button.id == "maximize", let old = swapped { // Maximize turning into Restore
                replacing = (old, strip.glide("swap", to: 1))
                if replacing?.done ?? 1 >= 0.99 { swapped = nil }
            }
            CanvasStrip.paneButton(button.symbol, in: rect, hover: hover, press: press, enabled: button.enabled, replacing: replacing, &scene, paint)
        }
    }
}
