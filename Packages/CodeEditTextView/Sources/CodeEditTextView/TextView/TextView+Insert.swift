//
//  TextView+Insert.swift
//  CodeEditTextView
//
//  Created by Khan Winter on 9/3/23.
//

import AppKit

extension TextView {
    override public func insertNewline(_ sender: Any?) {
        var attachments: [AnyTextAttachment] = selectionManager.textSelections.compactMap({ selection in
            let content = layoutManager.contentRun(at: selection.range.location)
            if case let .attachment(attachment) = content?.data, attachment.range == selection.range {
                return attachment
            }
            return nil
        })

        if !attachments.isEmpty {
            for attachment in attachments.sorted(by: { $0.range.location > $1.range.location }) {
                performAttachmentAction(attachment: attachment)
            }
            return
        }

        insertText(layoutManager.detectedLineEnding.rawValue)
    }

    override public func insertTab(_ sender: Any?) {
        insertText("\t")
    }

    override public func yank(_ sender: Any?) {
        let strings = KillRing.shared.yank()
        insertMultipleString(strings)
    }

    /// Not documented or in any headers, but required if kill ring size > 1.
    /// From Cocoa docs: "note that yankAndSelect: is not listed in any headers"
    @objc func yankAndSelect(_ sender: Any?) {
        let strings = KillRing.shared.yankAndSelect()
        insertMultipleString(strings)
    }

    func insertMultipleString(_ strings: [String]) {
        // Soltz: in the order of the text, so replacing from the end leaves the ranges before it where they were.
        let selectedRanges = selectionManager.textSelections.map(\.range).sorted { $0.location < $1.location }

        guard selectedRanges.count > 0 else { return }
        // Soltz: one step to undo for every range, as text typed at several cursors is (not inside a group someone
        // else holds: ending it would end theirs).
        let grouping = selectedRanges.count > 1 && _undoManager?.isGrouping == false
        if grouping { _undoManager?.beginUndoGrouping() }
        defer { if grouping { _undoManager?.endUndoGrouping() } }

        for idx in (0..<selectedRanges.count).reversed() {
            guard idx < strings.count else { break }
            let range = selectedRanges[idx]

            if idx == selectedRanges.count - 1 && idx != strings.count - 1 {
                // Last range, still have strings remaining. Concatenate them.
                let remainingString = strings[idx..<strings.count].joined(separator: "\n")
                replaceCharacters(in: range, with: remainingString)
            } else {
                replaceCharacters(in: range, with: strings[idx])
            }
        }
    }
}
