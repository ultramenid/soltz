// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// The editor's own buttons along its bottom (`EditorBar`) on the canvas, as Zed's status bar has them: the files and
/// git's changes at the left, what the file shown is and how it shows at the right. A field the bar asks in (a file's
/// name to open, a new text's name) is a canvas of its own (`EditorFieldStrip`), laid over the room this one leaves for it.
struct EditorBarCanvas: View {
    let page: EditorPage

    var body: some View {
        let file = page.showsFile ? page.current.flatMap { page.open[$0] } : nil
        let field: BarShows.Field? = page.naming != nil ? .naming : page.search != nil ? .search : nil
        let shows = BarShows(showsTree: page.showsTree, field: field, fieldWidth: field.map { Self.width(of: $0, page) } ?? 0, showsFind: page.showsFind,
                             changed: page.changes?.count, added: page.lines.added, removed: page.lines.removed, branch: page.branch,
                             showsChanges: page.showsChanges, problem: page.current == nil ? nil : page.problem,
                             language: file.map { $0.language.id == .plainText ? "Plain Text" : $0.language.name },
                             markdown: file?.isMarkdown == true, previewed: file?.previewed == true, wraps: page.wrapsNow)
        BarCanvas(shows: shows, page: page)
            .frame(height: EditorBar.height)
            .overlay(alignment: .leading) {
                if let field {
                    HStack(spacing: 2) {
                        Color.clear.frame(width: Theme.paneButton, height: Theme.paneButton)
                        EditorFieldStrip.bar(field, page)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                }
            }
    }

    /// A field's width, as `EditorFieldStrip` lays it out: the quick open's is fixed; the name's is its words, its
    /// field and their room.
    @MainActor static func width(of field: BarShows.Field, _ page: EditorPage) -> CGFloat {
        switch field {
        case .search: return EditorSearchResults.width - 34
        case .naming:
            let words = TextLayout("Save as  \((page.root as NSString).lastPathComponent)/", font: CanvasFonts.chrome).size.width
            return words + 4 + Theme.fieldWidth + 12
        }
    }
}

/// What the bar shows, read in `EditorBarCanvas`'s body so that a change of it updates the bar.
struct BarShows: Equatable {
    enum Field: Hashable { case naming, search }
    var showsTree: Bool
    var field: Field?
    var fieldWidth: CGFloat
    var showsFind: Bool
    /// Files changed; nil in no repository.
    var changed: Int?
    var added: Int
    var removed: Int
    var branch: String?
    var showsChanges: Bool
    var problem: String?
    /// The file shown's language; nil with none shown.
    var language: String?
    var markdown: Bool
    var previewed: Bool
    var wraps: Bool
}

struct BarCanvas: NSViewRepresentable {
    let shows: BarShows
    let page: EditorPage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        view.tabWraps = false // Tab past the last button goes on to the window's next view, as past a SwiftUI button
        let coordinator = context.coordinator
        let element = RegionsElement()
        element.regions = { [weak coordinator] in coordinator?.regions() ?? [] }
        element.paint = { [weak coordinator] rect, state, scene, paint in coordinator?.paint(rect, state, &scene, paint) }
        let root = AccessibilityTuning(children: [element])
        root.tune = { [weak coordinator] spoken in // a button lit while what it turns on is on
            guard let coordinator, let label = spoken.accessibilityLabel() else { return }
            if coordinator.items.contains(where: { $0.on && $0.help == label }) { spoken.setAccessibilitySelected(true) }
        }
        view.root = root
        (coordinator.strip.canvas, coordinator.element) = (view, element)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let coordinator = context.coordinator
        coordinator.page = page
        guard shows != coordinator.shows else { return }
        coordinator.shows = shows
        coordinator.laidWidth = -1
        #if SOLTZ_HARNESS
        BarCanvas.Coordinator.live.setObject(coordinator, forKey: ObjectIdentifier(page).debugDescription as NSString)
        #endif
        view.setNeedsFrame()
        (view.root as? AccessibilityTuning)?.rehover()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: EditorBar.height)
    }

    /// One thing along the bar, in its order: a pane's symbol button, a bar button (a symbol, maybe words, maybe the
    /// lines changed), a text, the field's room, or the spacer.
    struct Item {
        enum Kind { case pane, bar, text, field, spacer }
        let id: String
        let kind: Kind
        var symbol: String?
        var text: String?
        var truncation = Truncation.tail
        var count = false
        var on = false
        /// Its tooltip; a bar button's is what VoiceOver says too.
        var help: String?
        /// What VoiceOver says, where it is not the help.
        var label: String?
        /// Room before and after a text.
        var pad: (leading: CGFloat, trailing: CGFloat) = (0, 0)
        var width: CGFloat = 0
        var run: (@MainActor () -> Void)?
        var rect = CGRect.zero
        var textRect = CGRect.zero
        var laid: TextLayout?
        /// Its text's width in the row: SwiftUI's (`CanvasStrip.advance`), or the cut text's.
        var textWidth: CGFloat?
    }

    @MainActor final class Coordinator {
        #if SOLTZ_HARNESS
        /// Every bar on screen, by its page, for the smoke check.
        static let live = NSMapTable<NSString, Coordinator>.strongToWeakObjects()
        #endif
        var shows: BarShows?
        weak var page: EditorPage?
        let strip = CanvasStrip()
        weak var element: RegionsElement?
        var laidWidth: CGFloat = -1
        /// The window's scale the bar was laid out at: its texts advance by whole pixels.
        private var laidScale: CGFloat = 0
        private(set) var items: [Item] = []

        static let gap: CGFloat = 2, inset: CGFloat = 6, symbolGap: CGFloat = 4, countGap: CGFloat = 3

        /// How far a bar button's symbol takes its words on, as SwiftUI's HStack does (its alignment rectangle).
        static func symbolWidth(_ name: String) -> CGFloat {
            HeaderCanvas.Coordinator.symbolAdvance(name, size: CanvasFonts.chrome.pointSize, weight: .medium)
        }

        /// The lines changed (`LineCount`): put in and taken out in git's colours, or the files' count.
        /// Laid out once for the counts it shows, not each time a frame asks.
        func count(_ shows: BarShows) -> [(text: TextLayout, gap: CGFloat, width: CGFloat)] {
            let key = [shows.added, shows.removed, shows.changed ?? -1, Int((strip.canvas?.window?.backingScaleFactor ?? 2) * 100)]
            if let counted, counted.key == key { return counted.parts }
            let font = CanvasFonts.chromeDigits
            func part(_ string: String, _ color: NSColor, gap: CGFloat) -> (TextLayout, CGFloat, CGFloat) {
                (strip.text(string, font, color), gap, strip.advance(string, font))
            }
            var parts: [(text: TextLayout, gap: CGFloat, width: CGFloat)] = []
            if shows.added + shows.removed == 0 {
                parts = [part("±\(shows.changed ?? 0)", Self.gitColors.modified, gap: 0)]
            } else {
                if shows.added > 0 { parts.append(part("+" + LineCount.short(shows.added), Self.gitColors.added, gap: 0)) }
                if shows.removed > 0 { parts.append(part("−" + LineCount.short(shows.removed), Self.gitColors.deleted, gap: parts.isEmpty ? 0 : Self.countGap)) }
            }
            counted = (key, parts)
            return parts
        }

        private var counted: (key: [Int], parts: [(text: TextLayout, gap: CGFloat, width: CGFloat)])?
        /// Git's colours as AppKit colours, made once (each follows the appearance by itself).
        private static let gitColors = (added: NSColor(GitChange.added.color), deleted: NSColor(GitChange.deleted.color),
                                        modified: NSColor(GitChange.modified.color))

        /// Git's colours on the glass as SwiftUI's `LineCount` draws them (measured in editor.png and editor-light.png: the
        /// plain colours were 1.08–1.11 of its ink in dark and 0.95 in light).
        static func countInk(_ paint: PaintContext) -> Float { paint.isDark ? 0.91 : 1.05 }

        /// The lines changed, as wide as `LineCount`'s HStack.
        func countWidth(_ shows: BarShows) -> CGFloat { count(shows).reduce(0) { $0 + $1.gap + $1.width } }

        func countHelp(_ shows: BarShows) -> String {
            let files = shows.changed ?? 0
            return shows.added + shows.removed > 0
                ? "\(shows.added) lines added and \(shows.removed) removed since the last commit, in \(files) changed files"
                : "\(files) files changed since the last commit"
        }

        /// `EditorBar`'s items as it arranges them.
        private func arrange(_ shows: BarShows) -> [Item] {
            guard let page else { return [] }
            var items = [Item(id: "files", kind: .pane, symbol: "sidebar.left", label: shows.showsTree ? "Hide Files" : "Show Files") { [weak page] in
                page?.showsTree.toggle()
            }]
            if let field = shows.field {
                items.append(Item(id: field == .naming ? "naming" : "search", kind: .field, width: shows.fieldWidth))
            } else {
                items.append(Item(id: "find", kind: .bar, symbol: "magnifyingglass", on: shows.showsFind,
                                  help: shows.showsFind ? "Back to the File" : "Find in Files (⇧⌘F)") { [weak page] in
                    guard let page else { return }
                    if page.showsFind { page.endFind() } else { page.beginFind() }
                })
                items.append(Item(id: "open", kind: .pane, symbol: "doc.text.magnifyingglass", help: "Open a File by Name (⌘P)",
                                  label: "Open a File by Name") { [weak page] in page?.beginSearch() })
                if let changed = shows.changed {
                    items.append(Item(id: "branch", kind: .bar, symbol: "arrow.triangle.branch", text: shows.branch, truncation: .middle,
                                      help: "Switch Branch") { [weak page] in page?.askBranch() })
                    // While the changes show the way back stays, though the last of them is gone.
                    if changed > 0 || shows.showsChanges {
                        items.append(Item(id: "changes", kind: .bar, symbol: "plusminus", count: true, on: shows.showsChanges && !shows.showsFind,
                                          help: shows.showsChanges ? "Back to the File" : "Show Changes") { [weak page] in
                            guard let page else { return }
                            page.showChanges(!page.showsChanges)
                        })
                    }
                }
            }
            if let problem = shows.problem {
                items.append(Item(id: "problem", kind: .text, text: problem, truncation: .middle, label: problem, pad: (6, 0)))
            }
            items.append(Item(id: "spacer", kind: .spacer, width: 4))
            if let language = shows.language {
                items.append(Item(id: "language", kind: .text, text: language, label: language, pad: (6, 6)))
                if shows.markdown {
                    items.append(Item(id: "preview", kind: .bar, symbol: "eye", on: shows.previewed,
                                      help: shows.previewed ? "Edit (⇧⌘V)" : "Preview (⇧⌘V)") { [weak page] in
                        guard let page, let file = page.current.flatMap({ page.open[$0] }) else { return }
                        file.previewed.toggle()
                    })
                }
                items.append(Item(id: "wrap", kind: .bar, symbol: "arrow.turn.down.left", on: shows.wraps,
                                  help: shows.wraps ? "Don’t Wrap Lines (⌥Z)" : "Wrap Lines (⌥Z)") { [weak page] in
                    guard let page else { return }
                    page.wraps = !page.wrapsNow
                })
            }
            return items
        }

        /// The width an item takes, its text `textWidth` wide (nil: as long as it is), and its text's font and colour.
        private func width(_ item: Item, _ shows: BarShows, text textWidth: CGFloat? = nil) -> CGFloat {
            switch item.kind {
            case .pane: return Theme.paneButton
            case .field, .spacer: return item.width
            case .text: return item.pad.leading + (textWidth ?? strip.advance(item.text ?? "", CanvasFonts.chrome)) + item.pad.trailing
            case .bar:
                var width = 2 * Self.inset + Self.symbolWidth(item.symbol ?? "")
                if let text = item.text { width += Self.symbolGap + (textWidth ?? strip.advance(text, CanvasFonts.chrome)) }
                if item.count { width += Self.symbolGap + countWidth(shows) }
                return width
            }
        }

        private func textLayout(_ item: Item, width: CGFloat?) -> TextLayout {
            let color: NSColor = item.kind == .bar ? (item.on ? .controlAccentColor : .labelColor) : .secondaryLabelColor
            return strip.text(item.text ?? "", CanvasFonts.chrome, color, width: width, truncation: item.truncation)
        }

        /// Lays the bar out as its HStack did: 6 points in from each end, 2 between, the texts sharing what is left.
        func layout(_ rect: CGRect) -> [Item] {
            guard let shows else { return [] }
            let scale = strip.canvas?.window?.backingScaleFactor ?? 2
            if laidWidth == rect.width, laidScale == scale { return items }
            var items = arrange(shows)
            let flexible = items.indices.filter { items[$0].text != nil }
            let fixed = items.indices.filter { items[$0].text == nil }.reduce(CGFloat(0)) { $0 + width(items[$1], shows) }
            let room = rect.width - 2 * Self.inset - CGFloat(items.count - 1) * Self.gap - fixed
            let ideals = flexible.map { width(items[$0], shows) }
            let overheads = flexible.map { width(items[$0], shows, text: 0) }
            let widths = CanvasStrip.share(ideals, room: room) { index, offer in
                let item = items[flexible[index]]
                return overheads[index] + strip.advance(of: textLayout(item, width: max(offer - overheads[index], 1)))
            }
            for (index, at) in flexible.enumerated() {
                let textWidth = widths[index] - overheads[index], cut = widths[index] < ideals[index]
                let laid = textLayout(items[at], width: cut ? max(textWidth, 1) : nil)
                items[at].laid = laid
                items[at].textWidth = cut ? strip.advance(of: laid) : ideals[index] - overheads[index]
            }
            // The spacer has what the rest leave.
            let used = items.reduce(CGFloat(0)) { total, item in
                total + (item.textWidth.map { width(item, shows, text: $0) } ?? width(item, shows))
            }
            let spare = max(rect.width - 2 * Self.inset - CGFloat(items.count - 1) * Self.gap - used, 0)
            var x = rect.minX + Self.inset
            for index in items.indices {
                var item = items[index]
                let w = (item.textWidth.map { width(item, shows, text: $0) } ?? width(item, shows)) + (item.kind == .spacer ? spare : 0)
                let height = item.kind == .text ? rect.height : Theme.paneButton
                item.rect = CGRect(x: x, y: rect.midY - height / 2, width: w, height: height)
                if let laid = item.laid {
                    let textX = item.kind == .text ? x + item.pad.leading : x + Self.inset + Self.symbolWidth(item.symbol ?? "") + Self.symbolGap
                    item.textRect = CGRect(x: textX, y: CanvasStrip.top(laid, in: rect), width: item.textWidth ?? laid.size.width, height: laid.size.height)
                }
                items[index] = item
                x += w + Self.gap
            }
            self.items = items
            (laidWidth, laidScale) = (rect.width, scale)
            return items
        }

        private var rect: CGRect { element?.frame ?? .zero }

        func regions() -> [RowRegion] {
            guard let shows else { return [] }
            var regions: [RowRegion] = []
            for item in layout(rect) {
                var press: (@MainActor (NSEvent) -> Void)?
                if let run = item.run { press = { _ in run() } }
                switch item.kind {
                case .pane, .bar:
                    regions.append(RowRegion(id: item.id, rect: item.rect, toolTip: item.help, accessibilityLabel: item.label ?? item.help,
                                             press: press, keyFocus: press != nil))
                    if item.count { // the count's own tooltip; a click on it is the button's
                        let width = countWidth(shows)
                        regions.append(RowRegion(id: "count", rect: CGRect(x: item.rect.maxX - Self.inset - width, y: item.rect.minY, width: width,
                                                                          height: item.rect.height), toolTip: countHelp(shows), press: press))
                    }
                case .text:
                    regions.append(RowRegion(id: item.id, rect: item.textRect, accessibilityLabel: item.label, accessibilityRole: .staticText))
                case .field, .spacer: break
                }
            }
            return regions
        }

        func paint(_ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard let shows else { return }
            scene.shape(CGRect(x: rect.minX + 8, y: rect.minY, width: max(rect.width - 16, 0), height: 1), fill: paint.color(.separatorColor))
            strip.paint {
                for item in layout(rect) {
                    let hovered = state.hoveredRegion == item.id || (item.count && state.hoveredRegion == "count")
                    let pressed = state.pressedRegion == item.id || (item.count && state.pressedRegion == "count")
                    switch item.kind {
                    case .pane:
                        CanvasStrip.paneButton(item.symbol ?? "", in: item.rect, hover: strip.glide("hover." + item.id, to: hovered ? 1 : 0),
                                               press: strip.glide("press." + item.id, to: pressed ? 1 : 0), enabled: true, &scene, paint)
                    case .bar: paintBar(item, shows, hovered: hovered, pressed: pressed, &scene, paint)
                    case .text:
                        if let laid = item.laid {
                            scene.text(laid, at: item.textRect.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                                       opacity: CanvasInk.swiftUI(.secondary, paint))
                        }
                    case .field, .spacer: break
                    }
                }
            }
        }

        /// `BarButton`: lit in the tint while on, a quiet capsule under the pointer, its label faint otherwise.
        private func paintBar(_ item: Item, _ shows: BarShows, hovered: Bool, pressed: Bool, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            let rect = item.rect
            if item.on || hovered {
                scene.shape(rect, radius: rect.height / 2,
                            fill: item.on ? paint.color(.controlAccentColor).opacity(0.15) : paint.color(.tertiarySystemFill))
            }
            let opacity: Float = (item.on || hovered ? 1 : 0.7) * (pressed ? CanvasControls.iconPressedOpacity : 1)
            let color = paint.color(item.on ? .controlAccentColor : .labelColor)
            // Drawn where SwiftUI draws it: its alignment rectangle from the start of its place (the canvas centres a symbol by it).
            scene.symbol(item.symbol ?? "", center: CGPoint(x: rect.minX + Self.inset + Self.symbolWidth(item.symbol ?? "") / 2, y: rect.midY), size: CanvasFonts.chrome.pointSize,
                         weight: .medium, color: color.opacity(opacity * CanvasInk.swiftUI(item.on ? .colored : .primarySymbol, paint)), cache: paint.cache, scale: paint.scale, monochrome: true)
            if let laid = item.laid {
                scene.text(laid, at: item.textRect.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                           opacity: opacity * CanvasInk.swiftUI(item.on ? .colored : .primary, paint))
            }
            if item.count {
                let parts = count(shows)
                var x = rect.maxX - Self.inset - countWidth(shows)
                for part in parts {
                    x += part.gap
                    scene.text(part.text, at: CGPoint(x: x, y: CanvasStrip.top(part.text, in: rect, font: CanvasFonts.chromeDigits)), cache: paint.cache, scale: paint.scale,
                               appearance: paint.appearance, opacity: opacity * Self.countInk(paint))
                    x += part.width
                }
            }
        }
    }
}
