// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// The editor's fields on the canvas (docs/gpu-interface.md): the Find view's top (⇧⌘F: the text to find, Aa, a whole
/// word and a pattern, the arrows through the lines found and their count, back to the file; under it, while nothing is
/// found, what is said instead), and the bar's two: ⌘P's name of a file to open, and a new text's name, asked at ⌘S.
/// The typing is the system's field over the canvas (as `FindStrip`'s); all round it is drawn. The field takes the
/// keys as it appears, and the Find view's at each ⇧⌘F.
struct EditorFieldStrip: NSViewRepresentable {
    enum Kind { case find, search, naming }
    let kind: Kind
    let page: EditorPage
    let shows: Shows

    /// What the strip shows, read in a view's body so that a change of it updates the strip.
    struct Shows: Equatable {
        var text: String
        var font: NSFont
        /// Find: Aa, a whole word, a pattern.
        var ways: [Bool] = []
        var count = ""
        /// Find, with nothing found: what is said in the list's place.
        var note: String?
        var asked = 0
        /// Naming: the words before the field.
        var words = ""
    }

    /// The Find view's top: `EditorFindView`'s field, as tall.
    static let findHeight: CGFloat = 38
    static let ways: [(id: String, label: String, help: String, path: WritableKeyPath<EditorFind, Bool>)] = [
        ("case", "Aa", "Match Case", \.matchesCase), ("word", "wd", "Whole Word", \.wholeWord), ("pattern", ".*", "Pattern (a regular expression)", \.pattern),
    ]

    @MainActor static func find(_ page: EditorPage) -> Self {
        let find = page.finding
        let note = !find.files.isEmpty ? nil
            : find.text.count < EditorFind.least ? "Type what to find in this folder’s files."
            : find.looking ? "Looking…"
            : find.unasked ? "Text is found with git, and this folder is in no repository it can be asked about."
            : "Nothing found."
        return Self(kind: .find, page: page, shows: Shows(text: find.text, font: EditorPalette.font(page.font), ways: [find.matchesCase, find.wholeWord, find.pattern],
                                                          count: find.hits.isEmpty ? (find.looking ? "…" : "0") : "\(find.picked + 1)/\(find.hits.count)",
                                                          note: note, asked: find.asked))
    }

    /// The bar's field: the quick open's, or a new text's name.
    @MainActor static func bar(_ field: BarShows.Field, _ page: EditorPage) -> Self {
        switch field {
        case .search: return Self(kind: .search, page: page, shows: Shows(text: page.search?.text ?? "", font: EditorPalette.font(page.font)))
        case .naming:
            return Self(kind: .naming, page: page, shows: Shows(text: page.naming ?? "", font: NSFont.systemFont(ofSize: 11), // `Theme.body`
                                                                words: "Save as  \((page.root as NSString).lastPathComponent)/"))
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> EditorFieldView {
        let view = EditorFieldView() ?? EditorFieldView(renderer: nil)!
        view.identifier = NSUserInterfaceItemIdentifier(kind == .find ? "editor-find-bar" : kind == .search ? "editor-search-field" : "editor-name-field")
        let coordinator = context.coordinator
        (coordinator.kind, coordinator.page, coordinator.shows) = (kind, page, shows)
        let field = NSTextField(string: shows.text)
        field.cell = FindFieldCell(textCell: shows.text)
        (field.isEditable, field.isSelectable) = (true, true)
        field.placeholderString = kind == .find ? "Find in the folder’s files" : kind == .search ? "Open a file by its name" : "name.txt"
        field.font = shows.font
        (field.isBordered, field.drawsBackground, field.focusRingType) = (false, false, .none)
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = coordinator
        field.cell?.setAccessibilityLabel(kind == .find ? "Find" : kind == .search ? "Open a File" : "Name")
        view.addSubview(field)
        let parts = RegionsElement()
        parts.regions = { [weak coordinator] in coordinator?.regions() ?? [] }
        parts.paint = { [weak coordinator] rect, state, scene, paint in coordinator?.paint(rect, state, &scene, paint) }
        let root = Root(parts: parts, field: field, coordinator: coordinator)
        view.root = root
        view.keyStops = [.view(field)] + (kind == .find ? (Self.ways.map(\.id) + ["before", "next", "close"]).map { .region(CanvasRegionStop(parts, id: $0)) } : [])
        view.tabWraps = false
        view.field = field
        view.caretAtEnd = kind != .find
        view.onCancelAction = { [weak coordinator] in coordinator?.cancel() }
        (coordinator.view, coordinator.field, coordinator.strip.canvas) = (view, field, view)
        coordinator.asked = shows.asked
        return view
    }

    func updateNSView(_ view: EditorFieldView, context: Context) {
        let coordinator = context.coordinator
        coordinator.page = page
        guard shows != coordinator.shows else { return }
        let was = coordinator.shows
        coordinator.shows = shows
        if let field = coordinator.field {
            if field.stringValue != shows.text { // set from elsewhere (typed, it is the same): the cursor after it, as SwiftUI's field has it
                field.stringValue = shows.text
                (field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: (shows.text as NSString).length, length: 0))
            }
            if field.font != shows.font { field.font = shows.font }
        }
        // ⇧⌘F again: the field takes the keys back.
        if shows.asked != was?.asked { view.takeKeys() }
        view.needsLayout = true
        view.setNeedsFrame()
        (view.root as? Root)?.parts.rehover()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: EditorFieldView, context _: Context) -> CGSize? {
        switch kind {
        case .find:
            let height = shows.note == nil ? Self.findHeight : max(proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? Self.findHeight, Self.findHeight)
            return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0, height: height)
        case .search: return CGSize(width: EditorBarCanvas.width(of: .search, page), height: EditorBar.height)
        case .naming: return CGSize(width: EditorBarCanvas.width(of: .naming, page), height: EditorBar.height)
        }
    }

    /// The parts over all of the strip, and the field placed in its slot.
    @MainActor final class Root: Element {
        let parts: RegionsElement
        weak var field: NSTextField?
        weak var coordinator: Coordinator?

        init(parts: RegionsElement, field: NSTextField, coordinator: Coordinator) {
            (self.parts, self.field, self.coordinator) = (parts, field, coordinator)
            super.init(children: [parts])
        }

        override func place(in rect: CGRect) {
            super.place(in: rect)
            guard let field, let slot = coordinator?.layout(rect).field else { return }
            let height = ceil(field.fittingSize.height)
            // The cell sets its text 2 in from its frame; centred, typed-in text is level with SwiftUI's (editor-find.png: a
            // point higher with `FindStrip`'s raise).
            field.frame = CGRect(x: slot.minX - 2, y: (slot.midY - height / 2).rounded(), width: slot.width + 2, height: height)
        }

        /// The field, then the parts; a way that is on is selected.
        override func accessibilityElements(in view: NSView) -> [Any] {
            let elements = parts.accessibilityElements(in: view)
            let on = Set(coordinator?.onLabels() ?? [])
            for case let element as CanvasAccessibilityElement in elements where element.accessibilityLabel().map(on.contains) == true {
                element.setAccessibilitySelected(true)
            }
            // The field's own element (its cell: the field itself is ignored), so the canvas does not list it again.
            return NSAccessibility.unignoredChildren(from: field.map { [$0] } ?? []) + elements
        }
    }

    /// A drawn part: the magnifier, the words before the name, a way the text is read, a button, the count.
    struct Part {
        enum Look { case magnifier, words, way(on: Bool), button, count, note }
        let id: String
        let look: Look
        var symbol = ""
        var text: TextLayout?
        var rect: CGRect
        var tip: String?
        var label: String?
        var run: (@MainActor () -> Void)?
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var kind = Kind.find
        weak var page: EditorPage?
        var shows: Shows?
        weak var view: EditorFieldView?
        weak var field: NSTextField?
        var asked = 0
        let strip = CanvasStrip()
        private var laidNote: (key: String, layout: TextLayout)?

        static let gap: CGFloat = 4

        func onLabels() -> [String] {
            guard kind == .find, let shows else { return [] }
            return zip(EditorFieldStrip.ways, shows.ways).filter(\.1).map(\.0.help)
        }

        /// Where the field and each part are, in `rect` (the strip's bounds), as the SwiftUI views laid them out.
        func layout(_ rect: CGRect) -> (field: CGRect, parts: [Part]) {
            guard let shows else { return (.zero, []) }
            let magnifier = FindStrip.symbolWidth("magnifyingglass")
            switch kind {
            case .search: // HStack(spacing: 4) { its symbol, field } padded 6
                let mid = rect.midY, x = rect.minX + 6, symbol = "doc.text.magnifyingglass"
                let glass = Part(id: "magnifier", look: .magnifier, symbol: symbol, rect: CGRect(x: x, y: mid - 10, width: FindStrip.symbolWidth(symbol), height: 20))
                return (CGRect(x: glass.rect.maxX + Self.gap, y: rect.minY, width: max(rect.maxX - 6 - glass.rect.maxX - Self.gap, 1), height: rect.height), [glass])
            case .naming: // HStack(spacing: 4) { words, field (Theme.fieldWidth) } padded 6
                let laid = strip.text(shows.words, CanvasFonts.chrome, .secondaryLabelColor)
                let words = Part(id: "words", look: .words, text: laid,
                                 rect: CGRect(x: rect.minX + 6, y: CanvasStrip.top(laid, in: rect), width: strip.advance(of: laid), height: laid.size.height),
                                 label: shows.words.replacingOccurrences(of: "  ", with: " "))
                return (CGRect(x: words.rect.maxX + Self.gap, y: rect.minY, width: Theme.fieldWidth, height: rect.height), [words])
            case .find:
                // The field's card: 4 in, 30 tall, its parts 8 in from its ends and 4 apart.
                let card = CGRect(x: rect.minX + 4, y: rect.minY + 4, width: max(rect.width - 8, 0), height: 30)
                let mid = card.midY, button = Theme.paneButton
                var parts = [Part(id: "magnifier", look: .magnifier, symbol: "magnifyingglass",
                                  rect: CGRect(x: card.minX + 8, y: mid - button / 2, width: magnifier, height: button))]
                var trailing: [Part] = []
                for (way, on) in zip(EditorFieldStrip.ways, shows.ways) {
                    trailing.append(Part(id: way.id, look: .way(on: on), symbol: way.label, rect: CGRect(x: 0, y: mid - button / 2, width: 22, height: button),
                                         tip: way.help, label: way.help) { [weak self] in
                        guard let page = self?.page else { return }
                        page.finding[keyPath: way.path].toggle()
                        page.find()
                    })
                }
                trailing.append(Part(id: "before", look: .button, symbol: "chevron.left", rect: CGRect(x: 0, y: mid - button / 2, width: button, height: button),
                                     tip: "Before (⇧Return)", label: "Line Found Before") { [weak self] in self?.page?.stepFind(-1) })
                trailing.append(Part(id: "next", look: .button, symbol: "chevron.right", rect: CGRect(x: 0, y: mid - button / 2, width: button, height: button),
                                     tip: "Next (Return)", label: "Next Line Found") { [weak self] in self?.page?.stepFind(1) })
                let count = strip.text(shows.count, CanvasFonts.chromeDigits, .secondaryLabelColor)
                trailing.append(Part(id: "count", look: .count, text: count,
                                     rect: CGRect(x: 0, y: CanvasStrip.top(count, in: card, font: CanvasFonts.chromeDigits), width: strip.advance(of: count) + 8,
                                                  height: count.size.height), label: shows.count))
                trailing.append(Part(id: "close", look: .button, symbol: "xmark", rect: CGRect(x: 0, y: mid - button / 2, width: button, height: button),
                                     tip: "Back to the File (Escape)", label: "Back to the File") { [weak self] in self?.page?.endFind() })
                var x = card.maxX - 8
                for index in trailing.indices.reversed() {
                    x -= trailing[index].rect.width
                    trailing[index].rect.origin.x = x
                    x -= Self.gap
                }
                let fieldX = parts[0].rect.maxX + Self.gap
                let field = CGRect(x: fieldX, y: card.minY, width: max(x - fieldX, 1), height: card.height)
                parts += trailing
                if let note = shows.note {
                    let width = max(rect.width - 52, 1), key = "\(note)\u{0}\(Int(width))"
                    let laid = laidNote?.key == key ? laidNote!.layout
                        : TextLayout(note, font: CanvasFonts.chromeRegular, color: .secondaryLabelColor, width: width, maxLines: 0, truncation: .none)
                    laidNote = (key, laid)
                    parts.append(Part(id: "note", look: .note, text: laid,
                                      rect: CGRect(x: rect.minX + 26, y: rect.minY + EditorFieldStrip.findHeight + 4 + 8, width: laid.size.width, height: laid.size.height),
                                      label: note))
                }
                return (field, parts)
            }
        }

        private var bounds: CGRect { view?.bounds ?? .zero }

        func regions() -> [RowRegion] {
            layout(bounds).parts.compactMap { part in
                switch part.look {
                case .magnifier: return nil
                case .words, .count, .note: return RowRegion(id: part.id, rect: part.rect, accessibilityLabel: part.label, accessibilityRole: .staticText)
                case .way, .button:
                    let run = part.run
                    return RowRegion(id: part.id, rect: part.rect, toolTip: part.tip, accessibilityLabel: part.label, press: { _ in run?() }, keyFocus: true)
                }
            }
        }

        func paint(_ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            let laid = layout(rect)
            if kind == .find { // `.fill.quaternary`, as the Find list's file cards
                scene.shape(CGRect(x: rect.minX + 4, y: rect.minY + 4, width: max(rect.width - 8, 0), height: 30), radius: 8, fill: paint.color(.quaternarySystemFill))
            }
            let secondary = CanvasInk.swiftUI(.secondary, paint)
            strip.paint {
                for part in laid.parts {
                    let pressed = state.pressedRegion == part.id
                    switch part.look {
                    case .magnifier:
                        scene.symbol(part.symbol, center: CGPoint(x: part.rect.midX, y: part.rect.midY), size: CanvasFonts.chrome.pointSize, weight: .medium,
                                     color: paint.color(.secondaryLabelColor).opacity(secondary), cache: paint.cache, scale: paint.scale, monochrome: true)
                    case .words, .note:
                        if let text = part.text {
                            scene.text(text, at: part.rect.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance, opacity: secondary)
                        }
                    case .count:
                        if let text = part.text {
                            scene.text(text, at: CGPoint(x: part.rect.minX + 4, y: part.rect.minY), cache: paint.cache, scale: paint.scale,
                                       appearance: paint.appearance, opacity: secondary)
                        }
                    case .button:
                        CanvasStrip.paneButton(part.symbol, in: part.rect, hover: strip.glide("hover." + part.id, to: state.hoveredRegion == part.id ? 1 : 0),
                                               press: strip.glide("press." + part.id, to: pressed ? 1 : 0), enabled: true, &scene, paint)
                    case .way(let on):
                        // A plain button: the label in the tint on a faint tint while on, secondary otherwise, fainter pressed.
                        if on { scene.shape(part.rect, radius: 5, fill: paint.color(.controlAccentColor).opacity(0.15)) }
                        let text = strip.text(part.symbol, CanvasFonts.chromeStrong, on ? .controlAccentColor : .secondaryLabelColor)
                        let opacity = (pressed ? CanvasControls.iconPressedOpacity : 1) * CanvasInk.swiftUI(on ? .colored : .secondary, paint)
                        scene.text(text, at: CGPoint(x: ((part.rect.midX - strip.advance(of: text) / 2) * paint.scale).rounded() / paint.scale, y: CanvasStrip.top(text, in: part.rect, font: CanvasFonts.chromeStrong)),
                                   cache: paint.cache, scale: paint.scale, appearance: paint.appearance, opacity: opacity)
                    }
                }
            }
        }

        // MARK: Keys

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField, field === self.field, let page else { return }
            switch kind {
            case .find: page.find(field.stringValue)
            case .search: page.look(for: field.stringValue)
            case .naming: page.naming = field.stringValue
            }
        }

        /// Return: the next line found (⇧ the one before, ⌘ opens its file), the file picked, or the name saved; Escape
        /// puts the field away; the arrows pick among the quick open's files. (A field editor takes Escape for
        /// completion before the responder chain would bring it to the canvas.)
        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            let event = NSApp.currentEvent
            let flags = event?.type == .keyDown ? event!.modifierFlags : NSEvent.modifierFlags
            let returnKey = event?.type == .keyDown && (event?.keyCode == 36 || event?.keyCode == 76)
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): submit(flags)
            case Selector(("noop:")) where returnKey: submit(flags) // ⌘Return, where no binding has it
            case #selector(NSResponder.cancelOperation(_:)): cancel()
            case #selector(NSResponder.moveDown(_:)) where kind == .search: return pick(1)
            case #selector(NSResponder.moveUp(_:)) where kind == .search: return pick(-1)
            default: return false
            }
            return true
        }

        func submit(_ flags: NSEvent.ModifierFlags) {
            guard let page else { return }
            switch kind {
            case .find: if flags.contains(.command) { page.openFound() } else { page.stepFind(flags.contains(.shift) ? -1 : 1) }
            case .search: page.choose()
            case .naming: Task { await page.saveNew(as: page.naming ?? "") }
            }
        }

        func cancel() {
            guard let page else { return }
            switch kind {
            case .find: page.endFind()
            case .search: page.endSearch()
            case .naming:
                page.naming = nil
                page.focus()
            }
        }

        private func pick(_ step: Int) -> Bool {
            guard let page, let search = page.search, !search.files.isEmpty else { return false }
            page.search?.picked = (search.picked + step + search.files.count) % search.files.count
            return true
        }
    }
}

/// The fields' canvas: its field takes the keys as it appears, and when asked to again.
final class EditorFieldView: CanvasView {
    weak var field: NSTextField?
    /// Taking the keys puts the cursor after the text, as the bar's SwiftUI fields did; the Find view's selects it all.
    var caretAtEnd = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { takeKeys() }
    }

    /// Leaving with the keys in its field, it gives them to the window first: left to AppKit, the field editor's going
    /// passed them on along the key views, and SwiftUI then gave them to the sidebar's search, where they stayed even
    /// when a comment's field asked for them.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { giveUpKeys() }
        super.viewWillMove(toWindow: newWindow)
    }

    /// Hidden (its tab out of sight), the same.
    override func viewDidHide() {
        giveUpKeys()
        super.viewDidHide()
    }

    private func giveUpKeys() {
        guard let window, let field, let editor = field.currentEditor(), window.firstResponder === editor else { return }
        window.makeFirstResponder(nil)
    }

    func takeKeys() {
        DispatchQueue.main.async { [weak self] in
            // Not from a pane out of sight: an unseen tab's strip never takes the keys from the one the user is in.
            guard let self, let field, let window = self.window, field.currentEditor() == nil, !isHiddenOrHasHiddenAncestor else { return }
            window.makeFirstResponder(field)
            if caretAtEnd, let editor = field.currentEditor() {
                editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
            }
        }
    }
}
