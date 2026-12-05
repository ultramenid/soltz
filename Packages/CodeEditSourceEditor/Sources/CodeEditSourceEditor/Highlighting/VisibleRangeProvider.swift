//
//  VisibleRangeProvider.swift
//  CodeEditSourceEditor
//
//  Created by Khan Winter on 10/13/24.
//

import AppKit
import CodeEditTextView

@MainActor
protocol VisibleRangeProviderDelegate: AnyObject {
    func visibleSetDidUpdate(_ newIndices: IndexSet)
}

/// Provides information to ``HighlightProviderState``s about what text is visible in the editor. Keeps it's contents
/// in sync with a text view and notifies listeners about changes so highlights can be applied to newly visible indices.
@MainActor
class VisibleRangeProvider {
    private weak var textView: TextView?
    private weak var minimapView: MinimapView?
    weak var delegate: VisibleRangeProviderDelegate?

    var documentRange: NSRange {
        textView?.documentRange ?? .notFound
    }

    /// The set of visible indexes in the text view
    lazy var visibleSet: IndexSet = {
        return IndexSet(integersIn: textView?.visibleTextRange ?? NSRange())
    }()

    init(textView: TextView, minimapView: MinimapView?) {
        self.textView = textView
        self.minimapView = minimapView

        if let scrollView = textView.enclosingScrollView {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(visibleTextChanged),
                name: NSView.frameDidChangeNotification,
                object: scrollView
            )

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(visibleTextChanged),
                name: NSView.boundsDidChangeNotification,
                object: scrollView.contentView
            )
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(visibleTextChanged),
            name: NSView.frameDidChangeNotification,
            object: textView
        )
    }

    /// Updates the view to highlight newly visible text when the textview is scrolled or bounds change.
    @objc func visibleTextChanged() {
        guard let textViewVisibleRange = textView.flatMap(Self.ahead) ?? textView?.visibleTextRange else {
            return
        }
        var visibleSet = IndexSet(integersIn: textViewVisibleRange)
        if !(minimapView?.isHidden ?? true), let minimapVisibleRange = minimapView?.visibleTextRange {
            visibleSet.formUnion(IndexSet(integersIn: minimapVisibleRange))
        }
        self.visibleSet = visibleSet
        delegate?.visibleSetDidUpdate(visibleSet)
    }

    /// Soltz: the text on screen and a screen's height of it above and below, so a line is coloured before it is
    /// scrolled in, widened to whole blocks of `block` characters, so a scroll asks for more only as it crosses into
    /// the next block. Coloured as it came in, each line was laid out and drawn twice, plain then coloured, and every
    /// step of a scroll asked tree-sitter for the line or two it brought, some 2 ms each whatever their length.
    private static func ahead(_ textView: TextView) -> NSRange? {
        guard let layout = textView.layoutManager else { return nil }
        let rect = textView.visibleRect
        guard rect.height > 0,
              let first = layout.textLineForPosition(max(rect.minY - rect.height, 0)),
              let last = layout.textLineForPosition(min(rect.maxY + rect.height, layout.estimatedHeight())) else { return nil }
        let lower = first.range.location / block * block
        let upper = min((last.range.upperBound + block - 1) / block * block, textView.documentRange.length)
        return NSRange(location: lower, length: max(upper - lower, 0))
    }

    private static let block = 8192

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
}
