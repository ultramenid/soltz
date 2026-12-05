// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// A folder's entries drawn on the GPU canvas (docs/gpu-interface.md), laid out as AppKit's inset table laid them out
/// before it (rows of 24 points, or the text and 4 over and under it, the first 10 down, the content 16 in from each
/// side; the icon, the name, then the columns shown, each its width; the selection in the tint while the list has the
/// keys, grey while it does not, its text white on the tint), with a table's selection, keys, menu, drags and renaming.
struct FileCanvas: NSViewRepresentable {
    var entries: [FileEntry]
    var folder: String
    var columns: [FileColumn]
    var widths: [FileColumn: CGFloat]
    @Binding var selection: Set<String>
    var renaming: String?
    var style: FilesStyle
    var menu: ([FileEntry]) -> NSMenu
    var onOpen: ([FileEntry]) -> Void
    var onRename: (FileEntry, String?) -> Void
    var onKey: (NSEvent) -> Bool
    var drag: (FileEntry) -> any NSPasteboardWriting

    static let inset: CGFloat = 16, topInset: CGFloat = 10

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        let list = ListElement()
        list.selectable = true
        list.showsScroller = true
        list.insets = (Self.topInset, Self.topInset)
        let coordinator = context.coordinator
        list.paintRow = { [weak coordinator] index, rect, state, scene, paint in coordinator?.paint(index, rect, state, &scene, paint) }
        list.onSelectionChange = { [weak coordinator] rows in coordinator?.chosen(rows) }
        list.onOpen = { [weak coordinator] rows in coordinator?.open(rows) }
        list.onKey = { [weak coordinator] event in coordinator?.parent.onKey(event) ?? false }
        list.menuForRows = { [weak coordinator] rows in coordinator?.menu(rows) }
        list.typeSelectLabel = { [weak coordinator] index in coordinator?.entry(index)?.name }
        list.dragItems = { [weak coordinator] rows in coordinator?.drags(rows) ?? [] }
        list.accessibilityLabel = { [weak coordinator] index in coordinator?.entry(index)?.name }
        list.toolTip = { [weak coordinator] index, point in coordinator?.tip(index, at: point) }
        list.onScroll = { [weak coordinator] offset in coordinator?.scrolled(to: offset) }
        view.root = list
        list.overscan = 300 // the canvas is the list alone: a scroll moves its picture (`ListElement.overscan`)
        (coordinator.view, coordinator.list) = (view, list)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let list = coordinator.list else { return }
        let fonts = FileRow.Fonts(style.row, in: context.environment.fontResolutionContext)
        if entries != coordinator.entries || columns != coordinator.columns || fonts != coordinator.fonts || widths != coordinator.widths {
            if coordinator.editing != nil { coordinator.stopEditing() } // its row may be another entry's now
            (coordinator.entries, coordinator.columns, coordinator.fonts, coordinator.widths) = (entries, columns, fonts, widths)
            coordinator.texts.removeAll(keepingCapacity: true)
            list.rowHeight = max(24, fonts.lineHeight + 8) // the list's: 24, or the text and 4 over and under it
            list.rowCount = entries.count
            // Once the folder moved to is listed, not as the path changes: the old folder's rows are still there then.
            if folder != coordinator.folder {
                coordinator.folder = folder
                list.scroll(to: 0)
            }
            view.setNeedsFrame()
        }
        let wanted = IndexSet(entries.indices.filter { selection.contains(entries[$0].id) })
        if wanted != list.selection {
            // Selected from elsewhere: a search's result, a file just made or renamed.
            list.select(wanted, reveal: true)
        }
        if renaming != coordinator.editing {
            if coordinator.editing != nil { coordinator.stopEditing() }
            if let renaming { coordinator.startEditing(renaming) }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor
    final class Coordinator {
        var parent: FileCanvas
        weak var view: CanvasView?
        weak var list: ListElement?
        var entries: [FileEntry] = []
        var columns: [FileColumn] = []
        var widths: [FileColumn: CGFloat] = [:]
        var fonts: FileRow.Fonts?
        var folder: String?
        /// The entry whose name is being typed over its row.
        var editing: String?
        /// Each row's texts laid out once for the widths they are drawn in, by entry and part.
        var texts: [String: TextLayout] = [:]

        init(_ parent: FileCanvas) { self.parent = parent }

        private var toldOffset: CGFloat = 0

        /// The list's offset changed: the name being typed stays over its row, as the table's field scrolled with it.
        func scrolled(to offset: CGFloat) {
            let delta = offset - toldOffset
            toldOffset = offset
            guard editing != nil, let field = view?.subviews.first(where: { $0 is NSTextField }) else { return }
            field.frame.origin.y -= delta
        }

        func entry(_ index: Int) -> FileEntry? { entries.indices.contains(index) ? entries[index] : nil }

        func chosen(_ rows: IndexSet) {
            let ids = Set(rows.compactMap { entry($0)?.id })
            if ids != parent.selection { parent.selection = ids }
        }

        func open(_ rows: IndexSet) { parent.onOpen(rows.compactMap(entry)) }

        func menu(_ rows: IndexSet) -> NSMenu { parent.menu(rows.compactMap(entry)) }

        func drags(_ rows: IndexSet) -> [any NSPasteboardWriting] { rows.compactMap(entry).map(parent.drag) }

        /// Over a row: its name, said to be a link where it is one; over the modified column, the date in full.
        func tip(_ index: Int, at point: CGPoint) -> String? {
            guard let entry = entry(index), let list else { return nil }
            var x = content(list.rect(ofRow: index)).maxX
            for column in columns.reversed() {
                let width = widths[column] ?? 0
                if column == .modified, (x - width)...x ~= point.x { return entry.modified?.formatted(date: .complete, time: .standard) }
                x -= width + FileRow.columnGap
            }
            return entry.isSymlink ? "\(entry.name) (symbolic link)" : entry.name
        }

        /// Where a label's text starts, as the table's cell placed its labels: centred by a label's height, a point more than
        /// its line, and its baseline a point above the text system's offset, as AppKit's label draws 10 point system
        /// text (measured: `files-selected.png`, its rows' ink within a pixel of the table's).
        private func top(_ text: TextLayout, in rect: CGRect) -> CGFloat {
            rect.minY + ((rect.height - (text.size.height + 1)) / 2).rounded() - 1
        }

        private func laid(_ key: String, _ string: String, _ font: NSFont, _ color: NSColor, width: CGFloat, truncation: Truncation) -> TextLayout {
            if let have = texts[key] { return have }
            let made = TextLayout(string, font: font, color: color, width: max(width, 1), truncation: truncation)
            texts[key] = made
            return made
        }

        /// The content's rectangle in a row: 16 points in from each side, as the inset table's cell.
        private func content(_ rect: CGRect) -> CGRect { rect.insetBy(dx: FileCanvas.inset, dy: 0) }

        func paint(_ index: Int, _ rect: CGRect, _ state: RowState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard let entry = entry(index), let fonts else { return }
            // The selection, as the inset table's: in the tint while the list has the keys, else grey.
            if state.selected {
                let fill = state.focused ? NSColor.selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor
                scene.shape(Self.selection(rect), radius: Self.selectionRadius, fill: paint.color(fill))
            }
            if state.menuTarget {
                scene.shape(Self.selection(rect), radius: Self.selectionRadius, border: paint.color(.controlAccentColor), width: 2)
            }
            let onTint = state.selected && state.focused // its text white, as a label's on the emphasized selection
            let cell = content(rect)
            let iconRect = CGRect(x: cell.minX, y: cell.minY + ((rect.height - FileRow.iconSize) / 2).rounded(),
                                  width: FileRow.iconSize, height: FileRow.iconSize)
            scene.image("file-icon:" + FileIconCache.key(for: entry), in: iconRect, cache: paint.cache, scale: paint.scale) { entry.icon }
            // The columns at the right, each its width, the gap between; the name in what is left.
            var x = cell.maxX
            for column in columns.reversed() {
                let width = widths[column] ?? 0
                x -= width
                let text = FileRow.text(column, entry)
                let font = column == .size ? fonts.digits : column == .permissions ? fonts.mono : fonts.plain
                let laid = laid("\(entry.id)\u{0}\(column)\u{0}\(onTint)", text, font, onTint ? .white : .secondaryLabelColor, width: width,
                                truncation: .tail)
                let at = CGPoint(x: column == .size ? x + width - laid.size.width : x, y: top(laid, in: rect))
                scene.text(laid, at: at, cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                           opacity: onTint ? 1 : paint.onGlass(symbol: false))
                x -= FileRow.columnGap
            }
            guard editing != entry.id else { return } // the field over it shows the name being typed
            let nameX = cell.minX + FileRow.iconSize + FileRow.iconGap
            let name = laid("\(entry.id)\u{0}name\u{0}\(onTint)", entry.name, fonts.name, onTint ? .white : .labelColor, width: x - nameX,
                            truncation: .middle)
            scene.text(name, at: CGPoint(x: nameX, y: top(name, in: rect)), cache: paint.cache, scale: paint.scale, appearance: paint.appearance,
                       opacity: onTint ? 1 : paint.onGlassPrimary)
        }

        /// The inset table's selection: in from the row's sides, its corners rounded.
        static let selectionInset: CGFloat = 10, selectionRadius: CGFloat = 5
        static func selection(_ rect: CGRect) -> CGRect { rect.insetBy(dx: selectionInset, dy: 0) }

        // MARK: Renaming

        func startEditing(_ id: String) {
            editing = id
            // After the context menu that started the rename hands the keys back.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, editing == id, let view, let list, let fonts,
                      let row = entries.firstIndex(where: { $0.id == id }) else { return }
                list.reveal(row)
                let rect = list.rect(ofRow: row), entry = entries[row]
                let nameX = content(rect).minX + FileRow.iconSize + FileRow.iconGap
                let trailing = columns.reduce(CGFloat(0)) { $0 + (widths[$1] ?? 0) + FileRow.columnGap }
                let height = ceil(fonts.lineHeight) + 4
                // A field draws its text 2 points in from its edges: it starts where the name was drawn.
                let frame = CGRect(x: nameX - 2, y: rect.midY - height / 2, width: content(rect).maxX - trailing - nameX + 4, height: height)
                view.setNeedsFrame()
                view.edit(entry.name, in: frame, font: fonts.name) { [weak self] typed in
                    guard let self, editing == id else { return }
                    editing = nil
                    view.setNeedsFrame()
                    parent.onRename(entry, typed)
                }
            }
        }

        /// Ends the typing without a word to the pane.
        func stopEditing() {
            guard editing != nil else { return }
            editing = nil
            view?.endEditing(commit: false)
            view?.setNeedsFrame()
        }
    }
}

/// A row's measures and texts.
enum FileRow {
    static let iconSize: CGFloat = 14
    /// Between the icon and the name, and between columns: the header's `HStack`s.
    static let iconGap: CGFloat = 6, columnGap: CGFloat = 12

    /// The row's type, resolved from the pane's SwiftUI font.
    struct Fonts: Equatable {
        var name, plain, digits, mono: NSFont
        var lineHeight: CGFloat { ceil(name.ascender - name.descender + name.leading) }

        @MainActor init(_ font: Font, in context: Font.Context) {
            func ns(_ font: Font) -> NSFont { font.resolve(in: context).ctFont as NSFont }
            name = ns(font.weight(.medium))
            plain = ns(font)
            digits = ns(font.monospacedDigit())
            mono = ns(font.monospaced())
        }
    }

    static func text(_ column: FileColumn, _ entry: FileEntry) -> String {
        switch column {
        case .name: entry.name
        case .size: entry.isDir ? "Folder" : FileRules.size(entry.size)
        case .modified: entry.modified.map { FileRules.modified($0) } ?? "--"
        case .permissions: entry.permissions.map(FileRules.symbolic) ?? "--"
        case .owner: entry.owner ?? "--"
        }
    }
}
