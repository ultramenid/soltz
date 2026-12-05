//
//  TextView+CopyPaste.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 8/21/23.
//

import AppKit

extension TextView {
    @objc open func copy(_ sender: AnyObject) {
        copy(to: .general)
    }

    @objc open func paste(_ sender: AnyObject) {
        paste(from: .general)
    }

    @objc open func cut(_ sender: AnyObject) {
        cut(to: .general)
    }

    @objc open func delete(_ sender: AnyObject) {
        deleteBackward(sender)
    }

    // Soltz: as VS Code does. What is selected is copied, one piece a selection joined by line ends, as one string:
    // one pasteboard item a selection was read by paste as the first alone. With every selection empty, each
    // cursor's whole line is, with its line end; with some empty and some not, only the ones not empty.
    /// The ranges copy and cut take, in the order of the text, and whether they are whole lines.
    func clipRanges() -> (ranges: [NSRange], lines: Bool) {
        let selected = selectionManager.textSelections.map(\.range).sorted { $0.location < $1.location }
        let ranges = selected.filter { !$0.isEmpty }
        guard ranges.isEmpty else { return (ranges, false) }
        let string = textStorage.string as NSString
        let lines = Set(selected.map { string.lineRange(for: NSRange(location: $0.location, length: 0)) })
        return (lines.filter { !$0.isEmpty }.sorted { $0.location < $1.location }, true)
    }

    func copy(to pasteboard: NSPasteboard) {
        let (ranges, lines) = clipRanges()
        guard !ranges.isEmpty else { return }
        let string = textStorage.string as NSString
        let ending = layoutManager.detectedLineEnding.rawValue
        let pieces = ranges.map { string.substring(with: $0) }
        // A whole line keeps its own end; the file's last has none, and is given one so it pastes as a line.
        let text = lines
            ? pieces.map { $0.last?.isNewline == true ? $0 : $0 + ending }.joined()
            : pieces.joined(separator: "\n")
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func cut(to pasteboard: NSPasteboard) {
        copy(to: pasteboard)
        // Soltz: what was copied is what goes: an empty cursor's line, never the character before it.
        let ranges = clipRanges().ranges
        guard !ranges.isEmpty else { return }
        replaceCharacters(in: ranges, with: "")
    }

    func paste(from pasteboard: NSPasteboard) {
        guard let text = pasteboard.string(forType: .string) else { return }
        // Soltz: as many lines as cursors, a line a cursor (VS Code's multiCursorPaste "spread"); a line end at the
        // text's end is the last line's own, not one more line.
        let count = selectionManager.textSelections.count
        if count > 1 {
            var trimmed = Substring(text)
            if trimmed.last?.isNewline == true { trimmed.removeLast() }
            let lines = trimmed.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
            if lines.count == count {
                insertMultipleString(lines)
                return
            }
        }
        insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
}
