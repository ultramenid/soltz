// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CodeEditSourceEditor
import SoltzLanguages
import SwiftUI

/// A file's diff against its last commit, side by side: each row a line of the old text, of the new, or of both, the
/// whole file in it so that more than the changes can be shown.
struct FileDiff: Sendable {
    /// A line of each side by its index there; nil where the other side has a line this one has not.
    struct Row: Sendable, Equatable {
        let old: Int?
        let new: Int?
        let changed: Bool
    }

    /// What colours a part of a line: the highlight query's name for it.
    struct Mark: Sendable {
        let range: NSRange
        let name: String
    }

    struct Side: Sendable {
        var lines: [String] = []
        var marks: [[Mark]] = []
        /// The words of a changed line that its line on the other side has not, by line.
        var words: [Int: [NSRange]] = [:]
    }

    var rows: [Row] = []
    var old = Side(), new = Side()
    var added = 0, removed = 0
    /// The rows in sight: the changed ones with `context` lines round them, and what `EditorPage.reveal` added.
    var shown = IndexSet()

    /// Zed's: two lines round a change, five more for each arrow.
    static let context = 2, step = 5
    /// Under this width the two columns are one, as Zed's and VS Code's split diffs fall back to unified.
    static let split: CGFloat = 620

    /// A run of rows as the lines of one column: a row that did not change once, and of each run of changed rows
    /// the old lines, then the new.
    static func unified(_ rows: [Row], _ run: Range<Int>) -> [(index: Int, old: Bool)] {
        var lines: [(Int, Bool)] = [], new: [Int] = []
        for index in run {
            let row = rows[index]
            if !row.changed {
                lines += new.map { ($0, false) } + [(index, false)]
                new = []
            } else {
                if row.old != nil { lines.append((index, true)) }
                if row.new != nil { new.append(index) }
            }
        }
        return lines + new.map { ($0, false) }
    }
    /// Lines of context asked of git: all of the file.
    /// shortcut: a file of more lines comes in several hunks and its lines are numbered wrong, parse the hunks' headers then.
    static let whole = 1_000_000

    init() {}

    /// A file git does not have: every line added.
    init(added text: String) {
        new.lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if new.lines.last == "" { new.lines.removeLast() }
        rows = new.lines.indices.map { Row(old: nil, new: $0, changed: true) }
        added = rows.count
    }

    /// A unified diff of one file with all of it as context. Lines taken out and the lines put in their place stand
    /// beside each other, first with first, and are compared word by word.
    static func parse(_ text: String) -> FileDiff {
        var diff = FileDiff(), inHunk = false, minus: [Int] = [], plus: [Int] = []
        func pair() {
            for index in 0..<max(minus.count, plus.count) {
                let old = index < minus.count ? minus[index] : nil, new = index < plus.count ? plus[index] : nil
                diff.rows.append(Row(old: old, new: new, changed: true))
                if let old, let new { (diff.old.words[old], diff.new.words[new]) = words(diff.old.lines[old], diff.new.lines[new]) }
            }
            (minus, plus) = ([], [])
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).dropLast(text.hasSuffix("\n") ? 1 : 0) {
            if line.hasPrefix("@@") { inHunk = true; continue }
            guard inHunk, !line.hasPrefix("\\") else { continue }
            let body = String(line.dropFirst())
            switch line.first {
            case "-":
                if !plus.isEmpty { pair() }
                minus.append(diff.old.lines.count)
                diff.old.lines.append(body)
            case "+":
                plus.append(diff.new.lines.count)
                diff.new.lines.append(body)
            default:
                pair()
                diff.rows.append(Row(old: diff.old.lines.count, new: diff.new.lines.count, changed: false))
                diff.old.lines.append(body)
                diff.new.lines.append(body)
            }
        }
        pair()
        diff.removed = diff.rows.count { $0.changed && $0.old != nil }
        diff.added = diff.rows.count { $0.changed && $0.new != nil }
        return diff
    }

    /// A line as words: runs of letters, digits and `_`, and every other character by itself.
    static func tokens(_ line: String) -> [NSRange] {
        var ranges: [NSRange] = [], start = 0, inWord = false
        let units = Array(line.utf16)
        for (index, unit) in units.enumerated() {
            let word = unit == 95 || unit > 127 || (48...57).contains(unit) || (65...90).contains(unit) || (97...122).contains(unit)
            if index > start, !(word && inWord) {
                ranges.append(NSRange(location: start, length: index - start))
                start = index
            }
            inWord = word
        }
        if units.count > start { ranges.append(NSRange(location: start, length: units.count - start)) }
        return ranges
    }

    /// The words of `old` that `new` has not, and of `new` that `old` has not. None for lines with no word in common:
    /// such a line is changed whole, and its band says so.
    static func words(_ old: String, _ new: String) -> (old: [NSRange], new: [NSRange]) {
        let before = tokens(old), after = tokens(new)
        let was = before.map((old as NSString).substring(with:)), now = after.map((new as NSString).substring(with:))
        var gone: [Int] = [], come: [Int] = []
        for change in now.difference(from: was) {
            switch change {
            case .remove(let offset, _, _): gone.append(offset)
            case .insert(let offset, _, _): come.append(offset)
            }
        }
        let kept = Set(was.indices).subtracting(gone)
        guard kept.contains(where: { !was[$0].allSatisfy(\.isWhitespace) }) else { return ([], []) }
        return (gone.map { before[$0] }, come.map { after[$0] })
    }

    /// The diff with both sides coloured as `language` is, and the changes with their context in sight.
    func coloured(as language: CodeLanguage) -> FileDiff {
        var diff = self
        diff.old.marks = Self.marks(old.lines, language)
        diff.new.marks = Self.marks(new.lines, language)
        for (index, row) in rows.enumerated() where row.changed {
            diff.shown.insert(integersIn: max(0, index - Self.context)..<min(rows.count, index + Self.context + 1))
        }
        return diff
    }

    /// What the language's highlight query names in `lines`, by line: a comment or a string of several lines marks
    /// its part of each.
    static func marks(_ lines: [String], _ language: CodeLanguage) -> [[Mark]] {
        var marks = [[Mark]](repeating: [], count: lines.count), starts: [Int] = [], lengths: [Int] = [], at = 0
        for line in lines {
            starts.append(at)
            lengths.append(line.utf16.count)
            at += line.utf16.count + 1
        }
        var first = 0
        for capture in language.captures(in: lines.joined(separator: "\n")) { // in order of where they begin
            while first + 1 < starts.count, starts[first + 1] <= capture.range.location { first += 1 }
            var line = first
            while line < lines.count, starts[line] < NSMaxRange(capture.range) {
                let from = max(capture.range.location - starts[line], 0), to = min(NSMaxRange(capture.range) - starts[line], lengths[line])
                if to > from { marks[line].append(Mark(range: NSRange(location: from, length: to - from), name: capture.name)) }
                line += 1
            }
        }
        return marks
    }

    /// A line as the editor would colour it, its changed words on `word`.
    static func text(_ line: String, _ marks: [Mark], theme: EditorTheme, font: NSFont, words: [NSRange] = [], word: NSColor = .clear) -> AttributedString {
        AttributedString(drawn(line, marks, theme: theme, font: font, words: words, word: word))
    }

    /// The same, for a view that draws it itself (`CodeText`).
    static func drawn(_ line: String, _ marks: [Mark], theme: EditorTheme, font: NSFont, words: [NSRange] = [], word: NSColor = .clear) -> NSAttributedString {
        let text = NSMutableAttributedString(string: line.isEmpty ? " " : line, attributes: [.font: font, .foregroundColor: theme.text.color])
        for mark in marks where NSMaxRange(mark.range) <= text.length {
            text.addAttribute(.foregroundColor, value: theme.colorFor(CaptureName.fromString(mark.name)), range: mark.range)
        }
        for range in words where NSMaxRange(range) <= text.length { text.addAttribute(.backgroundColor, value: word, range: range) }
        return text
    }
}

/// The Changes tab: every file changed since the last commit, each under its name with its changes side by side, the
/// old text at the left and the new at the right, as Zed's split diff has them. Only the changes and a few lines
/// round them show; the arrows at an end of such a run show more of the file. Long lines wrap in their column, and
/// the two sides of a row are as tall as the taller.
///
/// The rows are drawn on the GPU canvas (`ChangesCanvas`): as a SwiftUI stack, a scroll's every step laid its rows out
/// again, some 1,500 ms of CPU in two seconds; as an AppKit table of a view a line, some 650.
struct EditorChanges: View {
    let page: EditorPage
    @Environment(\.colorScheme) private var scheme
    @ViewState private var folded: Set<String> = []
    /// The pane is narrower than two columns of code read in (`FileDiff.split`).
    @ViewState private var narrow = false

    var body: some View {
        let paths = (page.changes ?? [:]).keys.sorted()
        if paths.isEmpty {
            Text("No changes since the last commit.").font(Theme.chromeRegular).foregroundStyle(.secondary)
        } else {
            VStack(spacing: 0) { // one view: two would each be given the pane's height
                if !page.comments.isEmpty { commentBar }
                ChangesCanvas(page: page, items: items(paths), diffs: page.diffs, font: EditorPalette.font(page.font),
                              lineHeight: page.font.lineHeight, dark: scheme == .dark, folded: $folded)
                    .onGeometryChange(for: Bool.self) { $0.size.width < FileDiff.split } action: { narrow = $0 }
            }
        }
    }

    /// The rows in order: each file's name, then its runs of rows, each run with a rule under it, and a comment under
    /// the new line it is on.
    private func items(_ paths: [String]) -> [DiffItem] {
        var said: [String: [UUID]] = [:]
        for comment in page.comments { said["\(comment.path)\0\(comment.line)", default: []].append(comment.id) }
        var items: [DiffItem] = []
        for path in paths {
            items.append(.header(path))
            guard !folded.contains(path) else { continue }
            guard let diff = page.diffs[path] else {
                items.append(.note(path, loading: true))
                continue
            }
            if diff.rows.isEmpty { items.append(.note(path, loading: false)) }
            for run in diff.shown.rangeView {
                // Too narrow for two columns, it is one: of each change the old lines, then the new.
                let lines: [(index: Int, old: Bool?)] = narrow ? FileDiff.unified(diff.rows, run).map { ($0.index, $0.old) } : run.map { ($0, nil) }
                for line in lines {
                    items.append(.line(path, line.index, old: line.old))
                    if line.old != true, let new = diff.rows[line.index].new { items += (said["\(path)\0\(new)"] ?? []).map(DiffItem.comment) }
                }
                items.append(.rule(path, run.lowerBound))
            }
        }
        return items
    }

    /// The comments waiting, and the way to the agent with them.
    private var commentBar: some View {
        let ready = !page.commentsText.isEmpty
        return HStack(spacing: 8) {
            Text(page.comments.count == 1 ? "1 comment" : "\(page.comments.count) comments").font(Theme.chromeRegular).foregroundStyle(.secondary)
            if let problem = page.problem { Text(problem).font(Theme.chromeRegular).foregroundStyle(.orange).lineLimit(1) }
            Spacer()
            Button("Discard") { page.comments = [] }.buttonStyle(Pill(height: 20, font: Theme.chrome))
            Button("Send to Agent") { page.sendComments() }.buttonStyle(Pill(prominent: true, height: 20, font: Theme.chrome)).disabled(!ready)
        }
        .padding(.horizontal, 8)
        .frame(height: 30)
    }
}

/// A row of the Changes tab.
enum DiffItem: Hashable {
    case header(String)
    /// A file's diff being read (`loadDiffs`), or one with no text to show.
    case note(String, loading: Bool)
    /// A row of a file's diff: both its sides, or in one column its old line alone or its new.
    case line(String, Int, old: Bool?)
    case comment(UUID)
    /// The rule under a run of rows, by where the run begins.
    case rule(String, Int)
}
