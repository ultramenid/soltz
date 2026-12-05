//
//  LineFoldRibbonView+Draw.swift
//  CodeEditSourceEditor
//
//  Created by Khan Winter on 5/8/25.
//  Soltz: drawn as a Mac editor's (Xcode's, Zed's) fold control, not a ribbon of nested bars: a chevron on a fold's
//  first line while the pointer is over the gutter, a collapsed fold's always, and a hairline down the fold under the
//  pointer. Nothing else, so at rest it draws nothing.
//

import AppKit
import CodeEditTextView

extension LineFoldRibbonView {
    override func draw(_ dirtyRect: NSRect) {
        guard let layoutManager = model?.controller?.textView.layoutManager,
              let rangeStart = layoutManager.textLineForPosition(dirtyRect.minY),
              let rangeEnd = layoutManager.textLineForPosition(dirtyRect.maxY) else {
            return
        }
        let hovered = hoveringFold.fold
        // The fold under the pointer: a hairline from under its chevron to its last line.
        if let hovered, let start = layoutManager.textLineForOffset(hovered.range.lowerBound),
           let end = layoutManager.textLineForOffset(hovered.range.upperBound), end.index > start.index {
            let line = NSRect(x: (bounds.width / 2).rounded(.down), y: start.yPos + start.height,
                              width: 1, height: end.yPos + end.height - start.yPos - start.height - 2)
            NSColor.tertiaryLabelColor.setFill()
            line.intersection(dirtyRect).fill()
        }
        var drawn = Set<Int>()
        for fold in model?.getFolds(in: rangeStart.range.location..<rangeEnd.range.upperBound) ?? [] {
            guard fold.isCollapsed || gutterHovered,
                  let start = layoutManager.textLineForOffset(fold.range.lowerBound),
                  drawn.insert(start.index).inserted else { continue }
            let strong = fold.isCollapsed || hovered?.isHoveringEqual(fold) == true
            drawChevron(open: !fold.isCollapsed, centerY: start.yPos + start.height / 2,
                        color: strong ? .labelColor : .secondaryLabelColor)
        }
    }

    /// `chevron.down` for an open fold, `chevron.right` for a collapsed one, the system's symbol at the gutter's size.
    private func drawChevron(open: Bool, centerY: CGFloat, color: NSColor) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 8, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        guard let symbol = NSImage(systemSymbolName: open ? "chevron.down" : "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) else { return }
        let size = symbol.size
        symbol.draw(in: NSRect(x: ((bounds.width - size.width) / 2).rounded(), y: (centerY - size.height / 2).rounded(),
                               width: size.width, height: size.height))
    }
}
