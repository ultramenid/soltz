// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CodeEditSourceEditor
import SwiftUI

/// The quick open's card over the bar (its rows: `EditorSearchResultsCanvas`): how wide it is.
enum EditorSearchResults {
    static let width: CGFloat = 420
}

/// The Find view, in the file's place (⇧⌘F): the text to find over what was found, each file under its name with the
/// lines that have the text and two round each, numbered and coloured as the file is, as Zed's project search has
/// them. Return goes to the next line found and ⇧Return to the one before, ⌘Return opens the file at it, as a click
/// on a line does; Escape is back to the file.
struct EditorFindView: View {
    let page: EditorPage
    @Environment(\.colorScheme) private var scheme
    @ViewState private var folded: Set<String> = []

    var body: some View {
        let find = page.finding
        VStack(spacing: 0) { // one view: two would each be given the pane's height
            // The field and its buttons on the canvas; with nothing found, what is said instead under them.
            EditorFieldStrip.find(page)
            if !find.files.isEmpty {
                EditorFindCanvas(page: page, find: find, dark: scheme == .dark, folded: folded) { path in
                    if folded.remove(path) == nil { folded.insert(path) }
                }
            }
        }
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
        Self.size(of: text, width: proposal.width.map { $0.isFinite && $0 > 0 ? $0 : .greatestFiniteMagnitude } ?? .greatestFiniteMagnitude)
    }

    /// The room a text takes, wrapped at `width`.
    static func size(of text: NSAttributedString, width: CGFloat = .greatestFiniteMagnitude) -> CGSize {
        let size = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    final class Drawn: NSView {
        var text = NSAttributedString()
        /// Clipped to its bounds, as views were before macOS 14: unclipped, AppKit drew every line on screen again
        /// for each step of a scroll, as its visible part was worked out anew (15,000 draws in two seconds).
        override init(frame: NSRect) {
            super.init(frame: frame)
            clipsToBounds = true
        }
        required init?(coder: NSCoder) { super.init(coder: coder) }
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
