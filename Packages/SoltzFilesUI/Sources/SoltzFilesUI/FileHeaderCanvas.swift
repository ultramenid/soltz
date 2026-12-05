// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// A part of a header the app draws on the package's canvas: the pane's own buttons.
@MainActor
public protocol FilesHeaderPart: AnyObject {
    /// How wide it is in a row `rowWidth` wide.
    func width(rowWidth: CGFloat) -> CGFloat
    func regions(in rect: CGRect, rowWidth: CGFloat, canvas: CanvasView) -> [RowRegion]
    func paint(in rect: CGRect, rowWidth: CGFloat, state: RowState, scene: inout SoltzCanvas.Scene, paint: PaintContext, canvas: CanvasView?)
}

/// How strong text and symbols are drawn on the glass to read as SwiftUI's did there, by their style: the app's
/// measured factors (`CanvasInk`), which this package cannot see.
public enum FilesHeaderInk: Sendable {
    case primary, secondary, primarySymbol
}

/// What the app gives a Files pane's header on the canvas in place of its SwiftUI `source` and `accessory`: the title
/// (the pane's handle), the pane's buttons, its fonts, and the look of its circle button.
public struct FilesHeaderParts {
    public var title: String
    public var symbol: String
    public var help: String?
    /// The pane dragged by its title, from `point` in `view`.
    public var drag: (@MainActor (_ point: CGPoint, _ view: NSView) -> CanvasDrag?)?
    public var trailing: (any FilesHeaderPart)?
    /// What the trailing part shows, so that a change of it is drawn.
    public var trailingKey: String
    /// The title's, the path's, and the path buttons' fonts: `style.title`-like, `style.row` and `style.detail`.
    public var titleFont: NSFont
    public var rowFont: NSFont
    public var detailFont: NSFont
    /// "⋯": a circle button in the app's look, hovered and pressed as said.
    public var paintCircle: @MainActor (_ rect: CGRect, _ symbol: String, _ hovered: Bool, _ pressed: Bool,
                                        _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) -> Void
    /// The strength each style is drawn at (multiplying its colour's own opacity).
    public var ink: @MainActor (_ style: FilesHeaderInk, _ paint: PaintContext) -> Float

    public init(title: String, symbol: String, help: String?, drag: (@MainActor (CGPoint, NSView) -> CanvasDrag?)?,
                trailing: (any FilesHeaderPart)?, trailingKey: String, titleFont: NSFont, rowFont: NSFont, detailFont: NSFont,
                paintCircle: @escaping @MainActor (CGRect, String, Bool, Bool, inout SoltzCanvas.Scene, PaintContext) -> Void,
                ink: @escaping @MainActor (FilesHeaderInk, PaintContext) -> Float = { style, paint in
                    style == .primary ? paint.onGlassPrimary : paint.onGlass(symbol: style == .primarySymbol)
                }) {
        (self.title, self.symbol, self.help, self.drag, self.trailing, self.trailingKey) = (title, symbol, help, drag, trailing, trailingKey)
        (self.titleFont, self.rowFont, self.detailFont, self.paintCircle, self.ink) = (titleFont, rowFont, detailFont, paintCircle, ink)
    }
}

private struct FilesHeaderPartsKey: EnvironmentKey {
    static var defaultValue: FilesHeaderParts? { nil }
}

extension EnvironmentValues {
    /// The app's parts for a Files pane's header on the canvas; nil keeps the SwiftUI header.
    public var filesHeaderParts: FilesHeaderParts? {
        get { self[FilesHeaderPartsKey.self] }
        set { self[FilesHeaderPartsKey.self] = newValue }
    }
}

/// The canvas header where the app gave its parts, else `fallback` (the SwiftUI header).
struct FileHeaderSwitch<Fallback: View>: View {
    let pane: FilePaneView
    @ViewBuilder let fallback: Fallback
    @Environment(\.filesHeaderParts) private var parts

    var body: some View {
        if let parts { pane.canvasHeader(parts) } else { fallback }
    }
}

/// What the header's row shows, to tell an update that changes it from one that does not.
struct FileHeaderShows: Equatable {
    var title: String
    var symbol: String
    var help: String?
    var trailingKey: String
    var path: String
    var crumbs: [Crumb]
    var back: Bool
    var forward: Bool
    var up: Bool
    var editing: Bool
    var spinner: Bool
}

extension FilePaneView {
    /// The header on the canvas (`header`'s): the app's title, where the pane is (Back, Forward, Enclosing Folder and
    /// the path, its parts opening their folders), "⋯", and the app's buttons, in one canvas; the path while it is typed,
    /// the spinner and the filter stay SwiftUI's, laid where the canvas leaves them room.
    func canvasHeader(_ parts: FilesHeaderParts) -> some View {
        let shows = FileHeaderShows(title: parts.title, symbol: parts.symbol, help: parts.help, trailingKey: parts.trailingKey, path: path,
                                    crumbs: path.isEmpty ? [] : Paths.breadcrumb(path, home: home), back: !history.back.isEmpty,
                                    forward: !history.forward.isEmpty, up: Paths.parent(path) != nil, editing: editingPath, spinner: showSpinner)
        let pane = self
        let actions = FileHeaderRow.Actions(
            back: { pane.goBack() }, forward: { pane.goForward() }, up: { pane.goUp() },
            open: { folder in folder == pane.path ? pane.startEditingPath() : pane.navigate(to: folder) },
            menu: { pane.moreMenuItems() })
        return VStack(spacing: 0) {
            FileHeaderOverlay(shows: shows, parts: parts, actions: actions, style: style) { rect in
                TextField("Path", text: pane.$pathText)
                    .textFieldStyle(.plain)
                    .focused(pane.$pathFocused)
                    .onSubmit { pane.go(to: pane.pathText) }
                    .onExitCommand { pane.editingPath = false }
                    .onChange(of: pane.pathFocused) { was, now in if was && !now { pane.editingPath = false } }
                    .task {
                        try? await Task.sleep(for: .milliseconds(50))
                        pane.pathFocused = true
                    }
                    .frame(width: rect.width, height: rect.height)
            }
            if filtering || !filter.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Filter", text: pane.$filter, prompt: Text("Filter by name"))
                        .textFieldStyle(.plain)
                        .focused(pane.$filterFocused)
                        .onExitCommand { pane.filter = ""; pane.filtering = false }
                        .onChange(of: pane.filterFocused) { was, now in if was && !now && pane.filter.isEmpty { pane.filtering = false } }
                        .task {
                            try? await Task.sleep(for: .milliseconds(50))
                            pane.filterFocused = true
                        }
                        .accessibilityLabel("Filter by name")
                    Button("Clear Filter", systemImage: "xmark.circle.fill") { pane.filter = ""; pane.filtering = false }
                        .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .field(style)
                .font(style.row)
                .controlSize(.small)
                .padding(.leading, Self.rowInset)
                .padding(.trailing, 10)
                .padding(.top, 6)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            Color.clear.frame(height: 4)
        }
        .animation(style.motion, value: filtering || !filter.isEmpty)
    }

    /// "⋯"'s menu, as the SwiftUI header's `Menu` has it: an AppKit menu, the canvas's.
    func moreMenuItems() -> NSMenu {
        let pane = self
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title: String, enabled: Bool = true, on: Bool = false, to menu: NSMenu, _ run: @escaping @MainActor () -> Void) {
            let action = FileMenuAction(run)
            let item = NSMenuItem(title: title, action: #selector(FileMenuAction.run), keyEquivalent: "")
            (item.target, item.representedObject, item.isEnabled, item.state) = (action, action, enabled, on ? .on : .off)
            menu.addItem(item)
        }
        item("Enclosing Folder", enabled: Paths.parent(path) != nil, to: menu) { pane.goUp() }
        item("Home Folder", to: menu) { pane.navigate(to: "") }
        item("Go to Folder…", to: menu) { pane.startEditingPath() }
        let favourites = NSMenu(title: "Favourites")
        favourites.autoenablesItems = false
        for folder in self.favourites { item(folder, to: favourites) { pane.navigate(to: folder) } }
        if !self.favourites.isEmpty { favourites.addItem(.separator()) }
        item(self.favourites.contains(path) ? "Remove This Folder" : "Add This Folder", enabled: !path.isEmpty, to: favourites) {
            pane.favourites = Favourites.toggle(pane.path, for: pane.provider.name)
        }
        let submenu = NSMenuItem(title: "Favourites", action: nil, keyEquivalent: "")
        submenu.submenu = favourites
        menu.addItem(submenu)
        menu.addItem(.separator())
        item("New Folder", enabled: !path.isEmpty, to: menu) { pane.startNew(file: false) }
        item("New File", enabled: !path.isEmpty, to: menu) { pane.startNew(file: true) }
        item("Show Hidden Files", on: showHidden, to: menu) { pane.showHidden.toggle() }
        item(filtering || !filter.isEmpty ? "Clear Filter" : "Filter…", to: menu) { pane.toggleFilter() }
        item("Search Subfolders…", enabled: !path.isEmpty, to: menu) { pane.searching = true }
        menu.addItem(.separator())
        item("Refresh", to: menu) { pane.localReload += 1 }
        item("Copy Path", enabled: !path.isEmpty, to: menu) { pane.copy(pane.path) }
        return menu
    }
}

/// A menu item's action, kept by its item.
final class FileMenuAction: NSObject {
    private let action: @MainActor () -> Void
    init(_ action: @escaping @MainActor () -> Void) { self.action = action }
    @MainActor @objc func run() { action() }
}

/// The row on the canvas, with the path's field and the spinner laid over it where they show.
private struct FileHeaderOverlay<Field: View>: View {
    let shows: FileHeaderShows
    let parts: FilesHeaderParts
    let actions: FileHeaderRow.Actions
    let style: FilesStyle
    @ViewBuilder let field: (CGRect) -> Field
    /// Where the canvas laid the path and the spinner, for what SwiftUI lays over them.
    @ViewState private var places = FileHeaderRow.Places()

    var body: some View {
        FileHeaderRow(shows: shows, parts: parts, actions: actions, style: style) { places = $0 }
            .frame(height: FileHeaderRow.top + style.fieldHeight)
            .overlay(alignment: .topLeading) {
                if shows.editing, places.path.width > 0 {
                    field(places.path).font(style.row).offset(x: places.path.minX, y: places.path.minY).transition(.opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                if shows.spinner, places.spinner.width > 0 {
                    ProgressView().controlSize(.small).frame(width: places.spinner.width, height: places.spinner.height)
                        .offset(x: places.spinner.minX, y: places.spinner.minY).transition(.opacity)
                }
            }
            .animation(style.motion, value: [shows.editing, shows.spinner])
    }
}

/// The header's row: the title, the path's field (its three buttons, a rule, the path's parts, which scroll sideways,
/// the last one at the end), "⋯", and the app's buttons.
struct FileHeaderRow: NSViewRepresentable {
    let shows: FileHeaderShows
    let parts: FilesHeaderParts
    let actions: Actions
    let style: FilesStyle
    let placed: (Places) -> Void

    struct Actions {
        let back: @MainActor () -> Void
        let forward: @MainActor () -> Void
        let up: @MainActor () -> Void
        /// A part of the path: its folder, or, for the folder shown, the path to type.
        let open: @MainActor (String) -> Void
        let menu: @MainActor () -> NSMenu
    }

    struct Places: Equatable {
        var path = CGRect.zero
        var spinner = CGRect.zero
    }

    /// Above the row (`header`'s top padding); the row is the field's height.
    static let top: CGFloat = 10
    static let leading: CGFloat = 16, trailing: CGFloat = 10, spacing: CGFloat = 8
    /// "⋯"'s place in the row (a small glass circle's, measured: 19 by 11), the room it takes clicks in, and the circle
    /// drawn round its dots (the old glass's, measured in files.png: 21 px across at 2×).
    static let more = CGSize(width: 19, height: 11), circle: CGFloat = 20, ring: CGFloat = 10.5
    /// SwiftUI's `Label`: its icon, then this much room, then its title (measured).
    static let labelGap: CGFloat = 8
    static let navButton: CGFloat = 20
    /// The rule after the three buttons: 4 before it, 8 after, 12 tall.
    static let rule = (before: CGFloat(4), after: CGFloat(8), height: CGFloat(12))

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        view.tabWraps = false // Tab past the last button goes on to the window's next view, as past a SwiftUI button
        let coordinator = context.coordinator
        let regions = RegionsElement()
        regions.regions = { [weak coordinator] in coordinator?.regions() ?? [] }
        regions.paint = { [weak coordinator] rect, state, scene, paint in coordinator?.paint(rect, state, &scene, paint) }
        regions.drag = { [weak coordinator, weak view] point in
            guard let coordinator, let view, let laid = coordinator.laid, laid.title.contains(point) else { return nil }
            return coordinator.parts?.drag?(point, view)
        }
        let row = Row(children: [regions])
        row.coordinator = coordinator
        view.root = row
        (coordinator.canvas, coordinator.element) = (view, row)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let coordinator = context.coordinator
        (coordinator.parts, coordinator.actions, coordinator.style, coordinator.placed) = (parts, actions, style, placed)
        guard shows != coordinator.shows else { return }
        if shows.path != coordinator.shows?.path { coordinator.pathChanged() }
        coordinator.shows = shows
        coordinator.laid = nil
        view.setNeedsFrame()
        (view.root as? Row)?.rehover()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: Self.top + style.fieldHeight)
    }

    /// The row: its path's parts scroll sideways under the pointer; the rest is its regions'.
    @MainActor final class Row: Element {
        weak var coordinator: Coordinator?
        private var pointer: CGPoint?

        override func scroll(at point: CGPoint, event: NSEvent) -> Bool {
            guard let coordinator, coordinator.scroll(event, at: point) else { return super.scroll(at: point, event: event) }
            super.hover(at: pointer)
            return true
        }

        override func hover(at point: CGPoint?) {
            pointer = point
            super.hover(at: point)
        }

        func rehover() { if pointer != nil { super.hover(at: pointer) } }

        /// The path's parts are read inside one group, "Folder path", after the three buttons, as the SwiftUI path was.
        override func accessibilityElements(in view: NSView) -> [Any] {
            var elements = super.accessibilityElements(in: view)
            guard let group = coordinator?.pathGroup(in: view) else { return elements }
            let after = elements.firstIndex { ($0 as? NSAccessibilityElement)?.accessibilityLabel() == "Enclosing Folder" }
            elements.insert(group, at: after.map { $0 + 1 } ?? elements.count)
            return elements
        }
    }

    /// Where everything is in the row, for a width.
    struct Laid {
        var width: CGFloat
        /// The window's scale it was laid out at: texts advance by whole pixels of it.
        var scale: CGFloat = 0
        var icon = CGRect.zero
        var title = CGRect.zero
        var titleText: TextLayout?
        var field = CGRect.zero
        var nav: [(id: String, rect: CGRect)] = []
        var rule = CGRect.zero
        /// Where the path's parts show.
        var path = CGRect.zero
        var spinner = CGRect.zero
        var more = CGRect.zero
        var trailing = CGRect.zero
        /// The path's parts along it, from its start.
        var crumbs: [(crumb: Crumb, rect: CGRect, text: TextLayout)] = []
        var slashes: [(rect: CGRect, text: TextLayout)] = []
        var content: CGFloat = 0
    }

    @MainActor final class Coordinator {
        var shows: FileHeaderShows?
        var parts: FilesHeaderParts?
        var actions: Actions?
        var style = FilesStyle()
        var placed: (Places) -> Void = { _ in }
        weak var canvas: CanvasView?
        weak var element: Element?
        var laid: Laid?
        private var texts: [String: TextLayout] = [:]
        private let motion = ScrollMotion(axis: .horizontal)
        /// The path changed: its parts are shown from their end again.
        private var atEnd = true
        private var lastPlaces = Places()

        init() {
            motion.onStep = { [weak self] in self?.canvas?.setNeedsFrame() }
        }

        func pathChanged() {
            atEnd = true
            motion.stop()
        }

        private func text(_ string: String, _ font: NSFont, _ color: NSColor, width: CGFloat? = nil) -> TextLayout {
            let key = "\(string)\u{0}\(font.fontName)\u{0}\(font.pointSize)\u{0}\(color)\u{0}\(width.map { Int(($0 * 4).rounded()) } ?? -1)"
            if let have = texts[key] { return have }
            if texts.count > 400 { texts.removeAll(keepingCapacity: true) }
            let made = TextLayout(string, font: font, color: color, width: width.map { max($0, 1) })
            texts[key] = made
            return made
        }

        private var advances: [String: CGFloat] = [:]

        /// How wide SwiftUI makes a one-line `Text`: its advance rounded up to the pixel (a `TextLayout`'s size is
        /// rounded up to the point, half a point more for each text at 2×).
        private func advance(_ string: String, _ font: NSFont) -> CGFloat {
            let scale = canvas?.window?.backingScaleFactor ?? 2
            let key = "\(string)\u{0}\(font.fontName)\u{0}\(font.pointSize)\u{0}\(scale)"
            if let have = advances[key] { return have }
            if advances.count > 1000 { advances.removeAll(keepingCapacity: true) }
            let made = text(string, font, .labelColor).advance(scale: scale)
            advances[key] = made
            return made
        }

        private static var symbolSizes: [String: CGSize] = [:]

        static func symbolSize(_ name: String, _ font: NSFont, weight: NSFont.Weight) -> CGSize {
            let key = "\(name)\u{0}\(font.pointSize)\u{0}\(weight.rawValue)"
            if let have = symbolSizes[key] { return have }
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: weight))
            let size = image?.size ?? CGSize(width: font.pointSize, height: font.pointSize)
            symbolSizes[key] = size
            symbolAdvances[key] = image?.alignmentRect.width ?? size.width
            symbolLifts[key] = image.map { $0.alignmentRect.midY - $0.size.height / 2 } ?? 0
            return size
        }

        /// How far a symbol takes the next view on in SwiftUI's stacks: its alignment rectangle's width.
        private static var symbolAdvances: [String: CGFloat] = [:], symbolLifts: [String: CGFloat] = [:]
        static func symbolAdvance(_ name: String, _ font: NSFont, weight: NSFont.Weight) -> CGFloat {
            let size = symbolSize(name, font, weight: weight)
            return symbolAdvances["\(name)\u{0}\(font.pointSize)\u{0}\(weight.rawValue)"] ?? size.width
        }

        /// How much higher SwiftUI puts a `Text`'s baseline than `TextLayout`, which rounds the ascent up to the point.
        static func raise(_ font: NSFont) -> CGFloat { font.ascender.rounded(.up) - font.ascender }

        private var rect: CGRect { element?.frame ?? .zero }

        /// Lays the row out as `header`'s HStack did: 16 in, 8 apart, 10 from the end (the app's buttons 6 past it).
        func layout() -> Laid? {
            guard let shows, let parts else { return nil }
            let rect = rect
            let scale = canvas?.window?.backingScaleFactor ?? 2
            if let laid, laid.width == rect.width, laid.scale == scale { return laid }
            var made = Laid(width: rect.width, scale: scale)
            let row = CGRect(x: rect.minX, y: rect.minY + FileHeaderRow.top, width: rect.width, height: style.fieldHeight)
            let trailingWidth = parts.trailing?.width(rowWidth: rect.width) ?? 0
            let end = row.maxX - FileHeaderRow.trailing
            // The app's buttons, 6 past the row's end, as its accessory's `padding(.trailing, -6)` puts them.
            made.trailing = CGRect(x: end + 6 - trailingWidth, y: row.minY, width: trailingWidth, height: row.height)
            let accessory = trailingWidth > 0 ? trailingWidth - 6 + FileHeaderRow.spacing : 0
            made.more = CGRect(x: end - accessory - FileHeaderRow.more.width, y: row.midY - FileHeaderRow.more.height / 2,
                               width: FileHeaderRow.more.width, height: FileHeaderRow.more.height)
            // The title, then the field: the title, less flexible, is offered half of what they share.
            let room = made.more.minX - FileHeaderRow.spacing - (row.minX + FileHeaderRow.leading) - FileHeaderRow.spacing
            let icon = Self.symbolSize(shows.symbol, parts.titleFont, weight: .semibold)
            let whole = text(shows.title, parts.titleFont, .labelColor)
            let iconAdvance = Self.symbolAdvance(shows.symbol, parts.titleFont, weight: .semibold)
            let ideal = iconAdvance + FileHeaderRow.labelGap + advance(shows.title, parts.titleFont)
            let titleWidth = min(ideal, max(room / 2, 0))
            let words = titleWidth < ideal ? text(shows.title, parts.titleFont, .labelColor, width: titleWidth - iconAdvance - FileHeaderRow.labelGap) : whole
            let x = row.minX + FileHeaderRow.leading
            // As SwiftUI's `Label`: its icon's alignment rectangle (baseline to cap height) centred, not its picture.
            let lift = Self.symbolLifts["\(shows.symbol)\u{0}\(parts.titleFont.pointSize)\u{0}\(NSFont.Weight.semibold.rawValue)"] ?? 0
            made.icon = CGRect(x: x, y: row.midY - icon.height / 2 + lift, width: icon.width, height: icon.height)
            made.titleText = words
            made.title = CGRect(x: x, y: row.minY, width: titleWidth < ideal ? iconAdvance + FileHeaderRow.labelGap + words.advance : ideal,
                                height: row.height)
            made.field = CGRect(x: x + titleWidth + FileHeaderRow.spacing, y: row.minY,
                                width: max(made.more.minX - FileHeaderRow.spacing - (x + titleWidth + FileHeaderRow.spacing), 0), height: row.height)
            // In the field: 4 in, the three buttons, the rule, the path, the spinner, 8 from its end.
            var navX = made.field.minX + 4
            for id in ["back", "forward", "up"] {
                made.nav.append((id, CGRect(x: navX, y: row.midY - FileHeaderRow.navButton / 2, width: FileHeaderRow.navButton, height: FileHeaderRow.navButton)))
                navX += FileHeaderRow.navButton
            }
            made.rule = CGRect(x: navX + FileHeaderRow.rule.before, y: row.midY - FileHeaderRow.rule.height / 2, width: 1, height: FileHeaderRow.rule.height)
            let pathX = made.rule.maxX + FileHeaderRow.rule.after
            var pathEnd = made.field.maxX - 8
            if shows.spinner {
                made.spinner = CGRect(x: pathEnd - 16, y: row.midY - 8, width: 16, height: 16)
                pathEnd -= 16 + 6
            }
            made.path = CGRect(x: pathX, y: row.minY, width: max(pathEnd - pathX, 0), height: row.height)
            var along: CGFloat = 0
            for (index, crumb) in shows.crumbs.enumerated() {
                if index > 0, shows.crumbs[index - 1].path != "/" {
                    let slash = text("/", parts.rowFont, .secondaryLabelColor)
                    let width = advance("/", parts.rowFont)
                    made.slashes.append((CGRect(x: along, y: 0, width: width, height: slash.size.height), slash))
                    along += width
                }
                let words = text(crumb.name, parts.rowFont, crumb.path == shows.path ? .labelColor : .secondaryLabelColor)
                let width = advance(crumb.name, parts.rowFont)
                made.crumbs.append((crumb, CGRect(x: along, y: 0, width: width, height: words.size.height), words))
                along += width
            }
            made.content = along
            if atEnd { motion.offset = max(along - made.path.width, 0) } // shown from its end, as `defaultScrollAnchor` does
            atEnd = false
            motion.offset = min(max(motion.offset, 0), max(along - made.path.width, 0))
            laid = made
            let places = Places(path: made.path, spinner: made.spinner)
            if places != lastPlaces {
                lastPlaces = places
                let placed = placed
                DispatchQueue.main.async { placed(places) } // not in the middle of SwiftUI's update
            }
            return made
        }

        /// Where a part of the path is on the canvas now.
        private func onCanvas(_ rect: CGRect, _ laid: Laid) -> CGRect {
            CGRect(x: laid.path.minX + rect.minX - motion.offset, y: laid.path.midY - rect.height / 2 - Self.raise(parts?.rowFont ?? .systemFont(ofSize: 10)),
                   width: rect.width, height: rect.height)
        }

        func scroll(_ event: NSEvent, at point: CGPoint) -> Bool {
            guard let laid = layout(), laid.path.contains(point), shows?.editing == false else { return false }
            let taken = motion.scroll(event, maxOffset: max(laid.content - laid.path.width, 0), length: laid.path.width, line: 24, canvas: canvas)
            if taken { canvas?.setNeedsFrame() }
            return taken
        }

        func regions() -> [RowRegion] {
            guard let shows, let parts, let actions, let canvas, let laid = layout() else { return [] }
            var regions = [RowRegion(id: "title", rect: laid.title, toolTip: shows.help, accessibilityLabel: shows.title, accessibilityRole: .staticText)]
            let nav: [(String, String, String, Bool, @MainActor () -> Void)] = [("Back", "⌘[", "back", shows.back, actions.back),
                                                                                ("Forward", "⌘]", "forward", shows.forward, actions.forward),
                                                                                ("Enclosing Folder", "⌘↑", "up", shows.up, actions.up)]
            for ((title, keys, id, enabled, run), place) in zip(nav, laid.nav) {
                regions.append(RowRegion(id: id, rect: place.rect, toolTip: "\(title) (\(keys))", accessibilityLabel: title,
                                         press: { _ in run() }, enabled: enabled, keyFocus: enabled))
            }
            if !shows.editing {
                for (crumb, rect, _) in laid.crumbs {
                    let frame = onCanvas(rect, laid).intersection(laid.path)
                    guard !frame.isEmpty else { continue }
                    let open = actions.open, folder = crumb.path
                    regions.append(RowRegion(id: "crumb." + crumb.path, rect: CGRect(x: frame.minX, y: laid.path.minY, width: frame.width, height: laid.path.height),
                                             toolTip: crumb.path == shows.path ? "Edit Path (⇧⌘G)" : crumb.path,
                                             press: { _ in open(folder) }, keyFocus: true)) // read inside the path's group (`pathGroup`)
                }
            }
            let menu = actions.menu, more = laid.more
            regions.append(RowRegion(id: "more", rect: more.insetBy(dx: 0, dy: (more.height - FileHeaderRow.circle) / 2),
                                     toolTip: "Enclosing Folder ⌘↑, Go to Folder ⇧⌘G, Hidden Files ⇧⌘., Filter ⌘F, Quick Look Space",
                                     accessibilityLabel: "More", accessibilityRole: .menuButton, press: { [weak canvas] _ in
                guard let canvas else { return }
                menu().popUp(positioning: nil, at: CGPoint(x: more.minX, y: more.midY + FileHeaderRow.circle / 2 + 2), in: canvas)
            }, menu: { menu() }, pressesOnMouseDown: true, keyFocus: true, focusRadius: FileHeaderRow.circle / 2))
            if let trailing = parts.trailing { regions += trailing.regions(in: laid.trailing, rowWidth: laid.width, canvas: canvas) }
            return regions
        }

        /// "Folder path": the path's parts in sight, each a button opening its folder (the folder shown: its path to type).
        func pathGroup(in view: NSView) -> CanvasAccessibilityElement? {
            guard let shows, let actions, !shows.editing, let laid = layout(), !laid.path.isEmpty else { return nil }
            let frame = CanvasAccessibilityElement.inParent(laid.path, of: view)
            let group = CanvasAccessibilityElement(view: view, frame: frame, role: .group, label: "Folder path", press: nil)
            let open = actions.open
            group.setAccessibilityChildren(laid.crumbs.compactMap { crumb, rect, _ -> Any? in
                let shown = onCanvas(rect, laid).intersection(laid.path)
                guard !shown.isEmpty else { return nil }
                let folder = crumb.path
                let part = CanvasAccessibilityElement(view: view, parent: group,
                                                      frame: CanvasAccessibilityElement.inParent(shown, of: view).offsetBy(dx: -frame.minX, dy: -frame.minY),
                                                      role: .button, label: crumb.name, press: { open(folder) })
                part.setAccessibilityHelp(crumb.path == shows.path ? "Edit Path (⇧⌘G)" : crumb.path)
                return part
            })
            return group
        }

        func paint(_ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard let shows, let parts, let laid = layout() else { return }
            scene.pushClip(rect)
            // The title: the app's `Label`, its icon and words in the label's colour.
            scene.symbol(shows.symbol, center: CGPoint(x: laid.icon.midX, y: laid.icon.midY), size: parts.titleFont.pointSize, weight: .semibold,
                         color: paint.color(.labelColor).opacity(parts.ink(.primarySymbol, paint)), cache: paint.cache, scale: paint.scale, monochrome: true)
            if let words = laid.titleText {
                let wordsX = laid.icon.minX + Self.symbolAdvance(shows.symbol, parts.titleFont, weight: .semibold) + FileHeaderRow.labelGap
                scene.text(words, at: CGPoint(x: wordsX, y: laid.title.midY - words.size.height / 2 - Self.raise(parts.titleFont)), cache: paint.cache,
                           scale: paint.scale, appearance: paint.appearance, opacity: parts.ink(.primary, paint))
            }
            // The field: the quiet fill of a search field.
            scene.shape(laid.field, radius: style.fieldRadius, fill: paint.color(.quaternarySystemFill))
            let enabled = ["back": shows.back, "forward": shows.forward, "up": shows.up]
            for (id, place) in laid.nav {
                let symbol = id == "back" ? "chevron.left" : id == "forward" ? "chevron.right" : "chevron.up"
                let on = enabled[id] ?? false
                // Off, as SwiftUI dims a plain button it disables (measured in files.png with the symbols' true shapes: 0.5).
                let ink: Float = on ? (state.pressedRegion == id ? 0.6 : 1) : 0.5
                scene.symbol(symbol, center: CGPoint(x: place.midX, y: place.midY), size: parts.detailFont.pointSize, weight: .semibold,
                             color: paint.color(.secondaryLabelColor).opacity(ink * parts.ink(.secondary, paint)), cache: paint.cache, scale: paint.scale, monochrome: true)
            }
            scene.shape(laid.rule, fill: paint.color(.separatorColor))
            if !shows.editing {
                scene.pushClip(laid.path)
                for (rect, slash) in laid.slashes {
                    let at = onCanvas(rect, laid)
                    scene.text(slash, at: at.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance, opacity: parts.ink(.secondary, paint))
                }
                for (crumb, rect, words) in laid.crumbs {
                    let at = onCanvas(rect, laid), current = crumb.path == shows.path
                    let pressed: Float = state.pressedRegion == "crumb." + crumb.path ? 0.6 : 1
                    scene.text(words, at: at.origin, cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                               opacity: pressed * parts.ink(current ? .primary : .secondary, paint))
                }
                scene.popClip()
            }
            parts.paintCircle(CGRect(x: laid.more.midX - FileHeaderRow.ring / 2, y: laid.more.midY - FileHeaderRow.ring / 2,
                                     width: FileHeaderRow.ring, height: FileHeaderRow.ring),
                              "ellipsis", state.hoveredRegion == "more", state.pressedRegion == "more", &scene, paint)
            parts.trailing?.paint(in: laid.trailing, rowWidth: laid.width, state: state, scene: &scene, paint: paint, canvas: canvas)
            scene.popClip()
        }
    }
}
