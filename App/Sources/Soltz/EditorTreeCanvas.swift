// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI
import SwiftUI

/// The editor's tree, as Zed's project panel, drawn on the canvas: one Metal layer, the rows in view painted (a guide
/// down each folder it is in, the file's icon, its name in git's colour, a dot for edits not saved, git's letter at its
/// end, the file shown in the tint, the row under the pointer lit), only when what they show changes or the list moves.
/// Laid out as the AppKit rows before it were, measured: within half a point, and as much ink to a few hundredths.
struct EditorTreeCanvas: NSViewRepresentable {
    let page: EditorPage
    let rows: [(entry: FileEntry, depth: Int)]
    let shown: String?
    let changes: [String: GitChange]?
    let ignored: Set<String>
    let dirty: Set<String>

    /// A level's indent, an icon's width, a row's height.
    static let indent: CGFloat = 14, icon: CGFloat = 16, height: CGFloat = 22

    /// What the rows show, to tell an update that changes them from one that does not: SwiftUI updates the list for
    /// anything in the pane, and the rows in sight were drawn again for each step of the editor's own scroll.
    struct Shows: Equatable {
        let paths: [String]
        let depths: [Int]
        let shown: String?
        let changes: [String: GitChange]?
        let ignored: Set<String>
        let dirty: Set<String>
        let expanded: Set<String>
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        let list = ListElement()
        list.rowHeight = EditorTreeCanvas.height
        list.insets = (4, 4) // the stack's `.padding(.vertical, 4)`
        let coordinator = context.coordinator
        list.paintRow = { [weak coordinator] index, rect, state, scene, paint in coordinator?.paint(index, rect, state.hovered, &scene, paint) }
        list.onClick = { [weak coordinator] index, event in coordinator?.click(index, event) }
        list.toolTip = { [weak coordinator] index, _ in coordinator?.row(index)?.entry.path }
        list.accessibilityLabel = { [weak coordinator] index in coordinator?.row(index)?.entry.name }
        view.root = list
        list.overscan = 300 // the canvas is the list alone: a scroll moves its picture (`ListElement.overscan`)
        coordinator.list = list
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let coordinator = context.coordinator
        coordinator.tree = self
        let shows = Shows(paths: rows.map(\.entry.path), depths: rows.map(\.depth), shown: shown, changes: changes,
                                         ignored: ignored, dirty: dirty, expanded: page.expanded)
        guard shows != coordinator.shows else { return }
        coordinator.shows = shows
        coordinator.list?.rowCount = rows.count
        view.setNeedsFrame()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor final class Coordinator {
        var tree: EditorTreeCanvas?
        var shows: Shows?
        weak var list: ListElement?
        /// Names laid out once for a width and a colour: a frame lays out only rows it has not seen at that width.
        private var names: [String: TextLayout] = [:]

        /// Where a label's text starts, centred in `rect` as an AppKit label is: its cell is a point taller than its
        /// line, and placed on a whole point.
        static func labelTop(_ text: TextLayout, in rect: CGRect) -> CGFloat {
            rect.minY + ((rect.height - (text.size.height + 1)) / 2).rounded(.down)
        }

        func row(_ index: Int) -> (entry: FileEntry, depth: Int)? {
            guard let tree, tree.rows.indices.contains(index) else { return nil }
            return tree.rows[index]
        }

        /// One click, a second told by the event's count: a file opened by one is only looked at. With ⌥ it opens
        /// beside the file shown, as VS Code's does. A folder opens or closes.
        func click(_ index: Int, _ event: NSEvent) {
            guard let tree, let (entry, _) = row(index) else { return }
            if entry.isDir { return tree.page.toggle(entry) }
            tree.page.open(entry, keep: event.clickCount > 1, beside: event.modifierFlags.contains(.option))
        }

        /// `width` nil: one line as long as it is.
        private func laid(_ text: String, _ font: NSFont, _ color: NSColor, colorKey: String, width: CGFloat?) -> TextLayout {
            let key = "\(text)\u{0}\(font.pointSize)\u{0}\(font.fontName)\u{0}\(colorKey)\u{0}\(width.map { Int($0.rounded()) } ?? -1)"
            if let have = names[key] { return have }
            if names.count > 4000 { names.removeAll(keepingCapacity: true) }
            let made = TextLayout(text, font: font, color: color, width: width, truncation: .middle)
            names[key] = made
            return made
        }

        func paint(_ index: Int, _ rect: CGRect, _ hovered: Bool, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard let tree, let (entry, depth) = row(index) else { return }
            let page = tree.page
            let change = page.change(of: entry)
            let shown = tree.shown == entry.path, ignored = change == nil && page.isIgnored(entry)
            let accent = paint.color(.controlAccentColor)
            // The file shown, outlined in the tint, else the row under the pointer, behind the rest.
            if shown {
                scene.shape(rect, radius: 6, fill: accent.opacity(0.12), border: accent.opacity(0.7), width: 1)
            } else if hovered {
                scene.shape(rect, radius: 6, fill: paint.color(.quaternarySystemFill))
            }
            let left = rect.minX + 6 + CGFloat(depth) * EditorTreeCanvas.indent
            let separator = paint.color(.separatorColor)
            for level in 0..<depth { // a guide down the middle of each enclosing folder's icon
                scene.shape(CGRect(x: rect.minX + 6 + CGFloat(level) * EditorTreeCanvas.indent + EditorTreeCanvas.icon / 2, y: rect.minY, width: 1,
                                   height: rect.height), fill: separator)
            }
            let open = entry.isDir && page.expanded.contains(entry.path)
            scene.symbol(FileIcon.symbol(for: entry.name, folder: entry.isDir, open: open),
                         center: CGPoint(x: left + EditorTreeCanvas.icon / 2, y: rect.midY), size: 11,
                         color: paint.color(.secondaryLabelColor).opacity(paint.onGlass(symbol: true)), cache: paint.cache, scale: paint.scale)
            // At the right: git's letter (a folder's a half-strong dot); before it the room, the spacer, and the dot.
            var end = rect.maxX - 8
            if let change {
                let letter = laid(entry.isDir ? "•" : change.letter, .systemFont(ofSize: 10, weight: .semibold), NSColor(change.color),
                                  colorKey: "\(change)", width: nil)
                scene.text(letter, at: CGPoint(x: end - letter.size.width, y: Self.labelTop(letter, in: rect)),
                           cache: paint.cache, scale: paint.scale, appearance: paint.appearance, opacity: entry.isDir ? 0.5 : 1)
                end -= letter.size.width + 6
            }
            end -= 4 + 6
            let dirty = tree.dirty.contains(entry.path)
            let dot = dirty ? laid("●", .systemFont(ofSize: 9), .secondaryLabelColor, colorKey: "dot", width: nil) : nil
            if let dot { end -= dot.size.width + 6 }
            // Zed's: a file unchanged is muted, so one changed stands out; the file shown is in full.
            let color = change.map { NSColor($0.color) } ?? (ignored ? NSColor(GitChange.ignored) : shown ? .labelColor : .secondaryLabelColor)
            let nameX = left + EditorTreeCanvas.icon + 6
            let name = laid(entry.name, .systemFont(ofSize: 11), color, colorKey: change.map { "\($0)" } ?? (ignored ? "ignored" : shown ? "shown" : "muted"),
                            width: max(end - nameX, 1))
            // A grey name as AppKit's vibrancy draws it on the glass; git's colours are drawn as they are.
            let muted = change == nil && !ignored && !shown
            scene.text(name, at: CGPoint(x: nameX, y: Self.labelTop(name, in: rect)), cache: paint.cache, scale: paint.scale,
                       appearance: paint.appearance, opacity: muted ? paint.onGlass(symbol: false) : 1)
            if let dot {
                scene.text(dot, at: CGPoint(x: nameX + name.size.width + 6, y: Self.labelTop(dot, in: rect)), cache: paint.cache,
                           scale: paint.scale, appearance: paint.appearance, opacity: paint.onGlass(symbol: false))
            }
        }
    }
}
