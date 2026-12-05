// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// The editor's open files as tabs over it (`EditorTabs`) on the canvas: a name in italics while its file is only looked
/// at, a dot for edits not saved where the pointer finds the button that closes, the file shown lit; dragged along the
/// strip a tab takes the place of the one whose middle the pointer passed, and the tabs glide to their places.
struct EditorTabsCanvas: View {
    let page: EditorPage

    var body: some View {
        let shows = TabsShows(tabs: page.tabs, passing: page.passing, dirty: Set(page.tabs.filter { page.open[$0]?.dirty == true }),
                              current: page.showsFile ? page.current : nil, columns: page.showsFile ? page.columns : [])
        TabsCanvas(shows: shows, page: page).frame(height: TabsCanvas.height)
    }
}

/// What the tabs show, read in `EditorTabsCanvas`'s body so that a change of it updates the strip.
struct TabsShows: Equatable {
    var tabs: [String]
    var passing: String?
    var dirty: Set<String>
    /// The file shown, if a file is.
    var current: String?
    /// The files in sight beside it.
    var columns: [String]
}

struct TabsCanvas: NSViewRepresentable {
    let shows: TabsShows
    let page: EditorPage

    static let height: CGFloat = 26, tabHeight: CGFloat = 22, inset: CGFloat = 4, gap: CGFloat = 2
    static let padding: CGFloat = 8, spacing: CGFloat = 4, close: CGFloat = 12

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        view.tabWraps = false // Tab past the last button goes on to the window's next view, as past a SwiftUI button
        let coordinator = context.coordinator
        let regions = RegionsElement()
        regions.regions = { [weak coordinator] in coordinator?.regions() ?? [] }
        regions.paint = { [weak coordinator] rect, state, scene, paint in coordinator?.paint(rect, state, &scene, paint) }
        let strip = Strip(children: [regions])
        strip.coordinator = coordinator
        strip.tune = { [weak coordinator] spoken in coordinator?.tune(spoken) }
        view.root = strip
        (coordinator.strip.canvas, coordinator.element) = (view, strip)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let coordinator = context.coordinator
        coordinator.page = page
        guard shows != coordinator.shows else { return }
        coordinator.update(shows)
        #if SOLTZ_HARNESS
        Coordinator.live.setObject(coordinator, forKey: ObjectIdentifier(page).debugDescription as NSString)
        #endif
        view.setNeedsFrame()
        (view.root as? Strip)?.rehover()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: Self.height)
    }

    /// The strip: it scrolls sideways, and a tab is clicked or dragged along it here; its close buttons, "+", tooltips,
    /// menus and VoiceOver are its regions'.
    @MainActor final class Strip: Element {
        weak var coordinator: Coordinator?
        var tune: (CanvasAccessibilityElement) -> Void = { _ in }
        private var pressed: (path: String, at: CGPoint, dragging: Bool)?
        private(set) var pointer: CGPoint?

        /// What is under a pointer standing still changed (the tabs moved, a tab was kept): its hover follows.
        func rehover() { if pointer != nil { super.hover(at: pointer) } }

        override func mouseDown(at point: CGPoint, event: NSEvent) -> Bool {
            guard let path = coordinator?.tab(at: point) else { return super.mouseDown(at: point, event: event) }
            pressed = (path, point, false)
            return true
        }

        override func mouseDragged(at point: CGPoint, event: NSEvent) -> Bool {
            guard let press = pressed else { return super.mouseDragged(at: point, event: event) }
            if !press.dragging, hypot(point.x - press.at.x, point.y - press.at.y) >= 8 { pressed?.dragging = true }
            if pressed?.dragging == true { coordinator?.drag(press.path, to: point) }
            return true
        }

        override func mouseUp(at point: CGPoint, event: NSEvent) -> Bool {
            guard let press = pressed else { return super.mouseUp(at: point, event: event) }
            pressed = nil
            if !press.dragging, coordinator?.tab(at: point) == press.path { coordinator?.click(press.path, event) }
            return true
        }

        override func scroll(at point: CGPoint, event: NSEvent) -> Bool {
            guard frame.contains(point), let coordinator, coordinator.scroll(event) else { return false }
            super.hover(at: pointer) // the tab under a pointer standing still is another now
            return true
        }

        override func hover(at point: CGPoint?) {
            pointer = point
            super.hover(at: point)
        }

        override func accessibilityElements(in view: NSView) -> [Any] {
            let elements = super.accessibilityElements(in: view)
            for case let element as CanvasAccessibilityElement in elements { tune(element) }
            return elements
        }
    }

    /// A tab as it is laid out: where it is along the strip (from the content's start), and its texts.
    struct Tab {
        let path: String
        var frame = CGRect.zero
        var title: TextLayout
        /// Its title's width in the strip: SwiftUI's (`CanvasStrip.advance`).
        var titleWidth: CGFloat
        /// Its title's: in italics while its file is only looked at.
        var font: NSFont
        var detail: TextLayout?
        var label: String
    }

    @MainActor final class Coordinator {
        #if SOLTZ_HARNESS
        /// Every strip on screen, by its page, for the smoke check.
        static let live = NSMapTable<NSString, Coordinator>.strongToWeakObjects()
        #endif
        var shows: TabsShows?
        weak var page: EditorPage?
        let strip = CanvasStrip()
        weak var element: Element?
        private(set) var tabs: [Tab] = []
        /// The "+" after the tabs, along the strip.
        private(set) var plus = CGRect.zero
        private var laidFor: (width: CGFloat, scale: CGFloat, shows: TabsShows)?
        /// Tabs closed, fading where they were.
        private var leaving: [String: Tab] = [:]
        private let motion = ScrollMotion(axis: .horizontal)
        private var contentWidth: CGFloat = 0

        init() {
            motion.onStep = { [weak self] in self?.strip.canvas?.setNeedsFrame() }
        }

        private var rect: CGRect { element?.frame ?? .zero }
        private var offset: CGFloat { motion.offset }

        func update(_ new: TabsShows) {
            let old = shows
            shows = new
            guard let old else { return }
            // A tab closed fades where it was; one opened fades in.
            for tab in tabs where !new.tabs.contains(tab.path) {
                leaving[tab.path] = tab
                strip.restart("in." + tab.path, from: 1, to: 0)
            }
            for path in new.tabs where !old.tabs.contains(path) {
                leaving[path] = nil
                strip.restart("in." + path, from: 0, to: 1)
            }
        }

        static func font(passing: Bool) -> NSFont { passing ? CanvasFonts.italic(CanvasFonts.chromeRegular) : CanvasFonts.chromeRegular }

        /// Lays the tabs out as `EditorTabs`' HStack did: 4 points in, 2 apart, each its name, maybe its folder, and the
        /// close button's room; then "+".
        @discardableResult
        func layout() -> [Tab] {
            guard let shows else { return [] }
            let scale = strip.canvas?.window?.backingScaleFactor ?? 2 // titles advance by whole pixels of it
            if let laidFor, laidFor.width == rect.width, laidFor.scale == scale, laidFor.shows == shows { return tabs }
            // Two files of one name are told apart by their folders.
            let names = Dictionary(grouping: shows.tabs, by: fileName).filter { $0.value.count > 1 }.keys
            var x = Self.contentStart
            tabs = shows.tabs.map { path in
                let name = fileName(path), shown = shows.current == path
                let font = Self.font(passing: shows.passing == path)
                let title = strip.text(name, font, shown ? .labelColor : .secondaryLabelColor)
                let folder = names.contains(name) ? fileName((path as NSString).deletingLastPathComponent) : nil
                let detail = folder.map { strip.text($0, CanvasFonts.chromeRegular, .secondaryLabelColor) }
                let titleWidth = strip.advance(name, font)
                var width = 2 * TabsCanvas.padding + titleWidth + TabsCanvas.spacing + TabsCanvas.close
                if let folder { width += TabsCanvas.spacing + strip.advance(folder, CanvasFonts.chromeRegular) }
                defer { x += width + TabsCanvas.gap }
                return Tab(path: path, frame: CGRect(x: x, y: (TabsCanvas.height - TabsCanvas.tabHeight) / 2, width: width, height: TabsCanvas.tabHeight),
                           title: title, titleWidth: titleWidth, font: font, detail: detail, label: folder.map { "\(name) \($0)" } ?? name)
            }
            plus = CGRect(x: x, y: (TabsCanvas.height - Theme.paneButton) / 2, width: Theme.paneButton, height: Theme.paneButton)
            contentWidth = plus.maxX + TabsCanvas.inset
            laidFor = (rect.width, scale, shows)
            return tabs
        }

        static let contentStart = TabsCanvas.inset

        /// Along the strip to the canvas: its offset taken away.
        private func onCanvas(_ frame: CGRect) -> CGRect { frame.offsetBy(dx: rect.minX - offset, dy: rect.minY) }

        private func closeRect(_ tab: CGRect) -> CGRect {
            CGRect(x: tab.maxX - TabsCanvas.padding - TabsCanvas.close, y: tab.midY - TabsCanvas.close / 2, width: TabsCanvas.close, height: TabsCanvas.close)
        }

        /// Where `tab` is drawn now on the canvas: gliding to its place, which is where it is hit too.
        func drawn(_ tab: Tab) -> CGRect {
            let x = strip.glide("x." + tab.path, to: tab.frame.minX, from: tab.frame.minX)
            return onCanvas(CGRect(x: x, y: tab.frame.minY, width: tab.frame.width, height: tab.frame.height))
        }

        /// Whether a tab's close button is drawn, and so there to be pressed: under the pointer, with edits not saved, or
        /// shown.
        private func closes(_ tab: Tab) -> Bool {
            guard let shows else { return false }
            if shows.dirty.contains(tab.path) || shows.current == tab.path { return true }
            return (element as? Strip)?.pointer.map(drawn(tab).contains) ?? false
        }

        /// The tab at `point` on the canvas, its close button aside where it is drawn.
        func tab(at point: CGPoint) -> String? {
            guard rect.contains(point) else { return nil }
            return layout().first { tab in
                let frame = drawn(tab)
                return frame.contains(point) && !(closes(tab) && closeRect(frame).contains(point))
            }?.path
        }

        func click(_ path: String, _ event: NSEvent) {
            guard let page else { return }
            page.show(path)
            if event.clickCount > 1 { page.keep(path) }
        }

        /// A tab dragged along the strip, the pointer at `point`: it takes the place of the one whose middle it passed.
        func drag(_ path: String, to point: CGPoint) {
            guard let page, let mine = layout().first(where: { $0.path == path })?.frame else { return }
            let x = point.x - rect.minX + offset
            let over = tabs.first { other in
                other.path != path && other.frame.minX <= x && x <= other.frame.maxX
                    && (other.frame.midX > mine.midX ? x > other.frame.midX : x < other.frame.midX)
            }
            if let over { page.move(path, to: over.path) }
        }

        func scroll(_ event: NSEvent) -> Bool {
            layout()
            let taken = motion.scroll(event, maxOffset: max(contentWidth - rect.width, 0), length: rect.width, line: 24, canvas: strip.canvas)
            if taken { strip.canvas?.setNeedsFrame() }
            return taken
        }

        /// What a tab's menu does: beside, alone, closed, and whether each can be done now.
        func actions(for path: String) -> [(title: String, enabled: Bool, run: @MainActor () -> Void)] {
            let columns = shows?.columns ?? []
            return [("Open to the Side", !columns.contains(path), { [weak page] in page?.show(path, beside: true) }),
                    ("Show Alone", columns != [path], { [weak page] in page?.alone(path) }),
                    ("Close", true, { [weak page] in page?.close(path) })]
        }

        func menu(for path: String) -> NSMenu {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for (title, enabled, run) in actions(for: path) {
                let action = MenuAction(run)
                let item = NSMenuItem(title: title, action: #selector(MenuAction.run), keyEquivalent: "")
                (item.target, item.representedObject, item.isEnabled) = (action, action, enabled) // the item keeps it
                menu.addItem(item)
            }
            return menu
        }

        func regions() -> [RowRegion] {
            var regions: [RowRegion] = []
            for tab in layout() {
                let frame = drawn(tab).intersection(rect), path = tab.path
                guard !frame.isEmpty else { continue }
                // The tab's press is VoiceOver's: the mouse's is the strip's (`Strip`), which tells a click from a drag.
                regions.append(RowRegion(id: "tab." + path, rect: frame, toolTip: path, accessibilityLabel: tab.label, press: { [weak self] event in
                    self?.click(path, event)
                }, menu: { [weak self] in self?.menu(for: path) }))
                let close = closeRect(drawn(tab)).intersection(rect)
                if !close.isEmpty, closes(tab) {
                    regions.append(RowRegion(id: "close." + path, rect: close, toolTip: path, accessibilityLabel: "Close", press: { [weak page] _ in
                        page?.close(path)
                    }, keyFocus: true))
                }
            }
            let plus = onCanvas(plus).intersection(rect)
            if !plus.isEmpty {
                regions.append(RowRegion(id: "plus", rect: plus, toolTip: "New File (⌥: Open a File)", accessibilityLabel: "New File", press: { [weak page] _ in
                    // A new text, plain and with no file yet; with ⌥, a file of the folder (the search).
                    if NSEvent.modifierFlags.contains(.option) { page?.beginSearch() } else { page?.newFile() }
                }, keyFocus: true, focusRadius: plus.height / 2))
            }
            return regions
        }

        /// The file shown is said to be selected, and a tab has its menu's actions.
        func tune(_ spoken: CanvasAccessibilityElement) {
            guard let shows, let label = spoken.accessibilityLabel(), let tab = tabs.first(where: { $0.label == label }) else { return }
            let path = tab.path
            spoken.setAccessibilitySelected(shows.current == path)
            spoken.setAccessibilityCustomActions(actions(for: path).filter(\.enabled).map { action in
                nonisolated(unsafe) let run = action.run // VoiceOver asks on the main thread
                return NSAccessibilityCustomAction(name: action.title) {
                    MainActor.assumeIsolated { run() }
                    return true
                }
            })
        }

        func paint(_ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard let shows else { return }
            layout()
            scene.pushClip(rect)
            strip.paint {
                for tab in leaving.values {
                    let opacity = strip.glide("in." + tab.path, to: 0)
                    if opacity <= 0.01 { leaving[tab.path] = nil; continue }
                    paintTab(tab, at: strip.glide("x." + tab.path, to: tab.frame.minX), hovered: false, opacity: opacity, shows, &scene, paint)
                }
                for tab in tabs {
                    let hovered = state.hoveredRegion == "tab." + tab.path || state.hoveredRegion == "close." + tab.path
                    let x = strip.glide("x." + tab.path, to: tab.frame.minX, from: tab.frame.minX)
                    paintTab(tab, at: x, hovered: hovered, closeFocused: state.focusedRegion == "close." + tab.path,
                             opacity: strip.glide("in." + tab.path, to: 1, from: 1), shows, &scene, paint)
                }
                let x = strip.glide("x.plus", to: plus.minX, from: plus.minX)
                CanvasStrip.paneButton("plus", in: onCanvas(CGRect(x: x, y: plus.minY, width: plus.width, height: plus.height)),
                                       hover: strip.glide("hover.plus", to: state.hoveredRegion == "plus" ? 1 : 0),
                                       press: strip.glide("press.plus", to: state.pressedRegion == "plus" ? 1 : 0), enabled: true, &scene, paint)
            }
            scene.popClip()
        }

        /// `EditorTab`: lit when shown, quietly in sight or under the pointer; its name, its folder, and the button that
        /// closes it, which is a dot while its edits are not saved and the pointer is elsewhere.
        private func paintTab(_ tab: Tab, at x: CGFloat, hovered: Bool, closeFocused: Bool = false, opacity: CGFloat, _ shows: TabsShows,
                              _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            let frame = onCanvas(CGRect(x: x, y: tab.frame.minY, width: tab.frame.width, height: tab.frame.height))
            let shown = shows.current == tab.path, inSight = shows.columns.contains(tab.path), dirty = shows.dirty.contains(tab.path)
            let fade = Float(opacity)
            if shown || inSight || hovered {
                scene.shape(frame, radius: 6, fill: paint.color(shown ? .tertiarySystemFill : .quaternarySystemFill).opacity(fade))
            }
            var textX = frame.minX + TabsCanvas.padding
            scene.text(tab.title, at: CGPoint(x: textX, y: CanvasStrip.top(tab.title, in: frame, font: tab.font)), cache: paint.cache, scale: paint.scale,
                       appearance: paint.appearance, opacity: fade * CanvasInk.swiftUI(shown ? .primary : .secondary, paint))
            textX += tab.titleWidth + TabsCanvas.spacing
            if let detail = tab.detail {
                scene.text(detail, at: CGPoint(x: textX, y: CanvasStrip.top(detail, in: frame, font: CanvasFonts.chromeRegular)), cache: paint.cache, scale: paint.scale,
                           appearance: paint.appearance, opacity: fade * CanvasInk.swiftUI(.secondary, paint))
            }
            // Full Keyboard Access's focus on the close button shows it, as the pointer does.
            guard hovered || closeFocused || dirty || shown else { return }
            let close = closeRect(frame)
            scene.symbol(hovered || closeFocused || !dirty ? "xmark" : "circle.fill", center: CGPoint(x: close.midX, y: close.midY), size: 7, weight: .bold,
                         color: paint.color(.secondaryLabelColor).opacity(fade * CanvasInk.swiftUI(.secondary, paint)), cache: paint.cache, scale: paint.scale, monochrome: true)
        }
    }
}
