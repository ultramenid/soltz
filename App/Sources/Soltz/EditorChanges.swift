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
    static func text(_ side: Side, _ line: Int, theme: EditorTheme, font: NSFont, word: NSColor) -> AttributedString {
        Self.text(side.lines[line], side.marks.indices.contains(line) ? side.marks[line] : [], theme: theme, font: font,
                  words: side.words[line] ?? [], word: word)
    }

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
            let font = EditorPalette.font(page.font), theme = EditorPalette.theme(dark: scheme == .dark)
            VStack(spacing: 0) { // one view: two would each be given the pane's height
            if !page.comments.isEmpty { commentBar }
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(paths, id: \.self) { path in
                            header(path).id(path)
                            if !folded.contains(path) {
                                if let diff = page.diffs[path] {
                                    if diff.rows.isEmpty { note("No text changes to show.") }
                                    // Rows of every file are in the one stack: each is known by its file too.
                                    ForEach(Array(diff.shown.rangeView), id: \.lowerBound) { run in
                                        // Too narrow for two columns, it is one: of each change the old lines, then the new.
                                        ForEach(narrow ? FileDiff.unified(diff.rows, run).map { Line(path: path, index: $0.index, old: $0.old) }
                                                    : run.map { Line(path: path, index: $0) }) { line in
                                            let index = line.index
                                            DiffRow(diff: diff, index: index, run: run, font: font, theme: theme, only: line.old,
                                                    comment: { page.comment(on: path, line: $0) }) { above in
                                                page.reveal(path, beside: index, above: above)
                                            }
                                            if line.old != true, let new = diff.rows[index].new {
                                                ForEach(page.comments.filter { $0.path == path && $0.line == new }) { CommentRow(page: page, id: $0.id) }
                                            }
                                        }
                                        Rectangle().fill(.separator).frame(height: 1).padding(.vertical, 3)
                                    }
                                    .id(path + "\0rows")
                                } else {
                                    note("Reading the changes…").task { await page.loadDiff(path) }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                // The file that was shown is where the changes open.
                .onAppear { page.current.map { reader.scrollTo($0, anchor: .top) } }
                .onGeometryChange(for: Bool.self) { $0.size.width < FileDiff.split } action: { narrow = $0 }
            }
            }
        }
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

    private struct Line: Identifiable {
        let path: String
        let index: Int
        /// In one column: the row's old line alone, or its new. Nil is the row whole, side by side.
        var old: Bool?
        var id: String { "\(path)\0\(index)\0\(old.map { $0 ? "old" : "new" } ?? "")" }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.chromeRegular).foregroundStyle(.secondary).padding(.horizontal, 26).padding(.vertical, 6)
    }

    /// A file's name with its folder, how many lines came and went, and the way to the file itself.
    private func header(_ path: String) -> some View {
        let relative = EditorPane.relative(path, to: page.root) as NSString, diff = page.diffs[path], isFolded = folded.contains(path)
        return HStack(spacing: 6) {
            Button(isFolded ? "Show" : "Hide", systemImage: isFolded ? "chevron.right" : "chevron.down") {
                if folded.remove(path) == nil { folded.insert(path) }
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary).frame(width: 14)
            Text(relative.lastPathComponent).font(Theme.bodyStrong).foregroundStyle(page.changes?[path]?.color ?? .primary).lineLimit(1)
            Text(relative.deletingLastPathComponent).font(Theme.body).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 4)
            if let diff {
                Text("+\(diff.added)").foregroundStyle(.green)
                Text("−\(diff.removed)").foregroundStyle(.red)
            }
            if page.changes?[path] != .deleted {
                Button("Open File") { page.open(path, keep: true) }.buttonStyle(Pill(height: 20, font: Theme.chrome))
            }
        }
        .font(Theme.body.monospacedDigit())
        .padding(.horizontal, 6)
        .frame(height: 30)
        .contentShape(.rect)
    }
}

/// A row of a diff: the old line and the new, each with its number, on red and green where they differ.
private struct DiffRow: View {
    let diff: FileDiff
    let index: Int
    /// The run of rows in sight this one is in: at its ends are the arrows to more of the file.
    let run: Range<Int>
    let font: NSFont
    let theme: EditorTheme
    /// One side alone, for the diff in one column: the old line, or the new.
    var only: Bool?
    /// A click on a new line's number begins a comment on it.
    let comment: (_ line: Int) -> Void
    let reveal: (_ above: Bool) -> Void
    /// The pointer has moved over it: its text can be selected. Text that can be takes five times a plain one's time
    /// to lay out, and with every row's so a scroll's step was 20 to 57 ms. A row that only passes under a pointer
    /// standing still, in a scroll, stays plain.
    @ViewState private var touched = false

    var body: some View {
        let row = diff.rows[index]
        Group {
            if let only {
                side(only ? diff.old : diff.new, only ? row.old : row.new, row.changed, only ? .red : .green, commented: !only)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    side(diff.old, row.old, row.changed, .red)
                    Rectangle().fill(.separator).frame(width: 1)
                    side(diff.new, row.new, row.changed, .green, commented: true)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onContinuousHover { if case .active = $0, !touched, NSApp.currentEvent?.type != .scrollWheel { touched = true } }
    }

    private func side(_ side: FileDiff.Side, _ line: Int?, _ changed: Bool, _ color: Color, commented: Bool = false) -> some View {
        let digits = CGFloat(String(max(diff.old.lines.count, diff.new.lines.count)).count)
        let above = index == run.lowerBound && index > 0, below = index == run.upperBound - 1 && index < diff.rows.count - 1
        return HStack(alignment: .top, spacing: 0) {
            Color.clear.frame(width: 18, height: font.pointSize * 1.3).overlay {
                if above || below {
                    Button(above ? "Show More Above" : "Show More Below", systemImage: above ? "arrow.up.to.line" : "arrow.down.to.line") { reveal(above) }
                        .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
                }
            }
            Text(line.map { "\($0 + 1)" } ?? "").font(Font(font)).foregroundStyle(changed && line != nil ? .secondary : .tertiary)
                .frame(width: digits * font.maximumAdvancement.width, alignment: .trailing)
                .contentShape(.rect)
                .onTapGesture { if commented, let line { comment(line) } }
                .help(commented && line != nil ? "Comment on this line for the agent" : "")
            if let line {
                let text = Text(FileDiff.text(side, line, theme: theme, font: font, word: NSColor(color).withAlphaComponent(0.35)))
                Group { if touched { text.textSelection(.enabled) } else { text } }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Color.clear.frame(maxWidth: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        // A line taken out or put in is on its colour; the side that has no line for it is filled, faintly.
        .background(changed ? (line == nil ? AnyShapeStyle(.fill.quaternary) : AnyShapeStyle(color.opacity(0.16))) : AnyShapeStyle(.clear))
        .overlay(alignment: .leading) { if changed, line != nil { Rectangle().fill(color.opacity(0.7)).frame(width: 2) } }
    }
}

/// A comment being written under the line it is on, in the new text's column.
private struct CommentRow: View {
    let page: EditorPage
    let id: UUID
    @FocusState private var typing: Bool

    var body: some View {
        if let index = page.comments.firstIndex(where: { $0.id == id }) {
            HStack(spacing: 6) {
                Image(systemName: "text.bubble").font(Theme.chromeRegular).foregroundStyle(.secondary)
                TextField("Comment", text: Binding(get: { page.comments.first { $0.id == id }?.text ?? "" },
                                                   set: { text in page.comments.firstIndex { $0.id == id }.map { page.comments[$0].text = text } }),
                          prompt: Text("Say what the agent should change here"), axis: .vertical)
                    .textFieldStyle(.plain).font(Theme.body).focused($typing)
                Button("Remove", systemImage: "xmark") { page.comments.removeAll { $0.id == id } }
                    .labelStyle(.iconOnly).buttonStyle(PaneButton())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
            .padding(.horizontal, 26)
            .padding(.vertical, 3)
            .onAppear { if page.comments[index].text.isEmpty { typing = true } }
        }
    }
}
