// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI
import SwiftUI

/// The quick open's files with their rows on the canvas, in the same glass card over the bar:
/// each file's icon, its name as the terminal draws it, its folder in grey, the one Return opens in the tint; a click
/// opens one. At most twelve (`EditorPage.matching`), so the list never scrolls.
struct EditorSearchResultsCanvas: View {
    let page: EditorPage

    /// A row's height, the SwiftUI list's `minHeight`, which the editor's font fits in.
    static let rowHeight: CGFloat = 22

    var body: some View {
        if let search = page.search, !search.text.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if search.files.isEmpty {
                    Text("No file is named so.").font(Theme.chromeRegular).foregroundStyle(.secondary).padding(8)
                } else {
                    SearchList(page: page, files: search.files, picked: search.picked, font: EditorPalette.font(page.font))
                        .frame(height: CGFloat(search.files.count) * Self.rowHeight)
                }
            }
            .padding(6)
            .frame(width: EditorSearchResults.width, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
            .transition(Theme.arrival)
        }
    }
}

struct SearchList: NSViewRepresentable {
    let page: EditorPage
    let files: [String]
    let picked: Int
    let font: NSFont

    struct Shows: Equatable {
        var files: [String]
        var picked: Int
        var font: NSFont
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView() ?? CanvasView(renderer: nil)!
        view.identifier = NSUserInterfaceItemIdentifier("editor-search")
        let list = ListElement()
        list.rowHeight = EditorSearchResultsCanvas.rowHeight
        let coordinator = context.coordinator
        list.paintRow = { [weak coordinator] index, rect, _, scene, paint in coordinator?.paint(index, rect, &scene, paint) }
        list.onClick = { [weak coordinator] index, _ in coordinator?.page?.choose(index) }
        list.accessibilityLabel = { [weak coordinator] index in coordinator?.name(index) }
        list.accessibilityRole = { _ in .button }
        view.root = list
        coordinator.list = list
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        let coordinator = context.coordinator
        coordinator.page = page
        let shows = Shows(files: files, picked: picked, font: font)
        guard shows != coordinator.shows else { return }
        if shows.font != coordinator.shows?.font { coordinator.texts.removeAll() }
        coordinator.shows = shows
        coordinator.list?.rowCount = files.count
        // The one Return opens is said to be selected, as its row's `.isSelected` trait said.
        coordinator.list?.select(IndexSet(integer: picked))
        view.setNeedsFrame()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CanvasView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor final class Coordinator {
        weak var page: EditorPage?
        var shows: Shows?
        weak var list: ListElement?
        /// A name or a folder laid out once for its width.
        var texts: [String: TextLayout] = [:]

        func name(_ index: Int) -> String? {
            guard let files = shows?.files, files.indices.contains(index) else { return nil }
            return fileName(files[index])
        }

        private func laid(_ text: String, _ font: NSFont, _ color: NSColor, width: CGFloat, truncation: Truncation) -> TextLayout {
            let key = "\(text)\u{0}\(color == .labelColor)\u{0}\(Int(width.rounded()))"
            if let have = texts[key] { return have }
            if texts.count > 200 { texts.removeAll(keepingCapacity: true) }
            let made = TextLayout(text, font: font, color: color, width: max(width, 1), truncation: truncation)
            texts[key] = made
            return made
        }

        /// A row: 6 in, the icon in 16, 6, the name, 6, its folder; the one Return opens on the tint.
        func paint(_ index: Int, _ rect: CGRect, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
            guard let shows, shows.files.indices.contains(index) else { return }
            let path = shows.files[index], name = fileName(path), folder = (path as NSString).deletingLastPathComponent
            if index == shows.picked {
                scene.shape(rect, radius: 6, fill: paint.color(.controlAccentColor).opacity(0.15))
            }
            var x = rect.minX + 6
            // SwiftUI's `.secondary` symbol on the glass (`CanvasInk`), at `Theme.body`'s size.
            scene.symbol(FileIcon.symbol(for: name, folder: false, open: false), center: CGPoint(x: x + 8, y: rect.midY), size: 11,
                         color: paint.color(.secondaryLabelColor).opacity(CanvasInk.swiftUI(.secondary, paint)), cache: paint.cache, scale: paint.scale)
            x += 16 + 6
            let room = rect.maxX - 6 - x
            // The name first (it has the layout's priority), the folder in what is left; both drawn as the terminal draws
            // (`CodeText`: a plain view's text, no smoothing).
            let title = laid(name, shows.font, .labelColor, width: room, truncation: .middle)
            func top(_ text: TextLayout) -> CGFloat { ((rect.midY - text.size.height / 2) * paint.scale).rounded() / paint.scale }
            scene.text(title, at: CGPoint(x: x, y: top(title)), cache: paint.cache, scale: paint.scale, appearance: paint.appearance, smoothed: false)
            let left = room - title.advance(scale: paint.scale) - 6
            guard !folder.isEmpty, left > 12 else { return }
            let inFolder = laid(folder, shows.font, .secondaryLabelColor, width: left, truncation: .head)
            scene.text(inFolder, at: CGPoint(x: x + title.advance(scale: paint.scale) + 6, y: top(inFolder)), cache: paint.cache, scale: paint.scale,
                       appearance: paint.appearance, smoothed: false)
        }
    }
}
