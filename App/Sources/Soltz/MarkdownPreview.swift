// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzLanguages
import SwiftUI

/// A Markdown text as its blocks: Foundation reads it (GitHub's flavour: tables, struck text), and says of each run
/// of text which paragraph, list item, table cell or code block it is in.
enum Markdown {
    struct Block: Identifiable {
        enum Kind: Equatable { case heading(Int), paragraph, code(String?), rule, table }
        let id: Int
        var kind = Kind.paragraph
        var text = AttributedString()
        /// How many lists it is in, and its item's mark where the item begins: a bullet, a number, a task's box.
        var depth = 0
        var marker: String?
        var quoted = false
        /// A picture in it; `text` is then what stands for it.
        var image: URL?
        /// A table's rows, its heads first.
        var cells: [[AttributedString]] = []
    }

    static func blocks(_ text: String) -> [Block] {
        let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: true, interpretedSyntax: .full,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: text, options: options) else { return [Block(id: 0, text: AttributedString(text))] }
        var blocks: [Block] = [], last: PresentationIntent?, items: Set<Int> = [], tables: [Int: Int] = [:]
        for run in parsed.runs {
            guard let intent = run.presentationIntent else { continue }
            let piece = AttributedString(parsed[run.range]), parts = intent.components // the innermost first
            var row: Int?, column = 0, table: Int?
            for part in parts {
                switch part.kind {
                case .table: table = part.identity
                case .tableHeaderRow: row = 0
                case .tableRow(let index): row = index
                case .tableCell(let index): column = index
                default: break
                }
            }
            if let table, let row {
                if tables[table] == nil {
                    tables[table] = blocks.count
                    blocks.append(Block(id: blocks.count, kind: .table))
                }
                let at = tables[table]!
                while blocks[at].cells.count <= row { blocks[at].cells.append([]) }
                while blocks[at].cells[row].count <= column { blocks[at].cells[row].append(AttributedString()) }
                blocks[at].cells[row][column] += piece
                last = nil
                continue
            }
            if intent == last {
                blocks[blocks.count - 1].text += piece
                if blocks[blocks.count - 1].image == nil { blocks[blocks.count - 1].image = run.imageURL }
                continue
            }
            last = intent
            var block = Block(id: blocks.count, text: piece, image: run.imageURL)
            switch parts.first?.kind {
            case .header(let level): block.kind = .heading(level)
            case .codeBlock(let hint): block.kind = .code(hint)
            case .thematicBreak: block.kind = .rule
            default: break
            }
            for (index, part) in parts.enumerated() {
                switch part.kind {
                case .orderedList, .unorderedList: block.depth += 1
                case .blockQuote: block.quoted = true
                // An item's mark is at its first block, and the innermost item's only.
                case .listItem(let ordinal) where block.marker == nil && items.insert(part.identity).inserted:
                    let numbered = parts.dropFirst(index + 1).first.map { $0.kind == .orderedList } ?? false
                    block.marker = numbered ? "\(ordinal)." : "•"
                default: break
                }
            }
            blocks.append(block)
        }
        // A task's box is its item's mark.
        for index in blocks.indices where blocks[index].marker != nil {
            let start = String(blocks[index].text.characters.prefix(4)).lowercased()
            guard start == "[ ] " || start == "[x] " else { continue }
            blocks[index].marker = start == "[ ] " ? "☐" : "☑"
            let text = blocks[index].text
            blocks[index].text.removeSubrange(text.startIndex..<text.index(text.startIndex, offsetByCharacters: 4))
        }
        return blocks
    }
}

/// A Markdown file as it reads (⇧⌘V in the editor): headings, lists and tasks, quotes, tables, code coloured as its
/// language, pictures of this Mac and the web, on the glass as the code is. A link is `open`'s to take, else the
/// system's.
struct MarkdownPreview: View {
    let text: String
    /// The code's font.
    let font: NSFont
    /// Where the file's own pictures are: nil on a host, whose pictures are not fetched.
    var folder: URL?
    let open: (URL) -> Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(Markdown.blocks(text)) { block in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if block.depth > 0 { Text(block.marker ?? "").foregroundStyle(.secondary).frame(width: 20, alignment: .trailing) }
                        content(block).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, CGFloat(max(0, block.depth - 1)) * 20 + (block.quoted ? 12 : 0))
                    .overlay(alignment: .leading) { if block.quoted { Rectangle().fill(.tertiary).frame(width: 3) } }
                }
            }
            .font(.body)
            .textSelection(.enabled)
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .environment(\.openURL, OpenURLAction { open($0) ? .handled : .systemAction })
    }

    @ViewBuilder private func content(_ block: Markdown.Block) -> some View {
        switch block.kind {
        case .rule:
            Rectangle().fill(.separator).frame(height: 1)
        case .heading(let level):
            Text(block.text).font(([.title, .title2, .title3] as [Font])[min(level, 3) - 1].weight(.semibold)).padding(.top, level < 3 ? 8 : 2)
        case .code(let hint):
            ScrollView(.horizontal) { Text(code(String(block.text.characters), hint)).fixedSize() }
                .scrollIndicators(.never)
                .padding(10)
                .background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
        case .table:
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(block.cells.indices, id: \.self) { row in
                    GridRow {
                        ForEach(block.cells[row].indices, id: \.self) { Text(block.cells[row][$0]).fontWeight(row == 0 ? .semibold : .regular) }
                    }
                    if row == 0 { Rectangle().fill(.separator).frame(height: 1) }
                }
            }
        case .paragraph:
            if let image = block.image, let url = image.scheme == nil ? folder?.appending(path: image.relativePath) : image {
                AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { Text(block.text).foregroundStyle(.secondary) }
                    .frame(maxWidth: 600, alignment: .leading)
            } else {
                Text(block.text)
            }
        }
    }

    /// A code block coloured as the language its fence names, by the name or by a file's ending (`swift`, `sh`).
    private func code(_ text: String, _ hint: String?) -> AttributedString {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        let name = hint?.lowercased() ?? ""
        let language = CodeLanguage.allLanguages.first { $0.id.rawValue == name || $0.extensions.contains(name) } ?? .plainText
        let marks = FileDiff.marks(lines, language), theme = EditorPalette.theme(dark: scheme == .dark)
        return lines.indices.reduce(into: AttributedString()) { whole, index in
            if index > 0 { whole += AttributedString("\n") }
            whole += FileDiff.text(lines[index], marks[index], theme: theme, font: font)
        }
    }
}
