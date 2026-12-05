// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzLanguages
import SwiftUI

/// A Markdown file as it reads, drawn on the canvas (docs/gpu-interface.md) as the SwiftUI preview before it laid it out: a row a
/// block (`Markdown.blocks`), each laid out once a width and appearance, a frame painting only the rows in view, the
/// picture moved as it scrolls (`overscan`). Headings, paragraphs with their inline styles, lists and tasks, quotes,
/// rules, code coloured as its language (clipped where wider than the pane), tables as SwiftUI's Grid shares their
/// width, pictures of this Mac and the web (a host's are not fetched), their text standing for them until loaded.
struct MarkdownCanvas: NSViewRepresentable {
    let text: String
    /// The code's font.
    let font: NSFont
    /// Where the file's own pictures are: nil on a host, whose pictures are not fetched.
    var folder: URL?
    @Environment(\.colorScheme) private var scheme
    /// A click in it: the column it is in has the keys (it has no text view to say so).
    var attend: () -> Void = {}
    /// A link: true when it was taken (a file beside this one); else the system opens it.
    var open: (URL) -> Bool = { _ in false }

    static let id = NSUserInterfaceItemIdentifier("markdown-canvas")

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CanvasView {
        let view = MarkdownCanvasView() ?? MarkdownCanvasView(renderer: nil)!
        view.identifier = Self.id
        let list = ListElement()
        list.showsScroller = true
        list.insets = (12, 12) // `.padding(.vertical, 12)`
        list.rowHeight = 17 // the wheel's step: a line of text
        let c = context.coordinator
        list.heightOfRow = { [weak c] index in c?.height(index) ?? 0 }
        list.paintRow = { [weak c] index, rect, state, scene, paint in c?.paint(index, rect, &scene, paint) }
        list.onClick = { [weak c] _, _ in c?.attend() }
        list.onScroll = { [weak c] offset in c?.scrolled(to: offset) }
        list.onVisibleRowsChange = { [weak c] rows in c?.shown(rows) }
        view.coordinator = c
        list.accessibilityLabel = { [weak c] index in c?.label(index) }
        list.accessibilityRole = { [weak c] index in c?.isHeading(index) == true ? CanvasAccessibilityElement.heading : .staticText }
        list.regions = { [weak c] index, rect in c?.regions(index, rect) ?? [] }
        // A code block wider than its box scrolls sideways under the fingers, as its own ScrollView did.
        list.contentWidthOfRow = { [weak c] index in c?.contentWidth(index) }
        view.root = list
        list.overscan = 300 // the canvas is the list alone
        (c.view, c.list) = (view, list)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let c = context.coordinator
        c.attend = attend
        c.folder = folder
        c.open = open
        guard let list = c.list else { return }
        let dark = scheme == .dark
        if c.text != text || c.font != font || c.dark != dark {
            if c.text != text { c.blocks = Markdown.blocks(text) }
            (c.text, c.font, c.dark) = (text, font, dark)
            c.forget()
            list.rowCount = c.blocks.count
            list.invalidateHeights(keeping: true)
            view.setNeedsFrame()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    // MARK: Measures, as the SwiftUI preview had them

    /// `.frame(maxWidth: 760)` inside `.padding(.horizontal, 20)`, centred.
    static let most: CGFloat = 760, margin: CGFloat = 20
    /// The stack's spacing, a list's indent and its mark's slot, the HStack's spacing, a quote's bar and indent.
    static let spacing: CGFloat = 10, indent: CGFloat = 20, markWidth: CGFloat = 20, gap: CGFloat = 6, bar: CGFloat = 3, quoteIndent: CGFloat = 12
    /// A code block's padding and corner; a table's column and row spacing.
    static let codePad: CGFloat = 10, codeRadius: CGFloat = 8, columnGap: CGFloat = 16, rowGap: CGFloat = 6

    /// macOS's `.body`, `.title`, `.title2`, `.title3`.
    static let body = NSFont.systemFont(ofSize: 13)
    static func heading(_ level: Int) -> CGFloat { [22, 17, 15][min(max(level, 1), 3) - 1] }

    @MainActor final class Coordinator {
        weak var view: CanvasView?
        weak var list: ListElement?
        var attend: () -> Void = {}
        var text: String?, font: NSFont?, dark = true
        var blocks: [Markdown.Block] = []
        var folder: URL?
        var open: (URL) -> Bool = { _ in false }
        /// Pictures as they come in, by their address; nil while one loads, or could not be read.
        private var pictures: [URL: NSImage?] = [:]

        /// A block laid out for a width: what its row paints, from the row's top.
        struct Laid {
            var height: CGFloat = 0
            /// Where the block's content starts (its list's and quote's indents), and its text, with its top.
            var left: CGFloat = 0, top: CGFloat = 0
            var text: TextLayout?
            /// What `text` was laid out from, and each cell's: a selection's text view is given the same.
            var attributed: NSAttributedString?, cellTexts: [[NSAttributedString]] = []
            var marker: TextLayout?
            /// A code block's box, from the content's left, and its text.
            var box: CGRect?
            /// A table's cells, each column's left and each row's top, and its rule's place.
            var cells: [[TextLayout]] = [], columns: [CGFloat] = [], rows: [CGFloat] = [], rule: CGRect?
            var line: CGRect?
            var quoted = false
            /// A picture: its address and its box, from the content's left.
            var picture: (url: URL, image: NSImage, box: CGRect)?
            /// The links in its text, and in each cell of a table (by row and column).
            var links: [Link] = [], cellLinks: [[[Link]]] = []
        }

        struct Link { let range: NSRange, url: URL, text: String }

        static func links(_ text: NSAttributedString) -> [Link] {
            var found: [Link] = []
            text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                guard let url = value as? URL else { return }
                found.append(Link(range: range, url: url, text: (text.string as NSString).substring(with: range)))
            }
            return found
        }

        private var laid: [Int: Laid] = [:]
        private var laidWidth: CGFloat = -1

        /// Each code block coloured, kept across widths: tree-sitter is asked once a text and appearance.
        private var codes: [Int: NSAttributedString] = [:]

        func forget() {
            (laid, laidWidth, codes) = ([:], -1, [:])
            letGoOfSelection() // its text is not the block's any more
        }

        /// The column's left and width in the list.
        private func column(_ width: CGFloat) -> (x: CGFloat, width: CGFloat) {
            let inner = max(min(width - 2 * MarkdownCanvas.margin, MarkdownCanvas.most), 1)
            return ((width - inner) / 2, inner)
        }

        func height(_ index: Int) -> CGFloat { lay(index)?.height ?? 0 }

        private func lay(_ index: Int) -> Laid? {
            guard let list, blocks.indices.contains(index) else { return nil }
            if list.frame.width != laidWidth { (laid, laidWidth) = ([:], list.frame.width) }
            if let have = laid[index] { return have }
            let made = layOut(blocks[index], width: column(laidWidth).width, last: index == blocks.count - 1)
            laid[index] = made
            return made
        }

        private func layOut(_ block: Markdown.Block, width: CGFloat, last: Bool) -> Laid {
            var out = Laid(quoted: block.quoted)
            out.left = CGFloat(max(0, block.depth - 1)) * MarkdownCanvas.indent + (block.quoted ? MarkdownCanvas.quoteIndent : 0)
            if block.depth > 0 {
                out.marker = TextLayout(block.marker ?? "", font: MarkdownCanvas.body, color: .secondaryLabelColor)
                out.left += MarkdownCanvas.markWidth + MarkdownCanvas.gap
            }
            let room = max(width - out.left, 1)
            var content: CGFloat = 0
            switch block.kind {
            case .rule:
                out.line = CGRect(x: 0, y: 0, width: room, height: 1)
                content = 1
            case .heading(let level):
                out.top = level < 3 ? 8 : 2
                let attributed = Self.attributed(block.text, size: MarkdownCanvas.heading(level), weight: .semibold)
                let made = TextLayout(attributed, width: room)
                (out.text, out.links, out.attributed) = (made, Self.links(attributed), attributed)
                content = out.top + made.size.height
            case .code(let hint):
                let attributed = code(block, hint)
                let made = TextLayout(attributed) // no wrap: wider than its box, it scrolls sideways (`contentWidth`)
                (out.text, out.attributed) = (made, attributed)
                out.box = CGRect(x: 0, y: 0, width: room, height: made.size.height + 2 * MarkdownCanvas.codePad)
                content = out.box!.height
            case .table:
                content = table(block, room, &out)
            case .paragraph:
                // A picture fills the room up to 600 wide, as tall as its shape makes it (`.resizable().scaledToFit()`).
                if let url = picture(block), case let image?? = pictures[url], image.size.width > 0 {
                    let width = min(room, 600), box = CGRect(x: 0, y: 0, width: width, height: (width * image.size.height / image.size.width).rounded())
                    out.picture = (url, image, box)
                    content = box.height
                    break
                }
                // Its text stands for it until it has come (`AsyncImage`'s placeholder).
                let attributed = Self.attributed(block.text, color: block.image == nil ? .labelColor : .secondaryLabelColor)
                let made = TextLayout(attributed, width: room)
                (out.text, out.links, out.attributed) = (made, Self.links(attributed), attributed)
                content = made.size.height
            }
            out.height = content + (last ? 0 : MarkdownCanvas.spacing)
            return out
        }

        /// SwiftUI's Grid as the SwiftUI preview filled it: each column its widest cell, the room left shared equally among
        /// them (the rule under the heads is as wide as the room), rows `rowGap` apart, the rule among them as a row.
        private func table(_ block: Markdown.Block, _ room: CGFloat, _ out: inout Laid) -> CGFloat {
            let count = block.cells.map(\.count).max() ?? 0
            guard count > 0 else { return 0 }
            let attributed = block.cells.enumerated().map { row, cells in
                (0..<count).map { column in Self.attributed(column < cells.count ? cells[column] : AttributedString(), weight: row == 0 ? .semibold : .regular) }
            }
            out.cells = attributed.map { $0.map { TextLayout($0) } }
            out.cellTexts = attributed
            out.cellLinks = attributed.map { $0.map(Self.links) }
            var widths = (0..<count).map { column in out.cells.map { $0[column].advance }.max() ?? 0 }
            let spare = room - widths.reduce(0, +) - CGFloat(count - 1) * MarkdownCanvas.columnGap
            if spare > 0 { widths = widths.map { $0 + spare / CGFloat(count) } }
            var x: CGFloat = 0
            out.columns = widths.map { width in defer { x += width + MarkdownCanvas.columnGap }; return x }
            var y: CGFloat = 0
            for (row, cells) in out.cells.enumerated() {
                out.rows.append(y)
                y += cells.map(\.size.height).max() ?? 0
                if row == 0 {
                    out.rule = CGRect(x: 0, y: y + MarkdownCanvas.rowGap, width: max(room, x - MarkdownCanvas.columnGap), height: 1)
                    y += MarkdownCanvas.rowGap + 1
                }
                if row < out.cells.count - 1 { y += MarkdownCanvas.rowGap }
            }
            return y
        }

        /// A code block coloured as the language its fence names, as the SwiftUI preview coloured it.
        private func code(_ block: Markdown.Block, _ hint: String?) -> NSAttributedString {
            if let have = codes[block.id] { return have }
            let text = String(block.text.characters)
            var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if lines.last == "" { lines.removeLast() }
            let name = hint?.lowercased() ?? ""
            let language = CodeLanguage.allLanguages.first { $0.id.rawValue == name || $0.extensions.contains(name) } ?? .plainText
            let marks = FileDiff.marks(lines, language), theme = EditorPalette.theme(dark: dark), font = font ?? MarkdownCanvas.body
            let whole = NSMutableAttributedString()
            for index in lines.indices {
                if index > 0 { whole.append(NSAttributedString(string: "\n", attributes: [.font: font])) }
                whole.append(FileDiff.drawn(lines[index], marks[index], theme: theme, font: font))
            }
            codes[block.id] = whole
            return whole
        }

        /// Foundation's inline intents as a Text draws them: strong bold, emphasis italic, code monospaced, struck text
        /// struck, a link in the tint.
        /// A link as SwiftUI's Text drew it on the glass (editor-preview.png and -light: its core (90, 154, 248) and
        /// (39, 93, 201)), less the primary ink the text it is in is drawn at.
        static let link = NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return dark ? NSColor(displayP3Red: 90 / 255, green: 154 / 255, blue: 248 / 255, alpha: CGFloat(1 / CanvasInk.swiftUI(.primary, dark: true)))
                : NSColor(displayP3Red: 39 / 255, green: 93 / 255, blue: 201 / 255, alpha: CGFloat(1 / CanvasInk.swiftUI(.primary, dark: false)))
        }

        static func attributed(_ text: AttributedString, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                               color: NSColor = .labelColor) -> NSAttributedString {
            let out = NSMutableAttributedString()
            for run in text.runs {
                let intent = run.inlinePresentationIntent ?? []
                let weight = intent.contains(.stronglyEmphasized) ? .bold : weight
                var made = intent.contains(.code) ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
                if intent.contains(.emphasized) { made = NSFontManager.shared.convert(made, toHaveTrait: .italicFontMask) }
                var attributes: [NSAttributedString.Key: Any] = [.font: made, .foregroundColor: run.link == nil ? color : link]
                if let link = run.link { attributes[.link] = link }
                if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                out.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
            }
            return out
        }

        /// Where a block's picture is: one of the web as it is, the file's own beside it on this Mac only.
        private func picture(_ block: Markdown.Block) -> URL? {
            guard let image = block.image else { return nil }
            let url = image.scheme == nil ? folder?.appending(path: image.relativePath) : image
            guard let url, ["http", "https", "file"].contains(url.scheme ?? "") else { return nil }
            if pictures[url] == nil { load(url) }
            return url
        }

        /// Reads a picture off the main thread; once in, its row is laid out again to its height.
        private func load(_ url: URL) {
            pictures[url] = .some(nil)
            Task { [weak self] in
                let data: Data? = if url.isFileURL { try? await Task.detached { try Data(contentsOf: url) }.value }
                    else { try? await URLSession.shared.data(from: url).0 }
                guard let self, let data, let image = NSImage(data: data) else { return }
                pictures[url] = image
                for (index, block) in blocks.enumerated() where block.image != nil && laid[index]?.picture == nil { laid[index] = nil }
                list?.invalidateHeights(keeping: true)
                view?.setNeedsFrame()
            }
        }

        // MARK: Selecting, in a text view laid over the block

        /// The block whose text is being selected (a table's cell by its row and column), and the text view over it.
        private(set) var selecting: (index: Int, cell: [Int]?, view: NSTextView)?

        /// A press on a block's text: a text view of it over it takes the press, as SwiftUI's selectable Text did. Not on
        /// a link (its region's) or a picture.
        func pressed(_ event: NSEvent) -> Bool {
            guard let view, let list else { return false }
            let point = view.convert(event.locationInWindow, from: nil)
            guard let index = list.row(at: point), let laid = lay(index) else { return false }
            let rect = list.contentRect(ofRow: index)
            guard !regions(index, rect).contains(where: { $0.rect.contains(point) }) else { return false }
            attend()
            guard let selectable = beginSelection(index, laid, rect, at: point) else { return false }
            selectable.mouseDown(with: event)
            return true
        }

        /// A text view over the block's text at `point` (in the canvas), with the keys; nil off any text. What a press
        /// does before it hands the press on; the smoke check selects in it without one (a text view's tracking loop of
        /// made-up events stalls the test run).
        func beginSelection(at point: CGPoint) -> NSTextView? {
            guard let list, let index = list.row(at: point), let laid = lay(index) else { return nil }
            return beginSelection(index, laid, list.contentRect(ofRow: index), at: point)
        }

        private func beginSelection(_ index: Int, _ laid: Laid, _ rect: CGRect, at point: CGPoint) -> NSTextView? {
            letGoOfSelection()
            guard let view, let list else { return nil }
            let left = rect.minX + column(list.frame.width).x + laid.left, top = rect.minY
            let room = column(list.frame.width).width - laid.left
            var target: (text: NSAttributedString, frame: CGRect, cell: [Int]?, wraps: Bool)?
            if let box = laid.box, let text = laid.text, let attributed = laid.attributed {
                let shift = list.sidewaysOffset(ofRow: index), frame = box.offsetBy(dx: left + shift, dy: top)
                let inner = frame.insetBy(dx: MarkdownCanvas.codePad, dy: MarkdownCanvas.codePad)
                if inner.insetBy(dx: 0, dy: -MarkdownCanvas.codePad).contains(point) {
                    target = (attributed, CGRect(x: inner.minX - shift, y: inner.minY, width: max(text.advance.rounded(.up) + 2, inner.width), height: inner.height), nil, false)
                }
            } else if let text = laid.text, let attributed = laid.attributed {
                let frame = CGRect(x: left, y: top + laid.top, width: room, height: text.size.height)
                if frame.contains(point) { target = (attributed, frame, nil, true) }
            } else {
                for (row, cells) in laid.cells.enumerated() {
                    for (column, cell) in cells.enumerated() {
                        let frame = CGRect(x: left + laid.columns[column], y: top + laid.rows[row], width: cell.advance.rounded(.up) + 2, height: cell.size.height)
                        if frame.contains(point) { target = (laid.cellTexts[row][column], frame, [row, column], false) }
                    }
                }
            }
            guard let target else { return nil }
            let selectable = NSTextView(usingTextLayoutManager: false)
            selectable.isEditable = false
            selectable.isSelectable = true
            selectable.drawsBackground = false
            selectable.textContainerInset = .zero
            selectable.textContainer?.lineFragmentPadding = 0
            selectable.textContainer?.widthTracksTextView = target.wraps
            if !target.wraps { selectable.textContainer?.size = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude) }
            selectable.isVerticallyResizable = false
            selectable.isHorizontallyResizable = false
            selectable.frame = target.frame
            selectable.textStorage?.setAttributedString(target.text)
            // A code block's text view is cut at its box, as the text drawn there is.
            let holder = NSView(frame: laid.box == nil ? target.frame : target.frame.intersection(
                (laid.box ?? .zero).offsetBy(dx: left + list.sidewaysOffset(ofRow: index), dy: top).insetBy(dx: MarkdownCanvas.codePad, dy: 0)))
            holder.clipsToBounds = true
            selectable.frame.origin = CGPoint(x: target.frame.minX - holder.frame.minX, y: target.frame.minY - holder.frame.minY)
            holder.addSubview(selectable)
            view.addSubview(holder)
            selecting = (index, target.cell, selectable)
            view.presentsWithTransaction = true // the text view and the canvas under it move in the same frame
            view.setNeedsFrame()
            view.window?.makeFirstResponder(selectable)
            return selectable
        }

        func letGoOfSelection() {
            guard let selecting else { return }
            self.selecting = nil
            selecting.view.superview?.removeFromSuperview()
            view?.presentsWithTransaction = false
            view?.setNeedsFrame()
        }

        private var toldOffset: CGFloat = 0

        /// The text view follows its block as the list scrolls; with nothing selected in it, it goes.
        func scrolled(to offset: CGFloat) {
            let delta = offset - toldOffset
            toldOffset = offset
            guard let selecting, let holder = selecting.view.superview else { return }
            if selecting.view.selectedRange().length == 0 { return letGoOfSelection() }
            holder.frame.origin.y -= delta
        }

        /// A block scrolled out of sight takes its text view with it.
        func shown(_ rows: Range<Int>) {
            if let selecting, !rows.contains(selecting.index) { letGoOfSelection() }
        }

        // MARK: Painting

        /// How much wider than the list a row is: a code block whose text is wider than its box.
        func contentWidth(_ index: Int) -> CGFloat? {
            guard let laid = lay(index), let box = laid.box, let text = laid.text, let list else { return nil }
            let over = text.advance - (box.width - 2 * MarkdownCanvas.codePad)
            return over > 0 ? list.frame.width + over.rounded(.up) : nil
        }

        /// A link's press: `open`'s to take, else the system's, as the SwiftUI Text's `openURL`.
        private func follow(_ url: URL) {
            if !open(url) { NSWorkspace.shared.open(url) }
        }

        /// A row's links, each line of one a region: the pointing hand over it, VoiceOver's link, a click that follows it.
        func regions(_ index: Int, _ rect: CGRect) -> [RowRegion] {
            guard let laid = lay(index), let list else { return [] }
            let left = rect.minX + column(list.frame.width).x + laid.left, top = rect.minY
            var regions: [RowRegion] = []
            func add(_ links: [Link], _ text: TextLayout, at origin: CGPoint) {
                for (number, link) in links.enumerated() {
                    for (part, box) in text.rects(for: link.range).enumerated() {
                        regions.append(RowRegion(id: "link \(regions.count) \(number) \(part)", rect: box.offsetBy(dx: origin.x, dy: origin.y),
                                                 accessibilityLabel: link.text, accessibilityRole: .link, cursor: .pointingHand,
                                                 press: { [weak self] _ in self?.follow(link.url) }))
                    }
                }
            }
            if let text = laid.text, laid.box == nil { add(laid.links, text, at: CGPoint(x: left, y: top + laid.top)) }
            for (row, cells) in laid.cellLinks.enumerated() {
                for (column, links) in cells.enumerated() where !links.isEmpty {
                    add(links, laid.cells[row][column], at: CGPoint(x: left + laid.columns[column], y: top + laid.rows[row]))
                }
            }
            return regions
        }

        func paint(_ index: Int, _ rect: CGRect, _ scene: inout SoltzCanvas.Scene, _ p: PaintContext) {
            guard let laid = lay(index), let list else { return }
            // A row scrolled sideways is given moved left by its offset: what does not scroll is put back.
            let shift = list.sidewaysOffset(ofRow: index)
            let x = rect.minX + column(list.frame.width).x, left = x + laid.left, top = rect.minY
            let room = column(list.frame.width).width - laid.left
            let primary = CanvasInk.swiftUI(.primary, p), secondary = CanvasInk.swiftUI(.secondary, p)
            if laid.quoted {
                scene.shape(CGRect(x: x + shift, y: top, width: MarkdownCanvas.bar, height: laid.height - (index == blocks.count - 1 ? 0 : MarkdownCanvas.spacing)),
                            fill: p.color(.tertiaryLabelColor).opacity(p.isDark ? 0.54 : 0.5)) // SwiftUI's vibrancy fills a shape fainter (editor-preview*.png)
            }
            if let marker = laid.marker {
                // On its text's first baseline (`.firstTextBaseline`).
                let baseline = laid.box == nil ? laid.text.map { $0.firstBaseline - marker.firstBaseline } ?? 0 : 0
                scene.text(marker, at: CGPoint(x: left + shift - MarkdownCanvas.gap - marker.advance(scale: p.scale), y: top + laid.top + baseline),
                           cache: p.cache, scale: p.scale, appearance: p.appearance, opacity: secondary)
            }
            if let line = laid.line { scene.shape(line.offsetBy(dx: left, dy: top), fill: p.color(.separatorColor).opacity(0.8)) }
            if let box = laid.box, let text = laid.text, !(selecting?.index == index) {
                // The box stays; the text in it scrolls.
                let frame = box.offsetBy(dx: left + shift, dy: top)
                scene.shape(frame, radius: MarkdownCanvas.codeRadius, fill: p.color(.quaternarySystemFill).opacity(p.isDark ? 1.5 : 1.14))
                scene.pushClip(frame.insetBy(dx: MarkdownCanvas.codePad, dy: 0))
                scene.text(text, at: CGPoint(x: frame.minX + MarkdownCanvas.codePad - shift, y: frame.minY + MarkdownCanvas.codePad),
                           cache: p.cache, scale: p.scale, appearance: p.appearance)
                scene.popClip()
            } else if let text = laid.text, !(selecting?.index == index && selecting?.cell == nil) {
                scene.text(text, at: CGPoint(x: left, y: top + laid.top), cache: p.cache, scale: p.scale, appearance: p.appearance, opacity: primary)
            }
            if let picture = laid.picture {
                // A texture of its own at the picture's own size, scaled by the GPU: a new width makes nothing new.
                scene.picture(picture.url.absoluteString, in: picture.box.offsetBy(dx: left, dy: top), cache: p.cache) {
                    picture.image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                }
            }
            if !laid.cells.isEmpty {
                scene.pushClip(CGRect(x: left, y: top, width: room, height: laid.height))
                for (row, cells) in laid.cells.enumerated() {
                    for (column, cell) in cells.enumerated() where !(selecting?.index == index && selecting?.cell == [row, column]) {
                        scene.text(cell, at: CGPoint(x: left + laid.columns[column], y: top + laid.rows[row]), cache: p.cache, scale: p.scale,
                                   appearance: p.appearance, opacity: primary)
                    }
                }
                if let rule = laid.rule { scene.shape(rule.offsetBy(dx: left, dy: top), fill: p.color(.separatorColor).opacity(0.8)) }
                scene.popClip()
            }
        }

        func isHeading(_ index: Int) -> Bool {
            guard blocks.indices.contains(index), case .heading = blocks[index].kind else { return false }
            return true
        }

        func label(_ index: Int) -> String? {
            guard blocks.indices.contains(index) else { return nil }
            let block = blocks[index]
            if block.kind == .table { return block.cells.map { $0.map { String($0.characters) }.joined(separator: ", ") }.joined(separator: "; ") }
            return [block.marker, String(block.text.characters)].compactMap(\.self).joined(separator: " ")
        }
    }
}

/// The Markdown canvas: a press on a block's text is the text view's laid over it (`Coordinator.pressed`).
final class MarkdownCanvasView: CanvasView {
    weak var coordinator: MarkdownCanvas.Coordinator?

    override func mouseDown(with event: NSEvent) {
        if coordinator?.pressed(event) != true { super.mouseDown(with: event) }
    }
}
