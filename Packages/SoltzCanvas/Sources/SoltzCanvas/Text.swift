// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CoreText

/// Where text is cut when it does not fit its lines.
public enum Truncation: Sendable {
    case none, tail, middle, head
}

/// Text laid out by Core Text (shaping, kerning, ligatures, fallback fonts, emoji, right to left), for the canvas to
/// draw: its lines, each with the runs of glyphs Core Text placed, and its size in points.
public struct TextLayout {
    struct Run {
        let font: CTFont
        let glyphs: [CGGlyph]
        /// Each glyph's place on the line, from the line's start, in points.
        let positions: [CGPoint]
        let color: NSColor
        /// Struck through (`.strikethroughStyle`), in this colour: from `x`, `width` long.
        var strike: (color: NSColor, x: CGFloat, width: CGFloat)?
    }

    /// A part of a line marked with a background colour (`.backgroundColor`), as a find marks what it found: the box of
    /// its font's glyphs, from its ascender above the baseline to its descender below, as AppKit fills it.
    struct Mark {
        /// From the line's start, in points.
        let x: CGFloat
        let width: CGFloat
        /// Down from the top of the text.
        let top: CGFloat, height: CGFloat
        let color: NSColor
    }

    struct Line {
        /// The baseline, down from the top of the text.
        let baseline: CGFloat
        /// Its typographic ascent and height (ascent, descent and leading), unrounded, as Core Text has them.
        var ascent: CGFloat = 0, typographic: CGFloat = 0
        /// Core Text's line: what a point is in the text, and where a range is.
        var line: CTLine?
        let runs: [Run]
        let width: CGFloat
        /// Its top, down from the top of the text, and its height, its spacing included.
        var top: CGFloat = 0, height: CGFloat = 0
        var marks: [Mark] = []
    }

    let lines: [Line]
    /// Its box: width and height rounded up to whole points. For framing, clipping and centring.
    public let size: CGSize
    /// Its widest line's typographic width, unrounded (the space a line was broken after not counted, as in `size`).
    /// Texts placed in a row advance by `advance(scale:)`, as SwiftUI does; by `size.width` each drifted up to a point
    /// further, two in a row of counts.
    public let advance: CGFloat

    /// How far the next text laid beside it starts, as SwiftUI places one Text after another: its width rounded up to
    /// the pixel at `scale` (34.22 points is 34.5 at 2×; measured by headers-view against SwiftUI).
    public func advance(scale: CGFloat) -> CGFloat { Self.pixel(advance, scale: scale) }

    /// Where its top goes for its first line to be centred on `mid` as SwiftUI centres a one-line `Text`, at `scale`: a
    /// box of its line's height rounded to the point (ascent, descent and leading together, not each: 15.31 of 13 point
    /// system text is 15) centred on `mid`, the baseline its ascent down that box and on the pixel nearest. The toolkit's
    /// one rule for a line in a bar, a header, a button or a row: centring its own box (`size`, each part rounded) put 11
    /// and 10 point text half a pixel low, and an ascent rounded up 12 and 13 point text half a pixel high
    /// (`SwiftUIPlacementTests`, against SwiftUI's own drawing).
    public func top(centeredOn mid: CGFloat, scale: CGFloat) -> CGFloat {
        guard let line = lines.first else { return mid }
        let baseline = mid - line.typographic.rounded() / 2 + line.ascent
        return (scale > 0 ? (baseline * scale).rounded() / scale : baseline) - line.baseline
    }

    /// Its first line's baseline, down from its top: what a mark beside it lines up with (SwiftUI's `.firstTextBaseline`).
    public var firstBaseline: CGFloat { lines.first?.baseline ?? 0 }

    /// The index in its text of the character at `point` (from its top left), nil off its lines: for a link under the
    /// pointer. The character whose box the point is in, not the nearest place between two.
    public func index(at point: CGPoint) -> Int? {
        guard let line = lines.first(where: { point.y >= $0.top && point.y < $0.top + $0.height }), let ct = line.line,
              point.x >= 0, point.x < line.width else { return nil }
        let range = CTLineGetStringRange(ct)
        var index = CTLineGetStringIndexForPosition(ct, CGPoint(x: point.x, y: 0))
        guard index != kCFNotFound else { return nil }
        // Core Text gives the place between characters nearest the point: the character is the one before it when that
        // place is right of the point.
        if index > range.location, CTLineGetOffsetForStringIndex(ct, index, nil) > point.x { index -= 1 }
        return min(index, range.location + range.length - 1)
    }

    /// Where `range` of its text is, one rectangle a line it is on, from its top left: for a selection laid over it.
    public func rects(for range: NSRange) -> [CGRect] {
        lines.compactMap { line in
            guard let ct = line.line else { return nil }
            let own = CTLineGetStringRange(ct)
            let start = max(range.location, own.location), end = min(range.location + range.length, own.location + own.length)
            guard start < end else { return nil }
            let left = CTLineGetOffsetForStringIndex(ct, start, nil), right = CTLineGetOffsetForStringIndex(ct, end, nil)
            return CGRect(x: min(left, right), y: line.top, width: abs(right - left), height: line.height)
        }
    }

    /// `width` rounded up to the pixel at `scale`.
    static func pixel(_ width: CGFloat, scale: CGFloat) -> CGFloat {
        scale > 0 ? (width * scale).rounded(.up) / scale : width
    }

    /// `text` laid out in `width` points (nil: one line, as long as it is), in `maxLines` lines at most (0: as many as it
    /// takes), cut by `truncation` where it does not fit. `lineHeight` multiplies each line's natural height, as a
    /// paragraph style's `lineHeightMultiple` does, and as AppKit sets such a line, the room it adds is above the
    /// text: the terminal's line height (1.2) has the editor's text at the bottom of its line. Left at 1, the text's own
    /// paragraph style's multiple is taken, so an attributed string is laid out as AppKit draws it.
    public init(_ text: NSAttributedString, width: CGFloat? = nil, maxLines: Int = 0, truncation: Truncation = .tail,
                lineHeight: CGFloat = 1) {
        var lineHeight = lineHeight
        if lineHeight == 1, text.length > 0, let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
           style.lineHeightMultiple > 0 {
            lineHeight = style.lineHeightMultiple
        }
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        let length = text.length
        var made: [CTLine] = []
        var start = 0
        let limit = maxLines > 0 ? maxLines : Int.max
        while start < length, made.count < limit {
            let isLast = made.count == limit - 1
            let count: Int
            if let width, !(isLast && truncation != .none) {
                count = max(CTTypesetterSuggestLineBreak(typesetter, start, Double(width)), 1)
            } else {
                count = length - start
            }
            var line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
            // The last line allowed has all that is left, and is cut where it does not fit.
            if let width, isLast, truncation != .none, CTLineGetTypographicBounds(line, nil, nil, nil) > Double(width) {
                line = Self.truncated(line, text: text, at: start, width: width, truncation: truncation)
            }
            made.append(line)
            start += count
        }
        if made.isEmpty { made = [CTTypesetterCreateLine(typesetter, CFRange(location: 0, length: 0))] }
        // No word left alone on the last line, as AppKit breaks (`NSLineBreakStrategy.pushOut`): the line before gives it
        // its last word, where both then fit (copy-conflict's title broke "…in this / location." for "…in / this location.").
        if let width, made.count >= 2, start >= length, let pushed = Self.pushedOut(made, typesetter: typesetter, text: text, width: width) {
            made = pushed
        }
        var lines: [Line] = [], y: CGFloat = 0, widest: CGFloat = 0
        let fallback = (text.length > 0 ? text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil) ?? .systemFont(ofSize: NSFont.systemFontSize)
        for line in made {
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            // The space a line was broken after is not part of its width.
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading) - CTLineGetTrailingWhitespaceWidth(line))
            if ascent == 0, descent == 0 { (ascent, descent) = (fallback.ascender, -fallback.descender) }
            // As AppKit's text system sets a line: its ascent, descent and leading each rounded to whole points (11
            // point system text: 13 tall, its baseline 11 down; Menlo 13, 15 and 12, where rounding their sum up made
            // it 16), so text drawn here sits where a label's does. Measured against NSLayoutManager (TextTests).
            let natural = ascent.rounded() + descent.rounded() + leading.rounded()
            let height = natural * lineHeight
            let baseline = y + height - natural + ascent.rounded()
            lines.append(Line(baseline: baseline, ascent: ascent, typographic: ascent + descent + leading, line: line, runs: Self.runs(of: line),
                              width: width, top: y, height: height, marks: Self.marks(of: line, in: text, baseline: baseline, fallback: fallback)))
            y += height
            widest = max(widest, width)
        }
        self.lines = lines
        size = CGSize(width: ceil(widest), height: ceil(y))
        advance = widest
    }

    /// A one-line text in a font and colour.
    public init(_ string: String, font: NSFont, color: NSColor = .labelColor, width: CGFloat? = nil, maxLines: Int = 1,
                truncation: Truncation = .tail, lineHeight: CGFloat = 1) {
        self.init(NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color]),
                  width: width, maxLines: maxLines, truncation: truncation, lineHeight: lineHeight)
    }

    /// The last two of `lines` broken again so the last has two words where it had one; nil where it had more, the line
    /// before has one word or ends its paragraph, or the two would not fit `width`.
    private static func pushedOut(_ lines: [CTLine], typesetter: CTTypesetter, text: NSAttributedString, width: CGFloat) -> [CTLine]? {
        let string = text.string as NSString, whitespace = CharacterSet.whitespaces
        let last = CTLineGetStringRange(lines[lines.count - 1]), before = CTLineGetStringRange(lines[lines.count - 2])
        let lastWord = string.substring(with: NSRange(location: last.location, length: last.length)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lastWord.isEmpty, lastWord.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let previous = string.substring(with: NSRange(location: before.location, length: before.length))
        guard previous.rangeOfCharacter(from: .newlines) == nil else { return nil } // a paragraph of its own
        let ns = previous as NSString
        var end = ns.length // its words, the space it was broken after left off
        while end > 0, let scalar = UnicodeScalar(ns.character(at: end - 1)), whitespace.contains(scalar) { end -= 1 }
        let kept = ns.substring(to: end) as NSString
        let space = kept.rangeOfCharacter(from: whitespace, options: .backwards)
        guard space.location != NSNotFound, space.location > 0 else { return nil }
        let count = space.location + space.length // the line before ends after the space before its last word
        let first = CTTypesetterCreateLine(typesetter, CFRange(location: before.location, length: count))
        let second = CTTypesetterCreateLine(typesetter, CFRange(location: before.location + count, length: last.location + last.length - before.location - count))
        let secondWidth = CTLineGetTypographicBounds(second, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(second)
        guard secondWidth <= Double(width) else { return nil }
        return Array(lines.dropLast(2)) + [first, second]
    }

    private static func truncated(_ line: CTLine, text: NSAttributedString, at start: Int, width: CGFloat, truncation: Truncation) -> CTLine {
        let attributes = text.attributes(at: min(start, max(text.length - 1, 0)), effectiveRange: nil)
        let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let kind: CTLineTruncationType = switch truncation {
        case .middle: .middle
        case .head: .start
        default: .end
        }
        return CTLineCreateTruncatedLine(line, Double(width), kind, token) ?? line
    }

    /// The parts of `line` with a background colour: a range wrapped onto several lines is a mark on each.
    private static func marks(of line: CTLine, in text: NSAttributedString, baseline: CGFloat, fallback: NSFont) -> [Mark] {
        let range = CTLineGetStringRange(line)
        guard range.length > 0, range.location + range.length <= text.length else { return [] }
        var marks: [Mark] = []
        text.enumerateAttribute(.backgroundColor, in: NSRange(location: range.location, length: range.length)) { value, part, _ in
            guard let color = value as? NSColor else { return }
            let start = CTLineGetOffsetForStringIndex(line, part.location, nil)
            let end = CTLineGetOffsetForStringIndex(line, part.location + part.length, nil)
            let font = text.attribute(.font, at: part.location, effectiveRange: nil) as? NSFont ?? fallback
            marks.append(Mark(x: min(start, end), width: abs(end - start), // right to left, the end is the left
                              top: baseline - font.ascender, height: font.ascender - font.descender, color: color))
        }
        return marks
    }

    private static func runs(of line: CTLine) -> [Run] {
        (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { return nil }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let font = attributes[kCTFontAttributeName] as! CTFont // swiftlint:disable:this force_cast
            var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            let color = attributes[NSAttributedString.Key.foregroundColor] as? NSColor ?? .labelColor
            var strike: (NSColor, CGFloat, CGFloat)?
            if let style = attributes[NSAttributedString.Key.strikethroughStyle] as? Int, style != 0 {
                let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
                strike = (attributes[NSAttributedString.Key.strikethroughColor] as? NSColor ?? color, positions[0].x, width)
            }
            return Run(font: font, glyphs: glyphs, positions: positions, color: color, strike: strike)
        }
    }
}

extension Scene {
    /// `text` drawn with its top left at `origin`, its colours as they are in `appearance`, its glyphs from `cache` at
    /// `scale` pixels a point. Each baseline is put on a pixel, each glyph at a quarter of one. `smoothed` as AppKit
    /// draws a label's text (the default), or not, as code is drawn (the terminal's and the editor's).
    @MainActor
    public mutating func text(_ text: TextLayout, at origin: CGPoint, cache: GlyphCache, scale: CGFloat,
                              appearance: NSAppearance? = nil, opacity: Float = 1, smoothed: Bool = true) {
        let onLight = (appearance ?? NSAppearance.currentDrawing()).bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
        // The marks first, under every line's glyphs, their edges on pixels.
        func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        for line in text.lines {
            for mark in line.marks {
                let left = pixel(origin.x + mark.x), right = pixel(origin.x + mark.x + mark.width)
                let top = pixel(origin.y + mark.top), bottom = pixel(origin.y + mark.top + mark.height)
                shape(CGRect(x: left, y: top, width: right - left, height: bottom - top),
                      fill: CanvasColor(mark.color, in: appearance).opacity(opacity))
            }
        }
        for line in text.lines {
            let baseline = ((origin.y + line.baseline) * scale).rounded()
            // A line well outside the clip is not looked at: two of its font's sizes above its baseline, one below.
            let size = line.runs.map { CTFontGetSize($0.font) }.max() ?? 0, y = baseline / scale
            guard y - 2 * size < clip.maxY, y + size > clip.minY else { continue }
            for run in line.runs {
                let color = CanvasColor(run.color, in: appearance).opacity(opacity)
                if let strike = run.strike { // through the middle of the x-height, as AppKit strikes, its edges on pixels
                    let thickness = max((CTFontGetUnderlineThickness(run.font) * scale).rounded(), 1)
                    let y = (baseline - (CTFontGetXHeight(run.font) / 2 * scale).rounded() - (thickness / 2).rounded(.down)) / scale
                    shape(CGRect(x: origin.x + strike.x, y: y, width: strike.width, height: thickness / scale),
                          fill: CanvasColor(strike.color, in: appearance).opacity(opacity))
                }
                let dark = onLight // dark on a light ground: the light appearance's
                for (glyph, position) in zip(run.glyphs, run.positions) {
                    let (pixel, phase) = GlyphCache.phase(of: (origin.x + position.x) * scale)
                    guard let entry = cache.entry(font: run.font, glyph: glyph, phase: phase, scale: scale, smoothed: smoothed, darkText: dark),
                                          !entry.isEmpty else { continue }
                    let rect = CGRect(x: CGFloat(pixel + entry.left) / scale, y: (baseline + CGFloat(entry.top)) / scale,
                                      width: CGFloat(entry.width) / scale, height: CGFloat(entry.height) / scale)
                    let uv = SIMD4(Float(entry.x), Float(entry.y), Float(entry.x + entry.width), Float(entry.y + entry.height))
                    add(rect, uv: uv, color: entry.colored ? CanvasColor(r: 1, g: 1, b: 1, a: color.a) : color,
                        kind: entry.colored ? .colored : .mask)
                }
            }
        }
    }
}
