//
//  LineFoldRibbonView.swift
//  CodeEditSourceEditor
//
//  Created by Khan Winter on 5/6/25.
//

import Foundation
import AppKit
import CodeEditTextView

/// Displays the code folding ribbon in the ``GutterView``.
///
/// This view draws its contents manually. This was chosen over managing views on a per-fold basis, which would come
/// with needing to manage view reuse and positioning. Drawing allows this view to draw only what macOS requests, and
/// ends up being extremely efficient. This does mean that animations have to be done manually with a timer.
/// Re: the `hoveredFold` property.
class LineFoldRibbonView: NSView {
    struct HoverAnimationDetails: Equatable {
        var fold: FoldRange?
        var progress: CGFloat = 0.0

        static let empty = HoverAnimationDetails()
    }

    /// Soltz: room for a chevron (`LineFoldRibbonView+Draw.swift`).
    static let width: CGFloat = 12.0

    var model: LineFoldModel?

    @Invalidating(.display)
    var hoveringFold: HoverAnimationDetails = .empty

    /// Soltz: the pointer is over the gutter, so every fold's chevron shows (`GutterView.mouseEntered`).
    @Invalidating(.display)
    var gutterHovered = false

    override public var isFlipped: Bool {
        true
    }

    init(controller: TextViewController) {
        super.init(frame: .zero)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        clipsToBounds = false
        self.model = LineFoldModel(
            controller: controller,
            foldView: self
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override public func resetCursorRects() {
        // Don't use an iBeam in this view
        addCursorRect(bounds, cursor: .arrow)
    }

    // MARK: - Hover

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        self.mouseMoved(with: event)
    }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        let clickPoint = convert(event.locationInWindow, from: nil)
        guard let layoutManager = model?.controller?.textView.layoutManager,
              event.type == .leftMouseDown,
              let lineNumber = layoutManager.textLineForPosition(clickPoint.y)?.index,
              let fold = model?.getCachedFoldAt(lineNumber: lineNumber),
              let firstLineInFold = layoutManager.textLineForOffset(fold.range.lowerBound) else {
            super.mouseDown(with: event)
            return
        }

        if let attachment = findAttachmentFor(fold: fold, firstLineRange: firstLineInFold.range) {
            layoutManager.attachments.remove(atOffset: attachment.range.location)
        } else {
            let charWidth = model?.controller?.font.charWidth ?? 1.0
            let placeholder = LineFoldPlaceholder(delegate: model, fold: fold, charWidth: charWidth)
            layoutManager.attachments.add(placeholder, for: NSRange(fold.range))
        }

        model?.foldCache.toggleCollapse(forFold: fold)
        model?.controller?.textView.needsLayout = true
        model?.controller?.gutterView.needsDisplay = true
        mouseMoved(with: event)
    }

    private func findAttachmentFor(fold: FoldRange, firstLineRange: NSRange) -> AnyTextAttachment? {
        model?.controller?.textView?.layoutManager.attachments
            .getAttachmentsStartingIn(NSRange(fold.range))
            .filter({
                $0.attachment is LineFoldPlaceholder && firstLineRange.contains($0.range.location)
            }).first
    }

    override func mouseMoved(with event: NSEvent) {
        defer {
            super.mouseMoved(with: event)
        }

        let pointInView = convert(event.locationInWindow, from: nil)
        guard let lineNumber = model?.controller?.textView.layoutManager.textLineForPosition(pointInView.y)?.index,
              let fold = model?.getCachedFoldAt(lineNumber: lineNumber),
              !fold.isCollapsed else {
            clearHoveredFold()
            return
        }

        guard fold.range != hoveringFold.fold?.range else {
            return
        }

        setHoveredFold(fold: fold)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        clearHoveredFold()
    }

    /// Clears the current hovered fold. Does not animate.
    func clearHoveredFold() {
        hoveringFold = .empty
        model?.clearEmphasis()
    }

    /// Set the current hovered fold. This method determines when an animation is required and will facilitate it.
    /// - Parameter fold: The fold to set as the current hovered fold.
    func setHoveredFold(fold: FoldRange) {
        // Soltz: no brackets emphasised; the fold's hairline shows its lines.
        // Soltz: shown at once, no timer at 60 a second for a fade.
        hoveringFold = HoverAnimationDetails(fold: fold, progress: 1.0)
    }
}
