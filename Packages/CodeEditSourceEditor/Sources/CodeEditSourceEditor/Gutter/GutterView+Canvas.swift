//
//  GutterView+Canvas.swift
//  CodeEditSourceEditor
//
//  Soltz: the gutter drawn on the GPU canvas (`TextCanvas.isOn`), as its text view is: one Metal layer over its part in
//  sight, painting its background, the cursor lines' bands and the line numbers, each number laid out once (by Core
//  Text, as before) and kept, not made again for each display. With `TextCanvas.isOn` off (a test's), `draw(_:)` draws.
//

import AppKit
import CodeEditTextView
import SoltzCanvas

/// The canvas over the gutter's part in sight. It takes no mouse: the gutter (and its ribbon) under it does.
final class GutterCanvasView: CanvasView {
    override func hitTest(_: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }
}

@MainActor
final class GutterCanvasElement: Element {
    weak var gutter: GutterView?

    override func paint(_ scene: inout Scene, _ context: PaintContext) {
        gutter?.paintCanvas(&scene, context)
    }
}

extension GutterView {
    func setUpCanvas() {
        guard TextCanvas.isOn, canvas == nil, let made = GutterCanvasView() else { return }
        let root = GutterCanvasElement()
        root.gutter = self
        made.root = root
        made.presentsWithTransaction = true // in the same frame as the text's canvas and the scroll
        addSubview(made, positioned: .below, relativeTo: nil)
        canvas = made
        placement = CanvasPlacement(canvas: made)
        // A scroll moves the text's canvas first, with its picture: the gutter's follows it in the same pass.
        textView?.textCanvasPlacement?.onDrawn = { [weak self] in self?.followText() }
    }

    /// Where its canvas lies: across the gutter's part in sight, and down as far as the text's canvas reaches (its
    /// margins above and below what is in sight: `TextView.canvasMargin`), so its numbers move with the text's lines
    /// between frames and both are placed again together.
    var canvasSight: CGRect {
        // The clip view's area, not AppKit's `visibleRect`: that was empty one time in two while a rubber band held the
        // clip view past the top or the end (the text view's `canvasVisible`).
        let clip = textView?.enclosingScrollView?.contentView
        let sight = clip.map { convert($0.bounds, from: $0).intersection(bounds) } ?? super.visibleRect
        guard !sight.isEmpty, let textView, let text = textView.textCanvasPlacement?.canvas, text.frame.height > 0 else { return sight }
        let reach = convert(text.frame, from: textView)
        let top = max(bounds.minY, reach.minY), bottom = min(bounds.maxY, reach.maxY)
        guard bottom > top else { return sight }
        return CGRect(x: sight.minX, y: top, width: sight.width, height: bottom - top)
    }

    /// The canvas to the gutter's part in sight, with a picture drawn for it there.
    func followScroll(_ tries: Int = 3) {
        // The scroll view puts its floating gutter in place as it lays itself out: until then, followed a pass later, a
        // few times only. A gutter with nothing in sight (its editor in a tab not shown) asked again on every pass
        // forever, a core's worth: it is placed when the text's canvas next draws (`followText`).
        guard !canvasSight.isEmpty else {
            if tries > 0 { DispatchQueue.main.async { [weak self] in self?.followScroll(tries - 1) } }
            return
        }
        placement?.move(to: canvasSight) { [weak self] in self?.canvasSight ?? .zero }
    }

    /// The clip view moved: followed on the next pass, if the text's canvas moving has not brought the gutter's along
    /// already (a scroll view puts its floating gutter in place as it reflects the clip view, after this is told).
    func followScrollSoon() {
        DispatchQueue.main.async { [weak self] in self?.followScroll() }
    }

    /// The text's canvas drew: the gutter's numbers are where its lines are, so it draws too, moved first if the scroll
    /// moved it. One frame of the gutter's for each of the text's, in the same pass.
    func followText() {
        guard let placement else { return }
        guard placement.canvas.frame == canvasSight || canvasSight.isEmpty else { return followScroll() }
        placement.changed()
        placement.drawIfChanged()
    }

    // The gutter draws nothing itself while the canvas draws for it.
    override public var wantsUpdateLayer: Bool { canvas != nil || super.wantsUpdateLayer }

    override public func updateLayer() {
        guard canvas != nil else { return super.updateLayer() }
        // Drawn with the text's canvas (`followText`): what the gutter shows changes only with what the text shows.
    }

    /// As `draw(_:)`: the background, the bands of the lines with a cursor, the numbers.
    func paintCanvas(_ scene: inout Scene, _ context: PaintContext) {
        guard let canvas, let textView else { return }
        let sight = canvas.frame, dx = -sight.minX, dy = -sight.minY
        if let backgroundColor, backgroundColor.alphaComponent > 0 {
            let minX = max(backgroundEdgeInsets.leading, sight.minX), maxX = min(frame.width - backgroundEdgeInsets.trailing - foldingRibbonWidth, sight.maxX)
            scene.shape(CGRect(x: minX + dx, y: 0, width: maxX - minX, height: sight.height), fill: context.color(backgroundColor))
        }
        // The bands, as `drawSelectedLines`.
        var selected = IndexSet()
        if let selectionManager = textView.selectionManager {
            var banded: Set<UUID> = []
            for selection in selectionManager.textSelections {
                if selection.range.isEmpty { selected.insert(selection.range.location) } else { selected.insert(integersIn: selection.range.location..<NSMaxRange(selection.range)) }
                guard highlightSelectedLines, selection.range.isEmpty, let visibleRange = textView.visibleTextRange,
                      let line = textView.layoutManager.textLineForOffset(selection.range.location),
                      visibleRange.intersection(line.range) != nil || selection.range.location == textView.length,
                      banded.insert(line.data.id).inserted else { continue }
                let band = CGRect(x: backgroundEdgeInsets.leading, y: line.yPos, width: frame.width - backgroundEdgeInsets.trailing, height: line.height).pixelAligned
                scene.shape(band.offsetBy(dx: dx, dy: dy), fill: context.color(selectedLineColor))
            }
        }
        // The numbers, as `drawLineNumbers`: right-aligned to the widest, on their line's first fragment's baseline.
        for linePosition in textView.layoutManager.linesStartingAt(sight.minY, until: sight.maxY) {
            guard linePosition.yPos < sight.maxY else { break }
            let isSelected = selected.intersects(integersIn: linePosition.range)
            let number = numberLine(linePosition.index + 1, color: isSelected ? selectedLineTextColor ?? textColor : textColor)
            let fragment = linePosition.data.lineFragments.first?.data
            let fontHeightDifference = ((fragment?.height ?? 0) - fontLineHeight) / 4
            let baseline = linePosition.yPos + number.ascent + (fragment?.heightDifference ?? 0) / 2 + fontHeightDifference
            let x = edgeInsets.leading + (maxLineNumberWidth - number.width)
            // Smoothed, as the gutter drew its numbers (it never turned smoothing off, as the text's renderer does).
            scene.line(number.line, at: CGPoint(x: x + dx, y: baseline + dy), cache: context.cache, scale: context.scale,
                       appearance: context.appearance, smoothed: true)
        }
    }

    /// A line's number as Core Text lays it out in the gutter's font and `color`: made once, kept while they are the same.
    private func numberLine(_ number: Int, color: NSColor) -> (line: CTLine, width: CGFloat, ascent: CGFloat) {
        let key = "\(number)\u{0}\(ObjectIdentifier(color).hashValue)\u{0}\(font.fontName)\u{0}\(font.pointSize)"
        if let have = numberLines[key] { return have }
        if numberLines.count > 4000 { numberLines.removeAll(keepingCapacity: true) }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(number)", attributes: [.font: font, .foregroundColor: color]))
        var ascent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, nil, nil)
        let made = (line, CGFloat(width), ascent)
        numberLines[key] = made
        return made
    }
}
