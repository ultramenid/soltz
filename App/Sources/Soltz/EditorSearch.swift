// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CodeEditSourceEditor
import SwiftUI

/// The quick open's field, in the editor's bar (⌘P): what is typed is looked for in the files' names. The arrows pick
/// a file, Return opens it, Escape puts the field away.
struct EditorSearchField: View {
    let page: EditorPage
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "doc.text.magnifyingglass").foregroundStyle(.secondary)
            TextField("Open a File", text: Binding(get: { page.search?.text ?? "" }, set: { page.look(for: $0) }),
                      prompt: Text("Open a file by its name"))
                .textFieldStyle(.plain)
                .font(Font(EditorPalette.font(page.font)))
                .focused($focused)
                .onSubmit { page.choose() }
                .onKeyPress(.escape) {
                    page.endSearch()
                    return .handled
                }
                .onKeyPress(.downArrow) { pick(1) }
                .onKeyPress(.upArrow) { pick(-1) }
        }
        .padding(.horizontal, 6)
        .frame(width: EditorSearchResults.width - 34)
        .onAppear { focused = true }
    }

    private func pick(_ step: Int) -> KeyPress.Result {
        guard let search = page.search, !search.files.isEmpty else { return .ignored }
        page.search?.picked = (search.picked + step + search.files.count) % search.files.count
        return .handled
    }
}

/// The files the quick open found, in a card over the bar.
struct EditorSearchResults: View {
    let page: EditorPage

    static let width: CGFloat = 420

    var body: some View {
        if let search = page.search, !search.text.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if search.files.isEmpty {
                    Text("No file is named so.").font(Theme.chromeRegular).foregroundStyle(.secondary).padding(8)
                }
                ForEach(Array(search.files.enumerated()), id: \.offset) { index, path in
                    let name = (path as NSString).lastPathComponent
                    HStack(spacing: 6) {
                        Image(systemName: FileIcon.symbol(for: name, folder: false, open: false)).font(Theme.body).foregroundStyle(.secondary).frame(width: 16)
                        CodeText(name, EditorPalette.font(page.font)).layoutPriority(1)
                        CodeText((path as NSString).deletingLastPathComponent, EditorPalette.font(page.font), .secondaryLabelColor)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .frame(minHeight: 22)
                    .clipped()
                    .background { if search.picked == index { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.tint.opacity(0.15)) } }
                    .contentShape(.rect)
                    .onTapGesture { page.choose(index) }
                    .accessibilityAddTraits(search.picked == index ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(6)
            .frame(width: Self.width, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: Theme.paneRadius, style: .continuous))
            .transition(Theme.arrival)
        }
    }
}

/// The Find view, in the file's place (⇧⌘F): the text to find over what was found, each file under its name with the
/// lines that have the text and two round each, numbered and coloured as the file is, as Zed's project search has
/// them. Return goes to the next line found and ⇧Return to the one before, ⌘Return opens the file at it, as a click
/// on a line does; Escape is back to the file.
struct EditorFindView: View {
    let page: EditorPage
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @ViewState private var folded: Set<String> = []

    var body: some View {
        let find = page.finding
        let font = EditorPalette.font(page.font), theme = EditorPalette.theme(dark: scheme == .dark), expression = find.expression
        let at = find.hits.indices.contains(find.picked) ? find.hits[find.picked] : nil
        // One gutter for every file, as wide as the longest number in it.
        let digits = CGFloat(String(find.files.compactMap(\.rows.last?.line).max() ?? 1).count)
        VStack(spacing: 0) { // one view: two would each be given the pane's height
            field(find)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if find.files.isEmpty { note(find) }
                        ForEach(find.files) { file in
                            header(file)
                            if !folded.contains(file.path) {
                                // Rows of every file are in the one stack: each is known by its file too.
                                ForEach(Array(file.rows.enumerated()), id: \.offset) { index, row in
                                    if row.begins { Rectangle().fill(.separator).frame(height: 1).padding(.vertical, 6) }
                                    line(row, file.marks.indices.contains(index) ? file.marks[index] : [], digits: digits, font: font, theme: theme,
                                         expression: expression, picked: row.hit && at?.path == file.path && at?.line == row.line)
                                        .onTapGesture { if row.hit { page.openFound(file.path, line: row.line) } }
                                        .id(Self.id(file.path, row.line))
                                }
                                .id(file.path + "\0rows")
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: find.picked) {
                    let hits = page.finding.hits, picked = page.finding.picked
                    if hits.indices.contains(picked) { reader.scrollTo(Self.id(hits[picked].path, hits[picked].line), anchor: .center) }
                }
            }
        }
        .onAppear { focused = true }
        .onChange(of: find.asked) { focused = true }
    }

    private static func id(_ path: String, _ line: Int) -> String { "\(path)\0\(line)" }

    /// The text to find, how it is read, and where among the lines found the arrows are.
    private func field(_ find: EditorFind) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Find", text: Binding(get: { page.finding.text }, set: { page.find($0) }), prompt: Text("Find in the folder’s files"))
                .textFieldStyle(.plain)
                .font(Font(EditorPalette.font(page.font)))
                .focused($focused)
                .onSubmit {
                    if NSEvent.modifierFlags.contains(.command) { page.openFound() } else { page.stepFind(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
                    focused = true
                }
                .onKeyPress(.escape) {
                    page.endFind()
                    return .handled
                }
            way("Aa", "Match Case", \.matchesCase)
            way("wd", "Whole Word", \.wholeWord)
            way(".*", "Pattern (a regular expression)", \.pattern)
            Button("Line Found Before", systemImage: "chevron.left") { page.stepFind(-1) }.help("Before (⇧Return)")
            Button("Next Line Found", systemImage: "chevron.right") { page.stepFind(1) }.help("Next (Return)")
            Text(verbatim: find.hits.isEmpty ? (find.looking ? "…" : "0") : "\(find.picked + 1)/\(find.hits.count)")
                .font(Theme.chrome.monospacedDigit()).foregroundStyle(.secondary).fixedSize().padding(.horizontal, 4)
            Button("Back to the File", systemImage: "xmark") { page.endFind() }.help("Back to the File (Escape)")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(PaneButton())
        .font(Theme.chrome)
        .padding(.horizontal, 8)
        .frame(height: 30)
        .background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }

    /// A way the text is read, on or off.
    private func way(_ label: String, _ help: String, _ way: WritableKeyPath<EditorFind, Bool>) -> some View {
        let on = page.finding[keyPath: way]
        return Button {
            page.finding[keyPath: way].toggle()
            page.find()
        } label: {
            Text(verbatim: label).font(Theme.chromeStrong).foregroundStyle(on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 22, height: Theme.paneButton)
                .background { if on { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.tint.opacity(0.15)) } }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func note(_ find: EditorFind) -> some View {
        let text = find.text.count < EditorFind.least ? "Type what to find in this folder’s files."
            : find.looking ? "Looking…"
            : find.unasked ? "Text is found with git, and this folder is in no repository it can be asked about."
            : "Nothing found."
        return Text(text).font(Theme.chromeRegular).foregroundStyle(.secondary).padding(.horizontal, 26).padding(.vertical, 8)
    }

    /// A file's name with its folder, and the way to the file itself.
    private func header(_ file: EditorFind.File) -> some View {
        let path = file.path as NSString, isFolded = folded.contains(file.path)
        return HStack(spacing: 6) {
            Button(isFolded ? "Show" : "Hide", systemImage: isFolded ? "chevron.right" : "chevron.down") {
                if folded.remove(file.path) == nil { folded.insert(file.path) }
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary).frame(width: 14)
            CodeText(path.lastPathComponent, EditorPalette.font(page.font)).layoutPriority(1)
            CodeText(path.deletingLastPathComponent, EditorPalette.font(page.font), .secondaryLabelColor)
            Spacer(minLength: 4)
            Button("Open File") { page.open(page.root + "/" + file.path, keep: true) }.buttonStyle(Pill(height: 20, font: Theme.chrome))
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 30)
        .clipped()
        .background(.fill.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 4)
        .padding(.top, 6)
        .padding(.bottom, 2)
    }

    /// A line with its number, coloured as its file is; in one that has the text, the text is marked.
    private func line(_ row: EditorFind.Row, _ marks: [FileDiff.Mark], digits: CGFloat, font: NSFont, theme: EditorTheme,
                      expression: NSRegularExpression?, picked: Bool) -> some View {
        let found = row.hit ? expression?.matches(in: row.text, range: NSRange(location: 0, length: row.text.utf16.count)).map(\.range) ?? [] : []
        return HStack(alignment: .top, spacing: 0) {
            CodeText(String(row.line), font, row.hit ? .labelColor : .secondaryLabelColor, lineHeight: page.font.lineHeight)
                .frame(width: 26 + digits * font.maximumAdvancement.width, alignment: .trailing)
            CodeText(FileDiff.drawn(row.text, marks, theme: theme, font: font, words: found, word: NSColor.controlAccentColor.withAlphaComponent(0.4)),
                     lineHeight: page.font.lineHeight)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(picked ? AnyShapeStyle(.tint.opacity(0.1)) : AnyShapeStyle(.clear))
        .contentShape(.rect)
        .help(row.hit ? "Open the file at this line" : "")
    }
}

/// The name of a text with no file yet, asked in the bar when it is saved (⌘S): a file of the folder, new.
struct EditorNameField: View {
    let page: EditorPage
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: "Save as  \((page.root as NSString).lastPathComponent)/").foregroundStyle(.secondary).lineLimit(1).fixedSize()
            TextField("Name", text: Binding(get: { page.naming ?? "" }, set: { page.naming = $0 }), prompt: Text("name.txt"))
                .textFieldStyle(.plain)
                .font(Theme.body)
                .focused($focused)
                .frame(width: Theme.fieldWidth)
                .onSubmit { Task { await page.saveNew(as: page.naming ?? "") } }
                .onKeyPress(.escape) {
                    page.naming = nil
                    page.focus()
                    return .handled
                }
        }
        .padding(.horizontal, 6)
        .onAppear { focused = true }
    }
}

/// Text drawn as the terminal draws its own: in its font, at its line height and without font smoothing, which
/// makes the same font read heavier (SwiftUI's `Text` is always smoothed). Long text wraps at the width it is given.
struct CodeText: NSViewRepresentable {
    let text: NSAttributedString

    init(_ text: NSAttributedString, lineHeight: Double = 1) {
        let spaced = NSMutableAttributedString(attributedString: text), style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeight
        spaced.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: spaced.length))
        self.text = spaced
    }

    init(_ text: String, _ font: NSFont, _ color: NSColor = .labelColor, lineHeight: Double = 1) {
        self.init(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]), lineHeight: lineHeight)
    }

    func makeNSView(context _: Context) -> Drawn { Drawn() }

    func updateNSView(_ view: Drawn, context _: Context) {
        guard view.text != text else { return }
        view.text = text
        view.needsDisplay = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: Drawn, context _: Context) -> CGSize? {
        let width = proposal.width.map { $0.isFinite && $0 > 0 ? $0 : .greatestFiniteMagnitude } ?? .greatestFiniteMagnitude
        let size = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    final class Drawn: NSView {
        var text = NSAttributedString()
        override var isFlipped: Bool { true }
        /// A click is the row's it is in.
        override func hitTest(_: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

        override func draw(_: NSRect) {
            NSGraphicsContext.current?.cgContext.setShouldSmoothFonts(false)
            text.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }
}
