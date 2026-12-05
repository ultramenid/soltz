// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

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
