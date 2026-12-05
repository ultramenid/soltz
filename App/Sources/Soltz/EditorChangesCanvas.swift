// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CodeEditSourceEditor
import SoltzCanvas
import SwiftUI

/// The Changes tab's rows drawn on the GPU canvas (docs/gpu-interface.md), laid out as the AppKit table before it:
/// each file's header, its runs of lines side by side (or in one column, narrow) on red and green, the
/// changed words marked, a rule under each run. Only the rows in view are painted, each line laid out once a width.
/// Two things lie over the canvas as views of their own, following its rows: a comment's text being written (the
/// system's text view, `ChangesCommentText`, its card, icon, prompt and Remove drawn on the canvas) and the text view a
/// click on a line puts over it to select from.
struct ChangesCanvas: NSViewRepresentable {
    let page: EditorPage
    let items: [DiffItem]
    let diffs: [String: FileDiff]
    let font: NSFont
    let lineHeight: Double
    let dark: Bool
    let folded: Binding<Set<String>>

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    func makeNSView(context: Context) -> ChangesCanvasView {
        let view = ChangesCanvasView(renderer: nil)!
        view.coordinator = context.coordinator
        context.coordinator.attach(view)
        return view
    }

    func updateNSView(_: ChangesCanvasView, context: Context) { context.coordinator.update(self) }

    /// It takes the room it is given (`ClickObserving.sizeThatFits`).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: ChangesCanvasView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// A line's side: the room for the arrows at its left, then its number, then the text 8 points in each side.
    static let gutter: CGFloat = 18, pad: CGFloat = 8
    static func textWidth(side: CGFloat, number: CGFloat) -> CGFloat { max(1, side - gutter - number - 2 * pad) }
    /// A file's note ("Reading the changes…"): a line of 10 point text, 6 over it and 6 under it.
    static let noteHeight = 12 + ceil(NSAttributedString(string: "X", attributes: [.font: NSFont.systemFont(ofSize: 10)]).size().height)

    /// The font and colours the lines are drawn in, and what they measure.
    struct Style {
        let font: NSFont, lineHeight: Double, dark: Bool
        let theme: EditorTheme
        /// A line's height, and a character's width: the font is fixed-pitch.
        let line: CGFloat, advance: CGFloat

        @MainActor init(font: NSFont, lineHeight: Double, dark: Bool) {
            (self.font, self.lineHeight, self.dark) = (font, lineHeight, dark)
            theme = EditorPalette.theme(dark: dark)
            advance = font.maximumAdvancement.width
            line = TextLayout("X", font: font, lineHeight: CGFloat(lineHeight)).size.height
        }

        func same(_ font: NSFont, _ lineHeight: Double, _ dark: Bool) -> Bool { font == self.font && lineHeight == self.lineHeight && dark == self.dark }
    }

    @MainActor
    final class Coordinator {
        let page: EditorPage
        weak var view: ChangesCanvasView?
        let list = ListElement()
        private(set) var items: [DiffItem] = []
        private var diffs: [String: FileDiff] = [:]
        private var folded: Binding<Set<String>> = .constant([])
        private var style: Style?
        private var changes: [String: GitChange]?
        /// Each file's lines as last drawn: a diff read again with other text has its texts and heights made again.
        private var sources: [String: (old: [String], new: [String])] = [:]
        private struct TextKey: Hashable {
            let path: String, line: Int, old: Bool, width: Int
        }
        /// Each line's text laid out once for the width it is drawn at; the numbers and the headers' words the same.
        private var layouts: [TextKey: TextLayout] = [:]
        private var labels: [String: TextLayout] = [:]
        private var heights: [DiffItem: CGFloat] = [:]
        private var measuredWidth: CGFloat = -1
        /// Where each comment's row is, and its view, kept by comment: one being typed in keeps its field when the rows
        /// are made again, or scroll out of sight and back.
        private var commentRows: [UUID: Int] = [:]
        private var commentViews: [UUID: ChangesCommentText] = [:]
        private var commentHeights: [UUID: CGFloat] = [:], commentTextHeights: [UUID: CGFloat] = [:]
        /// The comments whose text view has been in the canvas: one put there the first time, empty, takes the keys.
        private var commentsPlaced: Set<UUID> = []
        private var requested: Set<String> = []
        /// The file shown is where the changes open, once the list has its width.
        private var wantsCurrent = true
        /// The text view over a side of a line, to select in: its row and side.
        private(set) var selecting: (row: Int, item: DiffItem, side: Int, view: NSTextView)?

        static let header: CGFloat = 30, rule: CGFloat = 7
        static let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold), bodyFont = NSFont.systemFont(ofSize: 11)
        static let digitsFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), pillFont = NSFont.systemFont(ofSize: 10, weight: .medium)
        static let noteFont = NSFont.systemFont(ofSize: 10)
        static let commentTip = "Comment on this line for the agent"
        static let commentPrompt = "Say what the agent should change here", commentFont = NSFont.systemFont(ofSize: 11)
        /// `text.bubble` at 10 points, the room it took before the text.
        static let commentIcon: CGFloat = 13
        /// The list's scroller at its right edge (7 wide, 2 in, and the 3 its knob is grabbed by beyond): a press there is the list's.
        static let scrollerStrip: CGFloat = 12

        init(page: EditorPage) { self.page = page }

        func attach(_ view: ChangesCanvasView) {
            self.view = view
            list.showsScroller = true
            list.insets = (4, 4) // the scroll view's content insets
            list.heightOfRow = { [weak self] index in self?.height(index) ?? 0 }
            list.paintRow = { [weak self] index, rect, state, scene, paint in self?.paint(index, rect, state, &scene, paint) }
            list.regions = { [weak self] index, rect in self?.regions(index, rect) ?? [] }
            list.accessibilityLabel = { [weak self] index in self?.spoken(index) }
            list.accessibilityRole = { _ in .staticText }
            list.accessibilityActions = { [weak self] index in self?.actions(index) ?? [] }
            list.onVisibleRowsChange = { [weak self] rows in self?.cameIntoView(rows) }
            list.onScroll = { [weak self] _ in self?.scrolled() }
            view.root = list
            // The canvas is the list alone (its file headers are rows), and the views over rows follow `onScroll`, in the
            // transaction the picture moves in: a scroll moves its picture (`ListElement.overscan`).
            list.overscan = 300
        }

        // MARK: What the rows show

        func update(_ canvas: ChangesCanvas) {
            folded = canvas.folded
            var reload = items != canvas.items
            if style?.same(canvas.font, canvas.lineHeight, canvas.dark) != true {
                style = Style(font: canvas.font, lineHeight: canvas.lineHeight, dark: canvas.dark)
                (layouts, labels, heights) = ([:], [:], [:])
                letGoOfSelection()
                reload = true
            }
            for (path, diff) in canvas.diffs {
                if let known = sources[path], known.old == diff.old.lines, known.new == diff.new.lines { continue }
                if sources[path] != nil {
                    if case .line(path, _, _)? = selecting?.item { letGoOfSelection() } // its text is not the file's now
                    layouts = layouts.filter { $0.key.path != path }
                    heights = [:]
                    reload = true
                }
                sources[path] = (diff.old.lines, diff.new.lines)
            }
            diffs = canvas.diffs
            if reload {
                self.reload(canvas.items)
            } else if page.changes != changes {
                view?.setNeedsFrame() // a header's colour
            }
            changes = page.changes
            for (id, field) in commentViews { // what was written elsewhere (Send, Discard) shows here
                if let text = page.comments.first(where: { $0.id == id })?.text, text != field.string { field.string = text }
            }
            measureComments()
            placeCurrent()
            loadInView()
            placeOverlays()
        }

        /// The rows made again, the one at the top of the view kept where it was: by what it shows, not its index, as
        /// rows come and go above it.
        private func reload(_ new: [DiffItem]) {
            let top = list.offset - list.insets.top > 0 ? list.row(at: CGPoint(x: list.frame.minX, y: list.frame.minY)) : nil
            let anchor = top.map { (item: items[$0], into: list.frame.minY - list.rect(ofRow: $0).minY) }
            items = new
            commentRows = [:]
            for (index, item) in items.enumerated() { if case .comment(let id) = item { commentRows[id] = index } }
            let comments = Set(page.comments.map(\.id))
            for (id, view) in commentViews where !comments.contains(id) { view.removeFromSuperview() }
            commentViews = commentViews.filter { comments.contains($0.key) }
            commentHeights = commentHeights.filter { comments.contains($0.key) }
            commentTextHeights = commentTextHeights.filter { comments.contains($0.key) }
            commentsPlaced = commentsPlaced.filter { comments.contains($0) }
            if let selecting {
                if let row = items.firstIndex(of: selecting.item) { self.selecting?.row = row } else { letGoOfSelection() }
            }
            list.rowCount = items.count
            list.invalidateHeights(keeping: false)
            if let anchor, let row = items.firstIndex(of: anchor.item) {
                list.scroll(to: list.offset + list.rect(ofRow: row).minY - list.frame.minY + anchor.into)
            }
            view?.setNeedsFrame()
        }

        /// Opens on the file shown, once the rows have their heights at the list's width.
        private func placeCurrent() {
            guard wantsCurrent, list.frame.width > 0, !items.isEmpty else { return }
            wantsCurrent = false
            DispatchQueue.main.async { [self] in
                guard let current = page.current, let row = items.firstIndex(of: .header(current)) else { return }
                list.scroll(to: list.offset + list.rect(ofRow: row).minY - list.frame.minY - list.insets.top)
            }
        }

        /// The canvas was laid out: a new width measures every row again.
        func laidOut() {
            guard list.frame.width != measuredWidth else { return placeOverlays() }
            measuredWidth = list.frame.width
            (layouts, heights) = ([:], [:])
            labels = labels.filter { !$0.key.hasPrefix("h\u{0}") } // a header's words are cut to the width
            commentHeights = [:]
            measureComments()
            list.invalidateHeights(keeping: true)
            placeCurrent()
            placeOverlays()
        }

        // MARK: Heights

        private func height(_ index: Int) -> CGFloat {
            guard items.indices.contains(index) else { return 0 }
            // No width yet: a line each, kept nowhere; the width when it comes measures them (`laidOut`).
            guard list.frame.width > 0 else { return style?.line ?? 16 }
            let item = items[index]
            if case .comment(let id) = item { return commentHeights[id] ?? measure(id) }
            if let known = heights[item] { return known }
            let height: CGFloat = switch item {
            case .header: Self.header
            case .note: ChangesCanvas.noteHeight
            case .rule: Self.rule
            case .comment: 1
            case .line(let path, let line, let old): diffs[path].map { lineHeight(path, $0, line, old) } ?? (style?.line ?? 16)
            }
            heights[item] = height
            return height
        }

        /// The taller of a row's sides: one line if it is plain ASCII that fits, else as laid out (and kept to draw).
        private func lineHeight(_ path: String, _ diff: FileDiff, _ index: Int, _ old: Bool?) -> CGFloat {
            guard let style, diff.rows.indices.contains(index) else { return 16 }
            let row = diff.rows[index], width = textWidth(diff, sides: old == nil ? 2 : 1)
            var tallest = style.line
            for isOld in old.map({ [$0] }) ?? [true, false] {
                guard let line = isOld ? row.old : row.new else { continue }
                let text = (isOld ? diff.old : diff.new).lines[line], units = text.utf16
                if CGFloat(units.count) * style.advance < width - 1, units.allSatisfy({ (32..<127).contains($0) }) { continue }
                tallest = max(tallest, layout(path, diff, old: isOld, line, width: width).size.height)
            }
            return tallest
        }

        /// A comment's row: its text's height, at least a button's, and the card's room round it (as the SwiftUI row before it had them).
        private func measure(_ id: UUID) -> CGFloat {
            let text = textHeight(id)
            commentTextHeights[id] = text
            let height = max(Theme.paneButton, text) + 16
            commentHeights[id] = height
            return height
        }

        /// A comment's text view, made once and kept while the comment is (as it scrolls out of sight and back).
        private func commentField(_ id: UUID) -> ChangesCommentText {
            if let have = commentViews[id] { return have }
            let field = ChangesCommentText(usingTextLayoutManager: false)
            field.font = Self.commentFont
            field.textColor = .labelColor
            field.drawsBackground = false
            field.isRichText = false
            field.allowsUndo = true
            field.textContainerInset = .zero
            field.textContainer?.lineFragmentPadding = 0
            field.textContainer?.widthTracksTextView = false
            field.isVerticallyResizable = false
            field.isHorizontallyResizable = false
            field.setAccessibilityLabel("Comment")
            field.setAccessibilityPlaceholderValue(Self.commentPrompt)
            field.string = page.comments.first { $0.id == id }?.text ?? ""
            field.onChange = { [weak self] text in self?.typed(id, text) }
            commentViews[id] = field
            return field
        }

        /// The text's height laid out at the width the row leaves it: a line at least.
        private func textHeight(_ id: UUID) -> CGFloat {
            let field = commentField(id)
            let width = max(list.frame.width - 52 - 20 - Self.commentIcon - 12 - Theme.paneButton, 1)
            guard let manager = field.layoutManager, let container = field.textContainer else { return 14 }
            if container.containerSize.width != width { container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude) }
            manager.ensureLayout(for: container)
            return max(ceil(manager.defaultLineHeight(for: Self.commentFont)), ceil(manager.usedRect(for: container).height))
        }

        /// Typed in: the comment takes it, and its row grows or shrinks with it.
        private func typed(_ id: UUID, _ text: String) {
            if let index = page.comments.firstIndex(where: { $0.id == id }), page.comments[index].text != text { page.comments[index].text = text }
            measureComments()
            placeOverlays()
            view?.setNeedsFrame() // the prompt goes with the first letter
        }

        /// A comment row's parts, as the SwiftUI row before it placed them: its card (26 in, 3 down), the icon, the text and Remove,
        /// centred on the card's height.
        private func commentParts(_ rect: CGRect, _ id: UUID) -> (card: CGRect, icon: CGPoint, text: CGRect, remove: CGRect) {
            let card = rect.insetBy(dx: 26, dy: 3), content = card.insetBy(dx: 10, dy: 5), height = commentTextHeights[id] ?? 14
            let remove = CanvasControls.paneButtonRect(center: CGPoint(x: content.maxX - Theme.paneButton / 2, y: content.midY))
            let left = content.minX + Self.commentIcon + 6, right = remove.minX - 6
            return (card, CGPoint(x: content.minX + Self.commentIcon / 2, y: content.midY),
                    CGRect(x: left, y: (content.midY - height / 2).rounded() - 1, width: max(right - left, 1), height: height), remove) // a point up, as the field sat
        }

        /// The comments grow as they are typed in: measured again, and the rows moved if one changed.
        private func measureComments() {
            guard !commentRows.isEmpty, list.frame.width > 0 else { return }
            var changed = false
            for id in commentRows.keys {
                let was = commentHeights[id]
                if measure(id) != was { changed = true }
            }
            if changed { list.invalidateHeights(keeping: true) }
        }

        // MARK: A line's parts

        private func numberWidth(_ diff: FileDiff) -> CGFloat {
            CGFloat(String(max(diff.old.lines.count, diff.new.lines.count)).count) * (style?.advance ?? 7)
        }

        private func sideWidth(_ sides: Int) -> CGFloat { sides == 2 ? (list.frame.width - 1) / 2 : list.frame.width }

        private func textWidth(_ diff: FileDiff, sides: Int) -> CGFloat {
            ChangesCanvas.textWidth(side: sideWidth(sides), number: numberWidth(diff))
        }

        private func sideFrame(_ side: Int, of sides: Int, in rect: CGRect) -> CGRect {
            let width = sideWidth(sides)
            return CGRect(x: rect.minX + CGFloat(side) * (width + 1), y: rect.minY, width: width, height: rect.height)
        }

        private func numberRect(_ frame: CGRect, _ diff: FileDiff) -> CGRect {
            CGRect(x: frame.minX + ChangesCanvas.gutter, y: frame.minY, width: numberWidth(diff), height: frame.height)
        }

        private func textRect(_ frame: CGRect, _ diff: FileDiff) -> CGRect {
            let number = numberWidth(diff)
            return CGRect(x: frame.minX + ChangesCanvas.gutter + number + ChangesCanvas.pad, y: frame.minY,
                          width: ChangesCanvas.textWidth(side: frame.width, number: number), height: frame.height)
        }

        /// The sides a row shows: both, or in one column its old line or its new.
        private func sides(_ old: Bool?) -> [Bool] { old.map { [$0] } ?? [true, false] }

        /// At a run's top (true) or bottom (false), the way to more of the file.
        private func arrow(_ diff: FileDiff, _ index: Int) -> Bool? {
            let above = index > 0 && !diff.shown.contains(index - 1), below = index < diff.rows.count - 1 && !diff.shown.contains(index + 1)
            return above ? true : below ? false : nil
        }

        /// A line as the editor colours it, its changed words on its side's colour.
        func attributed(_ diff: FileDiff, old: Bool, _ line: Int) -> NSAttributedString {
            let side = old ? diff.old : diff.new
            return FileDiff.drawn(side.lines[line], side.marks.indices.contains(line) ? side.marks[line] : [], theme: style?.theme ?? EditorPalette.theme(dark: true),
                                  font: style?.font ?? .monospacedSystemFont(ofSize: 11, weight: .regular), words: side.words[line] ?? [],
                                  word: old ? Self.oldWord : Self.newWord)
        }

        private func layout(_ path: String, _ diff: FileDiff, old: Bool, _ line: Int, width: CGFloat) -> TextLayout {
            let key = TextKey(path: path, line: line, old: old, width: Int((width * 4).rounded()))
            if let have = layouts[key] { return have }
            let made = TextLayout(attributed(diff, old: old, line), width: max(width, 1), lineHeight: CGFloat(style?.lineHeight ?? 1))
            layouts[key] = made
            return made
        }

        private func label(_ key: String, _ text: String, _ font: NSFont, _ color: NSColor, width: CGFloat? = nil,
                           truncation: Truncation = .tail, lineHeight: CGFloat = 1) -> TextLayout {
            if let have = labels[key] { return have }
            if labels.count > 4000 { labels.removeAll(keepingCapacity: true) }
            let made = TextLayout(text, font: font, color: color, width: width.map { max($0, 1) }, truncation: truncation, lineHeight: lineHeight)
            labels[key] = made
            return made
        }

        // MARK: Painting

        /// A changed word's mark, one colour object each for every line, so it is resolved once an appearance and not once a
        /// line. A colour of its own for each appearance: `withAlphaComponent` on a system colour fixes it in the appearance
        /// current as it is made, and the marks kept dark's red after a switch to light.
        static let oldWord = mark(.systemRed), newWord = mark(.systemGreen)

        static func mark(_ base: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                var resolved = base
                appearance.performAsCurrentDrawingAppearance { resolved = base.usingColorSpace(.displayP3) ?? base }
                return resolved.withAlphaComponent(0.35)
            }
        }

        /// The rows' fills, resolved once for an appearance, not for every row of every frame.
        private struct Inks {
            let separator, empty, oldBand, newBand, oldBar, newBar: CanvasColor
        }

        private var resolvedInks: (dark: Bool, inks: Inks)?

        private func inks(_ paint: PaintContext) -> Inks {
            if let resolvedInks, resolvedInks.dark == paint.isDark { return resolvedInks.inks }
            // The label's colour, faint, as SwiftUI's `.fill.quaternary` read on the glass (`quaternarySystemFill` drew black).
            let made = Inks(separator: paint.color(.separatorColor), empty: paint.color(NSColor.labelColor.withAlphaComponent(0.05)),
                            oldBand: paint.color(NSColor.systemRed.withAlphaComponent(0.16)), newBand: paint.color(NSColor.systemGreen.withAlphaComponent(0.16)),
                            oldBar: paint.color(NSColor.systemRed.withAlphaComponent(0.7)), newBar: paint.color(NSColor.systemGreen.withAlphaComponent(0.7)))
            resolvedInks = (paint.isDark, made)
            return made
        }

        private func paint(_ index: Int, _ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard items.indices.contains(index) else { return }
            switch items[index] {
            case .header(let path): header(path, rect, state, &scene, paint)
            case .note(_, let loading):
                let text = label("n\u{0}\(loading)", loading ? "Reading the changes…" : "No text changes to show.", Self.noteFont, .secondaryLabelColor)
                // Drawn before by a plain AppKit view, not a vibrant label: Find's factor for such grey text.
                scene.text(text, at: CGPoint(x: rect.minX + 26, y: rect.minY + 6), cache: paint.cache, scale: paint.scale,
                           appearance: paint.appearance, opacity: EditorFindCanvas.greyInk)
            case .rule:
                scene.shape(CGRect(x: rect.minX, y: rect.minY + 3, width: rect.width, height: 1), fill: inks(paint).separator)
            case .comment(let id):
                let parts = commentParts(rect, id)
                scene.shape(parts.card, radius: 8, fill: paint.color(.quaternarySystemFill))
                scene.symbol("text.bubble", center: parts.icon, size: 10, weight: .regular,
                             color: paint.color(.secondaryLabelColor).opacity(paint.onGlass(symbol: true)), cache: paint.cache,
                             scale: paint.scale, monochrome: true)
                if page.comments.first(where: { $0.id == id })?.text.isEmpty != false { // the prompt, under the empty text view
                    let prompt = label("c\u{0}prompt", Self.commentPrompt, Self.commentFont, .placeholderTextColor)
                    scene.text(prompt, at: parts.text.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance)
                }
                CanvasControls.paneButton("xmark", in: parts.remove,
                                          state: ControlState(hovered: state.hoveredRegion == "remove", pressed: state.pressedRegion == "remove"),
                                          &scene, paint)
            case .line(let path, let line, let old): self.line(index, path, line, old, rect, state, &scene, paint)
            }
        }

        private func line(_ index: Int, _ path: String, _ row: Int, _ old: Bool?, _ rect: CGRect, _ state: RowState,
                          _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard let style, let diff = diffs[path], diff.rows.indices.contains(row) else { return }
            let shown = diff.rows[row], sides = sides(old), arrow = arrow(diff, row)
            let width = textWidth(diff, sides: sides.count)
            for (side, isOld) in sides.enumerated() {
                let frame = sideFrame(side, of: sides.count, in: rect), line = isOld ? shown.old : shown.new
                let inks = inks(paint)
                // A line taken out or put in is on its colour; the side that has no line for it is filled, faintly.
                if shown.changed {
                    scene.shape(frame, fill: line == nil ? inks.empty : isOld ? inks.oldBand : inks.newBand)
                    if line != nil { scene.shape(CGRect(x: frame.minX, y: frame.minY, width: 2, height: frame.height), fill: isOld ? inks.oldBar : inks.newBar) }
                }
                if let line {
                    let digits = String(line + 1), faint = !(shown.changed)
                    let number = label("#\(digits)\u{0}\(faint)\u{0}\(style.font.fontName)\u{0}\(style.font.pointSize)", digits, style.font,
                                       faint ? .tertiaryLabelColor : .secondaryLabelColor, lineHeight: CGFloat(style.lineHeight))
                    // Right-aligned in its box: the digits are each an advance wide.
                    let box = numberRect(frame, diff)
                    scene.text(number, at: CGPoint(x: box.maxX - CGFloat(digits.count) * style.advance, y: frame.minY), cache: paint.cache,
                               scale: paint.scale, appearance: paint.appearance, opacity: EditorFindCanvas.greyInk, smoothed: false) // a plain view drew them before
                    if !(selecting?.row == index && selecting?.side == side) { // the text view over it shows it
                        let text = layout(path, diff, old: isOld, line, width: width)
                        scene.text(text, at: CGPoint(x: textRect(frame, diff).minX, y: frame.minY), cache: paint.cache, scale: paint.scale,
                                   appearance: paint.appearance, smoothed: false)
                    }
                }
                if let arrow {
                    CanvasControls.icon(arrow ? "arrow.up.to.line" : "arrow.down.to.line", size: 8, weight: .semibold,
                                        in: arrowRect(frame, style), state: ControlState(pressed: state.pressedRegion == "arrow\(side)"), &scene, paint)
                }
            }
            if sides.count == 2 {
                scene.shape(CGRect(x: sideFrame(0, of: 2, in: rect).maxX, y: rect.minY, width: 1, height: rect.height), fill: inks(paint).separator)
            }
        }

        private func arrowRect(_ frame: CGRect, _ style: Style) -> CGRect {
            CGRect(x: frame.minX, y: frame.minY, width: ChangesCanvas.gutter, height: style.line)
        }

        /// A header's parts, from the left: the fold's chevron, the name, its folder; from the right: Open File, then
        /// the lines that went and came.
        private struct HeaderParts {
            var chevron: CGRect
            var pill: CGRect?
            var counts: [(text: TextLayout, x: CGFloat)] = []
            var name: (text: TextLayout, x: CGFloat)
            var folder: (text: TextLayout, x: CGFloat)?
        }

        private func headerParts(_ path: String, _ rect: CGRect) -> HeaderParts {
            let relative = EditorPane.relative(path, to: page.root) as NSString
            let chevron = CGRect(x: rect.minX + 6, y: rect.minY, width: 14, height: rect.height)
            var end = rect.maxX - 6, pill: CGRect?
            if page.changes?[path] != .deleted {
                let made = CanvasControls.pillRect(.title("Open File"), font: Self.pillFont, height: 20, trailing: end, midY: rect.midY)
                pill = made
                end = made.minX - 6
            }
            var counts: [(TextLayout, CGFloat)] = []
            if let diff = diffs[path] {
                // SwiftUI's .red and .green as they were on the glass (`CanvasInk.onGlass`), not the system colours as such.
                let dark = view?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                func onGlass(_ color: NSColor) -> NSColor {
                    let ink = CanvasInk.onGlass(color, dark: dark)
                    return NSColor(displayP3Red: CGFloat(ink.r), green: CGFloat(ink.g), blue: CGFloat(ink.b), alpha: CGFloat(ink.a))
                }
                for (text, color) in [("−\(diff.removed)", NSColor.systemRed), ("+\(diff.added)", .systemGreen)] {
                    let laid = label("c\u{0}\(text)\u{0}\(dark)", text, Self.digitsFont, onGlass(color))
                    end -= laid.size.width
                    counts.insert((laid, end), at: 0)
                    end -= 6
                }
            }
            let left = chevron.maxX + 6, room = end - 4 - left, width = Int(room.rounded())
            let nameColor = page.changes?[path].map { NSColor($0.color) } ?? .labelColor
            let name = label("h\u{0}\(path)\u{0}name\u{0}\(page.changes?[path].map { "\($0)" } ?? "")\u{0}\(width)", relative.lastPathComponent,
                             Self.headerFont, nameColor, width: room)
            let folderX = left + name.size.width + 6, folderRoom = end - 4 - folderX
            let folder = folderRoom > 8 && !relative.deletingLastPathComponent.isEmpty
                ? label("h\u{0}\(path)\u{0}folder\u{0}\(Int(folderRoom.rounded()))", relative.deletingLastPathComponent, Self.bodyFont,
                        .secondaryLabelColor, width: folderRoom, truncation: .head)
                : nil
            return HeaderParts(chevron: chevron, pill: pill, counts: counts, name: (name, left), folder: folder.map { ($0, folderX) })
        }

        private func header(_ path: String, _ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            let parts = headerParts(path, rect)
            // The header was SwiftUI's: its chevron a `.secondary` symbol, its words as SwiftUI's vibrant text reads on the glass.
            CanvasControls.icon(CanvasControls.chevron(folded: folded.wrappedValue.contains(path)), size: 8, weight: .semibold,
                                ink: CanvasInk.swiftUI(.secondary, paint), in: parts.chevron, state: ControlState(pressed: state.pressedRegion == "fold"), &scene, paint)
            func put(_ text: TextLayout, _ x: CGFloat, _ opacity: Float) {
                scene.text(text, at: CGPoint(x: x, y: EditorTreeCanvas.Coordinator.labelTop(text, in: rect)), cache: paint.cache,
                           scale: paint.scale, appearance: paint.appearance, opacity: opacity)
            }
            put(parts.name.text, parts.name.x, CanvasInk.swiftUI(page.changes?[path] == nil ? .primary : .colored, paint))
            if let folder = parts.folder { put(folder.text, folder.x, CanvasInk.swiftUI(.secondary, paint)) }
            for count in parts.counts { put(count.text, count.x, CanvasInk.swiftUI(.colored, paint)) }
            if let pill = parts.pill {
                CanvasControls.pill(.title("Open File"), font: Self.pillFont, in: pill,
                                    state: ControlState(hovered: state.hoveredRegion == "open", pressed: state.pressedRegion == "open"), &scene, paint)
            }
        }

        // MARK: Buttons in the rows

        private func regions(_ index: Int, _ rect: CGRect) -> [RowRegion] {
            guard items.indices.contains(index) else { return [] }
            switch items[index] {
            case .header(let path):
                let parts = headerParts(path, rect), isFolded = folded.wrappedValue.contains(path)
                var regions = [RowRegion(id: "fold", rect: parts.chevron, accessibilityLabel: isFolded ? "Show" : "Hide") { [weak self] _ in
                    guard let self else { return }
                    if folded.wrappedValue.remove(path) == nil { folded.wrappedValue.insert(path) }
                }]
                if let pill = parts.pill {
                    regions.append(RowRegion(id: "open", rect: pill, accessibilityLabel: "Open File") { [page] _ in page.open(path, keep: true) })
                }
                return regions
            case .line(let path, let row, let old):
                guard let style, let diff = diffs[path], diff.rows.indices.contains(row) else { return [] }
                let shown = diff.rows[row], sides = sides(old), arrow = arrow(diff, row)
                var regions: [RowRegion] = []
                for (side, isOld) in sides.enumerated() {
                    let frame = sideFrame(side, of: sides.count, in: rect)
                    if let arrow {
                        let name = arrow ? "Show More Above" : "Show More Below"
                        regions.append(RowRegion(id: "arrow\(side)", rect: arrowRect(frame, style), toolTip: name, accessibilityLabel: name) { [page] _ in
                            page.reveal(path, beside: row, above: arrow)
                        })
                    }
                    // A click on a new line's number begins a comment on it; on an old one's, it is nothing.
                    if let line = isOld ? shown.old : shown.new {
                        let region = RowRegion(id: "number\(side)", rect: numberRect(frame, diff), toolTip: isOld ? nil : Self.commentTip) { [page] _ in
                            if !isOld { page.comment(on: path, line: line) }
                        }
                        regions.append(region)
                    }
                }
                return regions
            case .comment(let id):
                return [RowRegion(id: "remove", rect: commentParts(rect, id).remove, toolTip: "Remove", accessibilityLabel: "Remove",
                                  press: { [page] _ in page.comments.removeAll { $0.id == id } }, keyFocus: true)]
            default: return []
            }
        }

        // MARK: VoiceOver

        private func spoken(_ index: Int) -> String? {
            guard items.indices.contains(index) else { return nil }
            switch items[index] {
            case .header(let path):
                let relative = EditorPane.relative(path, to: page.root) as NSString
                let counts = diffs[path].map { ["+\($0.added)", "−\($0.removed)"] } ?? []
                return ([relative.lastPathComponent, relative.deletingLastPathComponent] + counts).filter { !$0.isEmpty }.joined(separator: ", ")
            case .note(_, let loading): return loading ? "Reading the changes…" : "No text changes to show."
            case .line(let path, let row, let old):
                guard let diff = diffs[path], diff.rows.indices.contains(row) else { return nil }
                let shown = diff.rows[row]
                return sides(old).compactMap { isOld -> String? in
                    (isOld ? shown.old : shown.new).map { "\($0 + 1): \((isOld ? diff.old : diff.new).lines[$0])" }
                }.joined(separator: ", ")
            case .rule, .comment: return nil
            }
        }

        private func actions(_ index: Int) -> [(name: String, run: @MainActor () -> Void)] {
            guard items.indices.contains(index), case .line(let path, let row, let old) = items[index], old != true,
                  let line = diffs[path]?.rows[safe: row]?.new else { return [] }
            return [("Comment on This Line", { [page] in page.comment(on: path, line: line) })]
        }

        // MARK: What lies over the rows

        /// Rows come into view: a file's diff is read as its place is seen; a comment's view is put over its row.
        private func cameIntoView(_: Range<Int>) {
            loadInView()
            placeOverlays()
        }

        /// The diffs of the files whose notes are in view, read: after a scroll, and after every update, as a note can
        /// come at rows already in view (a file unfolded, its diff dropped by a refresh, a file newly changed).
        private func loadInView() {
            for index in list.visibleRows where items.indices.contains(index) {
                guard case .note(let path, loading: true) = items[index], !requested.contains(path) else { continue }
                requested.insert(path)
                Task { [page, weak self] in
                    await page.loadDiff(path)
                    self?.requested.remove(path)
                }
            }
        }

        private func scrolled() {
            // A click's text view with nothing selected in it goes with the scroll; one with a selection follows it.
            if let selecting, selecting.view.selectedRange().length == 0 { letGoOfSelection() }
            placeOverlays()
        }

        /// Each comment's view and the text view over its row, where the row is now; out of sight, out of the canvas.
        func placeOverlays() {
            guard let view, list.frame.width > 0 else { return }
            let visible = list.visibleRows
            // A comment whose row is gone (its file folded, its diff read again) is taken out of the canvas with it.
            for (id, host) in commentViews where commentRows[id] == nil && host.superview != nil { host.removeFromSuperview() }
            for (id, row) in commentRows {
                guard visible.contains(row) else {
                    commentViews[id]?.removeFromSuperview()
                    continue
                }
                let field = commentField(id)
                let frame = commentParts(list.rect(ofRow: row), id).text
                if field.frame != frame { field.frame = frame }
                if field.superview !== view { view.addSubview(field) }
                // A comment just begun takes the keys, from whatever had them (the sidebar's search, with no pane open).
                if commentsPlaced.insert(id).inserted, field.string.isEmpty {
                    DispatchQueue.main.async { [weak field] in
                        guard let field, let window = field.window, window.firstResponder !== field else { return }
                        window.makeFirstResponder(field)
                    }
                }
            }
            if let selecting {
                if visible.contains(selecting.row), let frame = selectionFrame(selecting.row, selecting.side) {
                    if selecting.view.frame != frame { selecting.view.frame = frame }
                } else {
                    letGoOfSelection()
                }
            }
            // With views over the rows, frames go on screen with them; without, as soon as drawn (no wait).
            let over = !overlays.isEmpty
            if view.presentsWithTransaction != over { view.presentsWithTransaction = over }
        }

        private func selectionFrame(_ row: Int, _ side: Int) -> CGRect? {
            guard items.indices.contains(row), case .line(let path, _, let old) = items[row], let diff = diffs[path] else { return nil }
            return textRect(sideFrame(side, of: sides(old).count, in: list.rect(ofRow: row)), diff)
        }

        /// A press on a line's text: a text view of it is put over it, under the press, and selecting goes on there.
        /// False when the press is not on a line's text.
        func pressed(_ event: NSEvent) -> Bool {
            guard let view, let selectable = beginSelection(at: view.convert(event.locationInWindow, from: nil)) else { return false }
            selectable.mouseDown(with: event)
            return true
        }

        /// Puts a text view of the line's text over the side at `point` (in the canvas), with the keys; nil when the point
        /// is not on a line's text. A press hands its event on to it; the smoke check selects in it without a press, as
        /// the text view's own tracking loop driven by made-up events broke the test run.
        func beginSelection(at point: CGPoint) -> NSTextView? {
            letGoOfSelection()
            guard let view, let style else { return nil }
            guard let row = list.row(at: point), case .line(let path, let index, let old) = items[row], let diff = diffs[path],
                  diff.rows.indices.contains(index) else { return nil }
            let sides = sides(old), rect = list.rect(ofRow: row)
            guard let side = sides.indices.first(where: { sideFrame($0, of: sides.count, in: rect).contains(point) }),
                  let line = sides[side] ? diff.rows[index].old : diff.rows[index].new,
                  case let box = textRect(sideFrame(side, of: sides.count, in: rect), diff),
                  point.x >= box.minX, point.x < min(box.maxX, list.frame.maxX - Self.scrollerStrip),
                  let frame = selectionFrame(row, side) else { return nil }
            let text = NSMutableAttributedString(attributedString: attributed(diff, old: sides[side], line))
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineHeightMultiple = style.lineHeight
            text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
            let selectable = SelectableText(usingTextLayoutManager: false)
            selectable.isEditable = false
            selectable.isSelectable = true
            selectable.drawsBackground = false
            selectable.textContainerInset = .zero
            selectable.textContainer?.lineFragmentPadding = 0
            selectable.textContainer?.widthTracksTextView = true
            selectable.isVerticallyResizable = false
            selectable.isHorizontallyResizable = false
            selectable.clipsToBounds = true
            selectable.frame = frame
            selectable.textStorage?.setAttributedString(text)
            view.addSubview(selectable)
            selecting = (row, items[row], side, selectable)
            view.presentsWithTransaction = true
            view.setNeedsFrame()
            view.window?.makeFirstResponder(selectable)
            return selectable
        }

        func letGoOfSelection() {
            guard let selecting else { return }
            self.selecting = nil
            selecting.view.removeFromSuperview()
            view?.presentsWithTransaction = !overlays.isEmpty
            view?.setNeedsFrame()
        }

        /// The views over the rows, for VoiceOver to read among them.
        var overlays: [NSView] { commentViews.values.filter { $0.superview != nil } + (selecting.map { [$0.view] } ?? []) }

        /// A line's text to select in, drawn as the canvas draws it.
        private final class SelectableText: NSTextView {
            override func draw(_ rect: NSRect) {
                NSGraphicsContext.current?.cgContext.setShouldSmoothFonts(false)
                super.draw(rect)
            }
        }
    }
}

/// A comment's text, being written over its row (`ChangesCanvas.Coordinator.commentField`): each change told.
final class ChangesCommentText: NSTextView {
    var onChange: ((String) -> Void)?

    override func didChangeText() {
        super.didChangeText()
        onChange?(string)
    }
}

/// The canvas of the Changes tab: a press on a line's text is the text view's laid over it, a new width measures the
/// rows again, and the views over the rows are read by VoiceOver in their places among the rows.
final class ChangesCanvasView: CanvasView {
    weak var coordinator: ChangesCanvas.Coordinator?

    override func mouseDown(with event: NSEvent) {
        if coordinator?.pressed(event) != true { super.mouseDown(with: event) }
    }

    override func layout() {
        super.layout()
        coordinator?.laidOut()
    }

    override func accessibilityChildren() -> [Any]? {
        // The overlays' own elements (a field's, a text view's), which the canvas appends after its rows: placed among
        // the rows here instead, once each.
        let overlays = NSAccessibility.unignoredChildren(from: coordinator?.overlays ?? []) as [AnyObject]
        let rows = (super.accessibilityChildren() ?? []).filter { row in !overlays.contains { $0 === row as AnyObject } }
        guard !overlays.isEmpty else { return rows }
        // Each after the last row above it, the rows in their own order; the screen's y goes up.
        func top(_ element: Any) -> CGFloat { (element as? NSAccessibilityProtocol)?.accessibilityFrame().maxY ?? 0 }
        var waiting = overlays.sorted { top($0) > top($1) }, merged: [Any] = []
        for row in rows {
            while let next = waiting.first, top(next) > top(row) { merged.append(waiting.removeFirst()) }
            merged.append(row)
        }
        return merged + waiting
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
