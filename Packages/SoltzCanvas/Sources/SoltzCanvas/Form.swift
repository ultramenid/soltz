// SPDX-License-Identifier: AGPL-3.0-only
import AppKit

/// A grouped form, as SwiftUI's `.formStyle(.grouped)` lays out the cards at `.controlSize(.small)` (measured,
/// `controls-measured.md`): sections on a rounded fill (radius 12), rows parted by a line 10 points in from either side,
/// each with its label at the left and its controls at the right, a header over a section and a footer under it. A text
/// field of a row is a view over the canvas (the host's, a subview of the canvas): the form gives it its frame, right
/// aligned as the Form puts it, and draws the row under it.
@MainActor
public final class CanvasForm: Element {
    public struct Row {
        /// At the left; with `subtitle`, a second line under it (a row 50 tall).
        public var label: String?
        public var subtitle: String?
        /// At the right, left to right, `spacing` apart, their last at the row's trailing edge.
        public var accessories: [CanvasControl]
        /// A text field over the canvas: from after the label to the trailing edge, its text at the right.
        public var field: NSView?
        /// Nil, the row's own: 36 with a field or a slider (38 with ticks), 37 with a control, 50 with a subtitle.
        public var height: CGFloat?
        public var spacing: CGFloat

        public init(_ label: String? = nil, subtitle: String? = nil, accessories: [CanvasControl] = [], field: NSView? = nil,
                    height: CGFloat? = nil, spacing: CGFloat = 6) {
            (self.label, self.subtitle, self.accessories, self.field, self.height, self.spacing) = (label, subtitle, accessories, field, height, spacing)
        }
    }

    public struct Section {
        public var header: String?, footer: String?
        /// A symbol before the footer, as SwiftUI's `Label` puts one (a warning's triangle), in the footer's colour.
        public var footerSymbol: String?
        public var rows: [Row]

        public init(header: String? = nil, footer: String? = nil, footerSymbol: String? = nil, rows: [Row]) {
            (self.header, self.footer, self.footerSymbol, self.rows) = (header, footer, footerSymbol, rows)
        }

        /// How far the footer's text is from the section's edge: past its symbol, if it has one.
        @MainActor var footerIndent: CGFloat { CanvasForm.inset + (footerSymbol == nil ? 0 : CanvasForm.footerSymbolRoom) }
    }

    public var sections: [Section] {
        didSet { adopt() }
    }

    public init(_ sections: [Section] = []) {
        self.sections = sections
        super.init()
        adopt()
    }

    /// The fields the form named, which it names again when their row's label changes.
    private var namedFields = Set<ObjectIdentifier>()

    /// Its controls are its children; a control or a field with no label of its own is called by its row's, and called
    /// again by it when the row's changes.
    private func adopt() {
        for row in sections.flatMap(\.rows) {
            for control in row.accessories where control.label.isEmpty || control.labelFromRow {
                (control.label, control.labelFromRow) = (row.label ?? "", true)
            }
            for control in row.accessories where control.help == nil || control.helpFromRow { // a second line is its help
                (control.help, control.helpFromRow) = (row.subtitle, true)
            }
            if let field = row.field, let label = row.label {
                // What VoiceOver reads of a control is its cell: the view is ignored (a text field's cell is the AXTextField).
                let read: any NSAccessibilityProtocol = (field as? NSControl)?.cell ?? field
                if (read.accessibilityLabel() ?? "").isEmpty || namedFields.contains(ObjectIdentifier(field)) {
                    read.setAccessibilityLabel(label)
                    namedFields.insert(ObjectIdentifier(field))
                }
            }
        }
        children = sections.flatMap { $0.rows.flatMap(\.accessories) }
        canvas?.needsLayout = true
        setNeedsFrame()
    }

    // MARK: Layout, as measured

    /// Text 11 points: a row's label, a header, a footer.
    static let inset: CGFloat = 10, lineGap: CGFloat = 6
    /// A footer's symbol and the room after it: as wide as the 11 point symbol and a Label's gap.
    static let footerSymbolRoom: CGFloat = 18
    /// A header's line starts 24 above its section (its baseline 13 above), 30 under what is before it; a footer 10
    /// under its section, and what follows it 32 under it; sections with neither are 10 apart.
    static let headerAbove: CGFloat = 24, beforeHeader: CGFloat = 30, footerBelow: CGFloat = 10, afterFooter: CGFloat = 32, between: CGFloat = 10

    struct LaidRow {
        var rect: CGRect
        /// Its controls' centre, from the form's top.
        var center: CGFloat
    }

    struct LaidSection {
        var rect: CGRect
        var headerTop: CGFloat?, footerTop: CGFloat?
        var rows: [LaidRow]
    }

    private var laid: [LaidSection] = []

    static func height(of row: Row) -> CGFloat {
        if let height = row.height { return height }
        if row.subtitle != nil { return 50 }
        if let slider = row.accessories.lazy.compactMap({ $0 as? CanvasSlider }).first { return slider.ticks && slider.step != nil ? 38 : 36 }
        return controlHeight(of: row) ?? 36
    }

    /// A row of controls alone (no field, subtitle or slider): 37, and taller for a taller control, 27 and half the
    /// tallest (a pill of 22 is in a row of 38), as SwiftUI's grouped form sizes it. Nil for any other row.
    static func controlHeight(of row: Row) -> CGFloat? {
        guard row.subtitle == nil, row.field == nil, !row.accessories.isEmpty else { return nil }
        let tallest = row.accessories.map(\.size.height).max() ?? 0
        return max(37, (27 + tallest / 2).rounded(.up))
    }

    /// Where a row's controls are centred, down from its top: a row of controls alone, or of a title and a subtitle, 17
    /// under its top (a 20 point control 7 under it), a slider in the middle of its 36 (17 with ticks, over them), the rest in the middle.
    static func center(of row: Row, height: CGFloat) -> CGFloat {
        if row.subtitle == nil, row.field == nil, let slider = row.accessories.lazy.compactMap({ $0 as? CanvasSlider }).first {
            return slider.ticks && slider.step != nil ? height / 2 - 2 : height / 2
        }
        // A row of two lines has its controls by its title, as SwiftUI's form puts a switch beside a label and its
        // subtitle (Settings' Check for Updates: the switch 7 under the row's top, not in its middle).
        if row.subtitle != nil, row.field == nil { return 17 }
        return controlHeight(of: row) == height ? 17 : height / 2
    }

    private func footerText(_ section: Section, width: CGFloat) -> TextLayout {
        ControlLook.text(section.footer ?? "", color: .secondaryLabelColor, width: max(width - section.footerIndent - Self.inset, 1))
    }

    private func layout(in rect: CGRect) -> [LaidSection] {
        var y = rect.minY, result: [LaidSection] = []
        for (index, section) in sections.enumerated() {
            let previous = index > 0 ? sections[index - 1] : nil
            var headerTop: CGFloat?
            if section.header != nil {
                if previous != nil { y += Self.beforeHeader }
                headerTop = y
                y += Self.headerAbove
            } else if let previous {
                y += previous.footer != nil ? Self.afterFooter : Self.between
            }
            let top = y
            var rows: [LaidRow] = []
            for (number, row) in section.rows.enumerated() {
                if number > 0 { y += 1 } // the line between
                let height = Self.height(of: row)
                rows.append(LaidRow(rect: CGRect(x: rect.minX, y: y, width: rect.width, height: height), center: y + Self.center(of: row, height: height)))
                y += height
            }
            var laidSection = LaidSection(rect: CGRect(x: rect.minX, y: top, width: rect.width, height: y - top), headerTop: headerTop, rows: rows)
            if section.footer != nil {
                laidSection.footerTop = y + Self.footerBelow
                y += Self.footerBelow + footerText(section, width: rect.width).size.height
            }
            result.append(laidSection)
        }
        return result
    }

    /// How tall it is `width` wide: what a card is sized by.
    public func height(forWidth width: CGFloat) -> CGFloat {
        let laid = layout(in: CGRect(x: 0, y: 0, width: width, height: 0))
        guard let last = laid.last, let lastSection = sections.last else { return 0 }
        if lastSection.footer != nil, let top = last.footerTop { return top + footerText(lastSection, width: width).size.height }
        return last.rect.maxY
    }

    /// Row `row` of section `section`, where it is now.
    public func rect(ofRow row: Int, inSection section: Int) -> CGRect {
        laid.indices.contains(section) && laid[section].rows.indices.contains(row) ? laid[section].rows[row].rect : .zero
    }

    public override func place(in rect: CGRect) {
        frame = rect
        laid = layout(in: rect)
        for (section, laidSection) in zip(sections, laid) {
            for (row, laidRow) in zip(section.rows, laidSection.rows) {
                var x = laidRow.rect.maxX - Self.inset
                for control in row.accessories.reversed() {
                    let size = control.size
                    control.place(in: CGRect(x: x - size.width, y: (laidRow.center - size.height / 2).rounded(.down), width: size.width, height: size.height))
                    x -= size.width + (control.spacingBefore ?? row.spacing)
                }
                if let field = row.field {
                    let labelEnd = row.label.map { laidRow.rect.minX + Self.inset + ControlLook.text($0).size.width + 12 } ?? laidRow.rect.minX + Self.inset
                    // Its text's right edge on the trailing edge: a borderless field insets its text 2 points.
                    let fieldRect = CGRect(x: labelEnd, y: laidRow.center - 8, width: x + 2 - labelEnd, height: 16)
                    field.frame = canvas.map { $0.convert(fieldRect, to: field.superview) } ?? fieldRect
                }
            }
        }
    }

    // MARK: Painting

    public override func paint(_ scene: inout Scene, _ context: PaintContext) {
        let label = ControlLook.ink(context, secondary: false), secondary = ControlLook.ink(context, secondary: true)
        for (section, laidSection) in zip(sections, laid) {
            let rect = laidSection.rect
            if let header = section.header, let top = laidSection.headerTop {
                scene.text(ControlLook.text(header), at: CGPoint(x: rect.minX + Self.inset, y: top), cache: context.cache, scale: context.scale,
                           appearance: context.appearance, opacity: label)
            }
            scene.shape(rect, radius: 12, fill: ControlLook.fill(ControlLook.sectionFill, context))
            for (number, (row, laidRow)) in zip(section.rows, laidSection.rows).enumerated() {
                if number > 0 {
                    scene.shape(CGRect(x: rect.minX + Self.inset, y: laidRow.rect.minY - 1, width: rect.width - 2 * Self.inset, height: 1),
                                fill: ControlLook.fill(ControlLook.separator, context))
                }
                guard let title = row.label else { continue }
                if let subtitle = row.subtitle {
                    scene.text(ControlLook.text(title), at: CGPoint(x: rect.minX + Self.inset, y: laidRow.rect.minY + 10), cache: context.cache,
                               scale: context.scale, appearance: context.appearance, opacity: label)
                    scene.text(ControlLook.text(subtitle, color: .secondaryLabelColor), at: CGPoint(x: rect.minX + Self.inset, y: laidRow.rect.minY + 26),
                               cache: context.cache, scale: context.scale, appearance: context.appearance, opacity: secondary)
                } else {
                    let text = ControlLook.text(title)
                    scene.text(text, at: CGPoint(x: rect.minX + Self.inset, y: (laidRow.center - text.size.height / 2).rounded(.down)),
                               cache: context.cache, scale: context.scale, appearance: context.appearance, opacity: label)
                }
            }
            if section.footer != nil, let top = laidSection.footerTop {
                let text = footerText(section, width: rect.width)
                if let symbol = section.footerSymbol { // centred on the first line
                    let line = text.size.height / CGFloat(max(text.lines.count, 1))
                    scene.symbol(symbol, center: CGPoint(x: rect.minX + Self.inset + (Self.footerSymbolRoom - 4) / 2, y: top + line / 2),
                                 size: ControlLook.font.pointSize, color: context.color(.secondaryLabelColor).opacity(secondary),
                                 cache: context.cache, scale: context.scale)
                }
                scene.text(text, at: CGPoint(x: rect.minX + section.footerIndent, y: top), cache: context.cache,
                           scale: context.scale, appearance: context.appearance, opacity: secondary)
            }
        }
        super.paint(&scene, context)
    }

    // MARK: Accessibility: each header, the rows' controls and fields (a label alone is read as text), each footer

    public override func accessibilityElements(in view: NSView) -> [Any] {
        var elements: [Any] = []
        func text(_ string: String, _ rect: CGRect, role: NSAccessibility.Role = .staticText) {
            elements.append(CanvasAccessibilityElement(view: view, frame: CanvasAccessibilityElement.inParent(rect, of: view), role: role,
                                                       label: string, press: nil))
        }
        for (section, laidSection) in zip(sections, laid) {
            if let header = section.header, let top = laidSection.headerTop {
                text(header, CGRect(x: laidSection.rect.minX + Self.inset, y: top, width: laidSection.rect.width - 2 * Self.inset, height: 13),
                     role: CanvasAccessibilityElement.heading)
            }
            for (row, laidRow) in zip(section.rows, laidSection.rows) {
                if row.accessories.isEmpty, row.field == nil, let label = row.label {
                    text([label, row.subtitle].compactMap { $0 }.joined(separator: ", "), laidRow.rect)
                }
                elements += row.accessories.flatMap { $0.accessibilityElements(in: view) }
                // The field at its row's place: what VoiceOver reads of it (a text field's cell), not the view, which it ignores.
                if let field = row.field { elements += NSAccessibility.unignoredChildren(from: [field]) }
            }
            if let footer = section.footer, let top = laidSection.footerTop {
                text(footer, CGRect(x: laidSection.rect.minX + section.footerIndent, y: top, width: laidSection.rect.width - section.footerIndent - Self.inset,
                                    height: footerText(section, width: laidSection.rect.width).size.height))
            }
        }
        return elements
    }
}
