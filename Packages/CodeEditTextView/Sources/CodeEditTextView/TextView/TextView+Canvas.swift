//
//  TextView+Canvas.swift
//  CodeEditTextView
//
//  Soltz: the text view drawn on the GPU canvas (SoltzCanvas, Soltz's docs/gpu-interface.md). The text's model, layout, input, selection, undo and accessibility are the view's as before; only
//  what draws them changes: no view per line fragment, each rasterised on the CPU into a layer of its own, but one Metal
//  layer over the part of the view in sight, which paints the current lines' bands, the selections and the laid-out
//  lines' glyphs from the canvas's atlas. The cursors (the system's insertion indicators) and the emphases (find,
//  brackets) stay the views and layers they were, over it. With `TextCanvas.isOn` off (a test's), the line views draw.
//

import AppKit
import SoltzCanvas

/// Whether text views are drawn on the canvas: always, but where a test turns it off before it makes its views (the
/// upstream line views then draw, as the minimap's still do).
public enum TextCanvas {
    nonisolated(unsafe) public static var isOn = true
}

/// The canvas over the text view's part in sight. It never takes the mouse or the keys: the text view under it does.
final class TextCanvasView: CanvasView {
    override func hitTest(_: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] } // the text view is the text's element
}

/// What the canvas paints: the text view's text where the canvas lies.
@MainActor
final class TextCanvasElement: Element {
    weak var textView: TextView?

    override func paint(_ scene: inout Scene, _ context: PaintContext) {
        textView?.paintCanvas(&scene, context)
    }
}

/// When a canvas laid over a scrolling view draws, and where it is: it moves only with a picture drawn for its new place
/// (a canvas moved without one shows the old picture there for a frame: the text a scroll's step off, then snapping).
/// What it shows changing is drawn once, at the end of the pass (the view's `updateLayer`), not again when a move in the
/// same pass drew it already.
@MainActor
public final class CanvasPlacement {
    public let canvas: CanvasView
    /// Told after the canvas drew a frame or moved: a canvas drawn with this one (the gutter's, whose numbers are where
    /// this one's lines are) draws, and follows, then, and not otherwise.
    public var onDrawn: (() -> Void)?
    private var changes = 0, drawn = -1
    private var waiting = false
    /// A change of the clip view not yet followed: followed once, at the display's next refresh.
    var viewportOwed = false
    /// The canvas's frame is being set by this placement: its view is not to be laid out for it.
    private(set) var moving = false

    private func setFrame(_ frame: CGRect) {
        moving = true
        canvas.frame = frame
        moving = false
    }

    public init(canvas: CanvasView) { self.canvas = canvas }

    /// Something it shows changed: drawn by `drawIfChanged`.
    public func changed() { changes += 1 }

    /// Draws at once what changed since the last frame drawn; nothing when nothing did.
    public func drawIfChanged() {
        guard drawn != changes else { return }
        // Shown as drawn, not with the transaction: this is called in AppKit's display pass (`updateLayer`), whose
        // transaction is committing, and a frame put in it was not shown until another transaction came.
        if !draw(inTransaction: false) { canvas.setNeedsFrame() } // two frames in flight: owed, drawn as one lands
        drawn = changes
        onDrawn?()
    }

    /// True when a frame was drawn.
    private func draw(inTransaction: Bool = true) -> Bool {
        guard canvas.displayNow(inTransaction: inTransaction) else { return false }
        drawn = changes
        return true
    }

    private var onScreen: Bool { canvas.window != nil && canvas.isShown && !canvas.isHiddenOrHasHiddenAncestor && canvas.frame.width > 0 && canvas.frame.height > 0 }

    /// Moves the canvas to `frame` with a picture drawn for it, in this pass; if no frame can be drawn now (two in
    /// flight), it stays where its picture is (inside the scrolling view, so that picture moves with the text, right
    /// but for what came into sight at an edge) and moves as soon as a frame lands, to the place `where` says then. (A
    /// frame not shown in a tenth of a second is let go by the canvas: the wait ends then.)
    public func move(to frame: CGRect, where now: @escaping @MainActor () -> CGRect) {
        guard canvas.frame != frame else { return }
        let old = canvas.frame
        setFrame(frame)
        guard onScreen, old.width > 0, old.height > 0 else { // nothing on screen to keep in step with
            changes += 1
            canvas.setNeedsFrame()
            onDrawn?()
            return
        }
        if draw() {
            onDrawn?()
            return
        }
        setFrame(old)
        guard !waiting else { return }
        waiting = true
        var atOnce = true
        canvas.whenFrameLands { [weak self] in
            guard let self else { return }
            self.waiting = false
            guard !atOnce else { // none in flight, yet none drawn (no drawable): moved with the frame owed
                self.setFrame(frame)
                self.changes += 1
                self.canvas.setNeedsFrame()
                self.onDrawn?()
                return
            }
            self.move(to: now(), where: now)
        }
        atOnce = false
    }
}

extension TextView {
    /// The canvas's placement: public, for a canvas that follows it (the gutter's, `onDrawn`).
    public var textCanvasPlacement: CanvasPlacement? { canvasPlacement }

    /// How far beyond the part in sight the canvas covers, above and below, and how near its edge the part in sight
    /// comes before it is placed again. Between its frames the canvas, inside the view, moves with the scrolled text and
    /// its picture stays right: a scroll draws a frame only each `canvasMargin − canvasSlack` points, not each refresh
    /// (both canvases presented in step with AppKit's scroll put the window server at half a core). Within the lines
    /// the layout manager lays out beyond the part in sight anyway (`verticalLayoutPadding`, 350).
    public static let canvasMargin: CGFloat = 300, canvasSlack: CGFloat = 150

    /// The part of the view in sight: the clip view's, within the view. Not AppKit's `visibleRect`: while a rubber band
    /// holds the clip view past the view's top or end it was empty one time in two, and the canvas was placed at no height
    /// (the text gone, the gutter's numbers squashed and stretched, a frame each).
    var canvasVisible: CGRect {
        guard let scrollView else { return super.visibleRect }
        return scrollView.documentVisibleRect.intersection(bounds)
    }

    /// Where the canvas lies: the part of the view in sight, and `canvasMargin` above and below it within the view.
    var canvasSight: CGRect {
        let sight = canvasVisible
        guard !sight.isEmpty else { return sight }
        let top = max(bounds.minY, sight.minY - Self.canvasMargin), bottom = min(bounds.maxY, sight.maxY + Self.canvasMargin)
        return CGRect(x: sight.minX, y: top, width: sight.width, height: max(bottom - top, sight.height))
    }

    /// Whether the canvas where it lies still covers the part in sight with room to scroll: across it as the part in
    /// sight is, and `canvasSlack` beyond it above and below (or the view's own end there), within the view.
    var canvasCovers: Bool {
        guard let frame = textCanvas?.frame else { return false }
        let sight = canvasVisible
        guard !sight.isEmpty, frame.minX == sight.minX, frame.width == sight.width, frame.maxY <= bounds.maxY + 0.5 else { return false }
        let above = sight.minY - frame.minY >= Self.canvasSlack || (frame.minY <= bounds.minY && frame.minY <= sight.minY)
        let below = frame.maxY - sight.maxY >= Self.canvasSlack || (frame.maxY >= bounds.maxY - 0.5 && frame.maxY >= sight.maxY)
        return above && below
    }

    /// The clip view moved: the lines in sight are laid out and drawn at the display's next refresh, once however
    /// many scroll events came before it. Meanwhile the canvas, inside the view, moves with it, its picture with the
    /// text. False off the canvas, or out of a window (done at once then).
    func scheduleViewport() -> Bool {
        guard let canvasPlacement, canvasPlacement.canvas.window != nil else { return false }
        guard !canvasPlacement.viewportOwed else { return true }
        canvasPlacement.viewportOwed = true
        canvasPlacement.canvas.animate { [weak self] _ in
            guard let self, let placement = self.canvasPlacement, placement.viewportOwed else { return false }
            placement.viewportOwed = false
            self.viewportNow()
            return false
        }
        return true
    }

    /// Makes the canvas and has the layout manager make no views for its lines.
    func setUpCanvas() {
        guard TextCanvas.isOn, textCanvas == nil, let canvas = TextCanvasView() else { return }
        let root = TextCanvasElement()
        root.textView = self
        canvas.root = root
        canvas.presentsWithTransaction = true // the cursors and emphases over it move in the same frame
        // Its frame is the view's to set, no constraint's: with the ones an autoresizing mask is made into, each move
        // of it in a scroll marked the text view for layout, and the lines were laid out again.
        canvas.translatesAutoresizingMaskIntoConstraints = false
        addSubview(canvas, positioned: .below, relativeTo: nil)
        textCanvas = canvas
        canvasPlacement = CanvasPlacement(canvas: canvas)
        layoutManager.drawsLineViews = false
    }

    /// The canvas over the part of the view in sight and its margins, at the clip view's own place (a fraction of a
    /// point when the scroll is): so the glyphs it puts on pixels are on the screen's. Placed again only when where it
    /// is no longer covers the part in sight with room (`canvasCovers`).
    func placeCanvas() {
        guard !canvasCovers else { return }
        canvasPlacement?.move(to: canvasSight) { [weak self] in self?.canvasSight ?? .zero }
    }

    // The view itself draws nothing while the canvas draws for it: no picture of the whole view kept on the CPU.
    override open var wantsUpdateLayer: Bool { textCanvas != nil || super.wantsUpdateLayer }

    override open func updateLayer() {
        guard textCanvas != nil else { return super.updateLayer() }
        emphasisManager?.updateLayerBackgrounds()
        // In this transaction: what was typed is drawn with the insertion indicator that moved for it.
        canvasPlacement?.drawIfChanged()
    }

    override open func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        // What changed beyond the canvas (lines laid out past its margins) is not in its picture: no frame for it.
        if let textCanvas, !invalidRect.intersects(textCanvas.frame) { return }
        canvasPlacement?.changed()
    }

    /// The bands of the lines with a cursor, the selections, then the lines laid out where the canvas lies.
    func paintCanvas(_ scene: inout Scene, _ context: PaintContext) {
        guard let textCanvas, let layoutManager else { return }
        let sight = textCanvas.frame, shift = CGPoint(x: -sight.minX, y: -sight.minY)
        if isSelectable, let selectionManager {
            for (rect, color) in selectionManager.canvasFills(in: sight) {
                scene.shape(rect.offsetBy(dx: shift.x, dy: shift.y), fill: context.color(color))
            }
        }
        let color = typingAttributes[.foregroundColor] as? NSColor ?? textColor
        for linePosition in layoutManager.linesStartingAt(sight.minY, until: sight.maxY) {
            guard linePosition.yPos < sight.maxY else { break }
            for fragmentPosition in linePosition.data.lineFragments {
                let fragment = fragmentPosition.data, top = linePosition.yPos + fragmentPosition.yPos
                guard top < sight.maxY, top + fragment.scaledHeight > sight.minY else { continue }
                // As `LineFragmentRenderer.draw` places a fragment's runs: each after the one before, on the baseline.
                let baseline = top + fragment.height - fragment.descent + fragment.heightDifference / 2
                var x = layoutManager.edgeInsets.left
                for content in fragment.contents {
                    switch content.data {
                    case .text(let line):
                        scene.line(line, at: CGPoint(x: x + shift.x, y: baseline + shift.y), color: color, cache: context.cache,
                                   scale: context.scale, appearance: context.appearance)
                    case .attachment(let attachment): // a fold's placeholder, where `LineFragmentRenderer.draw` puts it
                        attachment.attachment.paint(&scene, context, in: NSRect(x: x + shift.x, y: top + fragment.heightDifference / 2 + shift.y,
                                                                                width: attachment.width, height: fragment.height))
                    }
                    x += content.width
                }
            }
        }
    }
}

extension TextSelectionManager {
    /// What `drawSelections(in:)` fills in `rect`, as rectangles and colours: a cursor's line, a selection's parts.
    func canvasFills(in rect: NSRect) -> [(CGRect, NSColor)] {
        var fills: [(CGRect, NSColor)] = [], highlighted: Set<TextLine.ID> = []
        for textSelection in textSelections {
            if textSelection.range.isEmpty {
                guard let linePosition = layoutManager?.textLineForOffset(textSelection.range.location),
                      highlighted.insert(linePosition.data.id).inserted else { continue }
                let insetXPos = max(rect.minX, edgeInsets.left)
                let maxWidth = (textView?.frame.width ?? 0) - insetXPos - edgeInsets.right
                let band = CGRect(x: insetXPos, y: linePosition.yPos, width: min(rect.width, maxWidth), height: linePosition.height).pixelAligned
                if band.intersects(rect) { fills.append((band, selectedLineBackgroundColor)) }
            } else {
                let color = (textView?.isFirstResponder ?? false) ? selectionBackgroundColor : selectionBackgroundColor.grayscale
                let rects = getFillRects(in: rect, for: textSelection)
                textSelection.boundingRect = rects.boundingRect()
                fills += rects.map { ($0, color) }
            }
        }
        return fills
    }
}
extension TextView {
    // AppKit marks a view for layout when a subview's frame changes. The canvas moving with a scroll is no change of
    // the view's layout: unmarked, the window's layout pass does not lay the lines out a second time each step.
    override open var needsLayout: Bool {
        get { super.needsLayout }
        set {
            if newValue, canvasPlacement?.moving == true { return }
            super.needsLayout = newValue
        }
    }
}
