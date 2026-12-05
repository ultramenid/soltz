// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CodeEditSourceEditor
import SoltzCanvas
import SwiftUI

/// What the Find view found, drawn on the canvas (docs/gpu-interface.md), laid out as the AppKit list before it was: each file's name on a card with its fold and Open File, then its lines, numbered at the gutter's right and
/// coloured as the file is, what was found marked in the tint, a rule over lines that do not follow those before them,
/// the line the arrows are at lit and kept in the middle. A long line wraps. A line's text is laid out once an answer
/// (and again only for a line that wraps when the width changes); a frame paints only the rows in view.
struct EditorFindCanvas: NSViewRepresentable {
    let page: EditorPage
    let find: EditorFind
    let dark: Bool
    let folded: Set<String>
    let fold: (String) -> Void

    static let id = NSUserInterfaceItemIdentifier("editor-find")
    /// A file's row: its card of 30, 6 over it and 2 under it; the rule's row, the rule 6 down.
    static let headerHeight: CGFloat = 38, ruleHeight: CGFloat = 13
    /// "Open File", as `Pill(height: 20, font: Theme.chrome)`.
    static let pillFont = NSFont.systemFont(ofSize: 10, weight: .medium), pillHeight: CGFloat = 20
    /// The code's ink on the glass, against its colours: the old rows drew with a plain view, not a vibrant label, so
    /// the tree's factors may not hold. To be set from `editor-find` against the AppKit list's, dark and light.
    static let codeInk: Float = 1, greyInk: Float = 1

    func makeCoordinator() -> Coordinator { Coordinator(page) }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        view.identifier = Self.id
        let list = ListElement()
        list.showsScroller = true // the scroll view's autohiding scroller
        list.insets = (4, 4) // its content insets
        let coordinator = context.coordinator
        list.heightOfRow = { [weak coordinator] index in coordinator?.height(index) ?? 0 }
        list.paintRow = { [weak coordinator] index, rect, state, scene, paint in coordinator?.paint(index, rect, state, &scene, paint) }
        list.onClick = { [weak coordinator] index, _ in coordinator?.click(index) }
        list.toolTip = { [weak coordinator] index, _ in coordinator?.hit(index) != nil ? "Open the file at this line" : nil }
        list.accessibilityLabel = { [weak coordinator] index in coordinator?.label(index) }
        list.accessibilityRole = { [weak coordinator] index in coordinator?.hit(index) != nil ? .button : .staticText }
        list.regions = { [weak coordinator] index, rect in coordinator?.regions(index, rect) ?? [] }
        view.root = list
        list.overscan = 300 // the canvas is the list alone: a scroll moves its picture (`ListElement.overscan`)
        (coordinator.view, coordinator.list) = (view, list)
        coordinator.picked = find.picked // as `onChange`: what is picked as it appears is not scrolled to
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let coordinator = context.coordinator
        coordinator.page = page
        coordinator.fold = fold
        guard let list = coordinator.list else { return }
        let font = EditorPalette.font(page.font), expression = find.expression
        let key = Coordinator.Key(paths: find.files.map(\.path), rows: find.files.map(\.rows), pattern: expression?.pattern,
                                  options: expression?.options.rawValue, font: font, lineHeight: page.font.lineHeight, dark: dark)
        if key != coordinator.key {
            coordinator.key = key
            coordinator.build(find, font: font, theme: EditorPalette.theme(dark: dark), expression: expression, lineHeight: page.font.lineHeight)
            list.rowHeight = coordinator.lineHeight // the wheel's step: a line of code
            coordinator.folded = folded
            coordinator.arrange()
            list.rowCount = coordinator.items.count
            list.invalidateHeights(keeping: false) // a new answer: the offset stays, as a table's reload kept it
            view.setNeedsFrame()
        } else if folded != coordinator.folded {
            coordinator.folded = folded
            coordinator.arrange()
            list.rowCount = coordinator.items.count
            list.invalidateHeights(keeping: true)
            view.setNeedsFrame()
        }
        let at = find.hits.indices.contains(find.picked) ? find.hits[find.picked] : nil
        if at?.path != coordinator.at?.path || at?.line != coordinator.at?.line {
            coordinator.at = at
            view.setNeedsFrame()
        }
        if find.picked != coordinator.picked {
            coordinator.picked = find.picked
            coordinator.reveal()
        }
    }

    /// The pane's room, without Auto Layout asked what the list would fit in (`ClickObserving.sizeThatFits`).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor final class Coordinator {
        /// What the lines were laid out from: another, and they are laid out again.
        struct Key: Equatable {
            let paths: [String], rows: [[EditorFind.Row]], pattern: String?, options: UInt?, font: NSFont, lineHeight: Double, dark: Bool
        }

        enum Item {
            case header(String)
            case rule
            case line(FindCanvasLine)
        }

        var page: EditorPage
        var fold: (String) -> Void = { _ in }
        weak var view: CanvasView?
        weak var list: ListElement?
        var key: Key?
        var folded: Set<String> = []
        /// The line the arrows are at, and its place among the lines found.
        var at: (path: String, line: Int)?
        var picked = 0
        private(set) var items: [Item] = []
        private var files: [(path: String, lines: [FindCanvasLine])] = []
        private var font = NSFont.systemFont(ofSize: 11)
        /// The width before the number, one for every file, as wide as the longest number in them.
        private var gutter: CGFloat = 0
        /// One line of code's height.
        private(set) var lineHeight: CGFloat = 16
        /// A file's name and folder laid out for the room they have.
        private var names: [String: TextLayout] = [:]

        init(_ page: EditorPage) { self.page = page }

        func build(_ find: EditorFind, font: NSFont, theme: EditorTheme, expression: NSRegularExpression?, lineHeight spacing: Double) {
            self.font = font
            names.removeAll(keepingCapacity: true)
            let digits = CGFloat(String(find.files.compactMap(\.rows.last?.line).max() ?? 1).count)
            gutter = 26 + digits * font.maximumAdvancement.width
            lineHeight = TextLayout("0", font: font, lineHeight: spacing).size.height
            let word = NSColor.controlAccentColor.withAlphaComponent(0.4)
            files = find.files.map { file in
                (file.path, file.rows.enumerated().map { index, row in
                    let found = row.hit ? expression?.matches(in: row.text, range: NSRange(location: 0, length: row.text.utf16.count)).map(\.range) ?? [] : []
                    let marks = file.marks.indices.contains(index) ? file.marks[index] : []
                    return FindCanvasLine(path: file.path, row: row, font: font, spacing: spacing,
                                          text: FileDiff.drawn(row.text, marks, theme: theme, font: font, words: found, word: word))
                })
            }
        }

        /// The rows, each file's header and, unless it is folded, its lines with a rule over a run that does not follow.
        func arrange() {
            items = files.flatMap { file -> [Item] in
                guard !folded.contains(file.path) else { return [.header(file.path)] }
                return [.header(file.path)] + file.lines.flatMap { $0.row.begins ? [Item.rule, .line($0)] : [.line($0)] }
            }
        }

        /// The room a line's text has; none before the list has a width, and nothing wraps then.
        private var room: CGFloat? {
            let width = (list?.frame.width ?? 0) - gutter - 24
            return width > 0 ? width : nil
        }

        private func item(_ index: Int) -> Item? { items.indices.contains(index) ? items[index] : nil }

        /// The line found at row `index`, if it is one.
        func hit(_ index: Int) -> FindCanvasLine? {
            guard case .line(let line)? = item(index), line.row.hit else { return nil }
            return line
        }

        private func isPicked(_ line: FindCanvasLine) -> Bool { line.row.hit && line.path == at?.path && line.row.line == at?.line }

        func height(_ index: Int) -> CGFloat {
            switch item(index) {
            case .header?: EditorFindCanvas.headerHeight
            case .rule?: EditorFindCanvas.ruleHeight
            case .line(let line)?: max(lineHeight, line.layout(room).size.height)
            case nil: 0
            }
        }

        /// The line the arrows are at, in the middle of the list, as `ScrollViewReader.scrollTo` put it.
        func reveal() {
            guard at != nil, let list,
                  let row = items.firstIndex(where: { if case .line(let line) = $0 { isPicked(line) } else { false } }) else { return }
            list.scroll(toCenter: row)
        }

        func click(_ index: Int) {
            guard let line = hit(index) else { return }
            page.openFound(line.path, line: line.row.line)
        }

        func label(_ index: Int) -> String? {
            switch item(index) {
            case .header(let path)?: path
            case .line(let line)?: "\(line.row.line): \(line.row.text)"
            default: nil
            }
        }

        // MARK: A file's header

        /// Its card, and in it the fold at the left and Open File at the right.
        private func parts(_ rect: CGRect) -> (card: CGRect, fold: CGRect, open: CGRect) {
            let card = CGRect(x: rect.minX + 4, y: rect.minY + 6, width: rect.width - 8, height: 30)
            return (card, CanvasControls.iconRect(x: card.minX + 6, midY: card.midY, width: 14, height: card.height),
                    CanvasControls.pillRect(.title("Open File"), font: EditorFindCanvas.pillFont, height: EditorFindCanvas.pillHeight,
                                            trailing: card.maxX - 6, midY: card.midY))
        }

        func regions(_ index: Int, _ rect: CGRect) -> [RowRegion] {
            guard case .header(let path)? = item(index) else { return [] }
            let parts = parts(rect)
            return [
                RowRegion(id: "fold", rect: parts.fold, accessibilityLabel: folded.contains(path) ? "Show" : "Hide",
                          press: { [weak self] _ in self?.fold(path) }),
                RowRegion(id: "open", rect: parts.open, accessibilityLabel: "Open File", press: { [weak self] _ in
                    guard let self else { return }
                    page.open(page.root + "/" + path, keep: true)
                }),
            ]
        }

        private func laid(_ key: String, _ text: String, _ color: NSColor, width: CGFloat, truncation: Truncation) -> TextLayout {
            let key = "\(key)\u{0}\(text)\u{0}\(Int(width.rounded()))"
            if let have = names[key] { return have }
            if names.count > 2000 { names.removeAll(keepingCapacity: true) }
            let made = TextLayout(text, font: font, color: color, width: max(width, 1), truncation: truncation)
            names[key] = made
            return made
        }

        private func paintHeader(_ path: String, _ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            let (card, fold, open) = parts(rect)
            scene.shape(card, radius: 8, fill: paint.color(.quaternarySystemFill))
            // SwiftUI's `.secondary` chevron on the glass (`CanvasInk`, ink-measured.md); the name and folder were plain views (`codeInk`).
            CanvasControls.icon(CanvasControls.chevron(folded: folded.contains(path)), size: 8, weight: .semibold,
                                ink: CanvasInk.swiftUI(.secondary, paint), in: fold,
                                state: ControlState(hovered: state.hoveredRegion == "fold", pressed: state.pressedRegion == "fold"), &scene, paint)
            CanvasControls.pill(.title("Open File"), font: EditorFindCanvas.pillFont, in: open,
                                state: ControlState(hovered: state.hoveredRegion == "open", pressed: state.pressedRegion == "open"), &scene, paint)
            // The name, then its folder, in what the pill leaves: the HStack's 6 between each, and its Spacer's 4.
            let x = fold.maxX + 6, room = open.minX - 6 - 4 - 6 - x
            guard room > 1 else { return }
            let file = path as NSString, folder = file.deletingLastPathComponent
            let name = laid("name", file.lastPathComponent, .labelColor, width: room, truncation: .middle)
            func top(_ text: TextLayout) -> CGFloat { ((card.minY + (card.height - text.size.height) / 2) * paint.scale).rounded() / paint.scale }
            scene.text(name, at: CGPoint(x: x, y: top(name)), cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                       opacity: EditorFindCanvas.codeInk, smoothed: false)
            let left = room - name.size.width - 6
            guard !folder.isEmpty, left >= 12 else { return }
            let inFolder = laid("folder", folder, .secondaryLabelColor, width: left, truncation: .head)
            scene.text(inFolder, at: CGPoint(x: x + name.size.width + 6, y: top(inFolder)), cache: paint.cache, scale: paint.scale,
                       appearance: paint.appearance, opacity: EditorFindCanvas.greyInk, smoothed: false)
        }

        // MARK: Painting

        func paint(_ index: Int, _ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            switch item(index) {
            case .header(let path)?:
                paintHeader(path, rect, state, &scene, paint)
            case .rule?:
                scene.shape(CGRect(x: rect.minX, y: rect.minY + 6, width: rect.width, height: 1), fill: paint.color(.separatorColor))
            case .line(let line)?:
                if isPicked(line) { scene.shape(rect, fill: paint.color(.controlAccentColor).opacity(0.1)) }
                // Drawn as the terminal draws, without font smoothing, as `CodeText` did.
                let number = line.number
                scene.text(number, at: CGPoint(x: rect.minX + gutter - number.size.width, y: rect.minY), cache: paint.cache, scale: paint.scale,
                           appearance: paint.appearance, opacity: line.row.hit ? EditorFindCanvas.codeInk : EditorFindCanvas.greyInk, smoothed: false)
                scene.text(line.layout(room), at: CGPoint(x: rect.minX + gutter + 12, y: rect.minY), cache: paint.cache, scale: paint.scale,
                           appearance: paint.appearance, opacity: EditorFindCanvas.codeInk, smoothed: false)
            case nil:
                break
            }
        }
    }
}

/// A line of a file as the Find view draws it: its number and its text, laid out on one line once, and at the width it
/// wraps at only when it is longer than that.
@MainActor final class FindCanvasLine {
    let path: String
    let row: EditorFind.Row
    let text: NSAttributedString
    private let font: NSFont, spacing: CGFloat
    private var single: TextLayout?, wrapped: (room: CGFloat, layout: TextLayout)?
    private(set) lazy var number = TextLayout(String(row.line), font: font, color: row.hit ? .labelColor : .secondaryLabelColor, lineHeight: spacing)

    init(path: String, row: EditorFind.Row, font: NSFont, spacing: Double, text: NSAttributedString) {
        (self.path, self.row, self.font, self.spacing, self.text) = (path, row, font, CGFloat(spacing), text)
    }

    /// Its text in `room` points (nil: no width yet, one line).
    func layout(_ room: CGFloat?) -> TextLayout {
        let single = self.single ?? TextLayout(text, truncation: .none, lineHeight: spacing)
        self.single = single
        guard let room, single.size.width > room else { return single }
        if let wrapped, wrapped.room == room { return wrapped.layout }
        let made = TextLayout(text, width: room, truncation: .none, lineHeight: spacing)
        wrapped = (room, made)
        return made
    }
}
