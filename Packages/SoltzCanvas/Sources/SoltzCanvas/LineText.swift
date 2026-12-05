// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import CoreText

extension Scene {
    /// A line Core Text has laid out already (a text view's own, as the code editor's layout manager makes them), drawn
    /// with its baseline's start at `origin`: each run in its colour (`.foregroundColor`, else `color`), what has a
    /// `.backgroundColor` on it, under the glyphs, from the font's ascender to its descender as AppKit fills it, and
    /// an `.underlineStyle` as the font underlines (marked text, an input method's). The baseline is put on a pixel,
    /// each glyph at a quarter of one; glyphs outside the clip are not looked at. Not smoothed unless asked: code is drawn
    /// as the terminal draws it.
    @MainActor
    public mutating func line(_ line: CTLine, at origin: CGPoint, color: NSColor = .labelColor, cache: GlyphCache, scale: CGFloat,
                              appearance: NSAppearance? = nil, opacity: Float = 1, smoothed: Bool = false) {
        let onLight = (appearance ?? NSAppearance.currentDrawing()).bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
        let baseline = (origin.y * scale).rounded()
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty else { return }
        func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
        let clip = clip
        var decorations: [(CGRect, CanvasColor)] = []
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let value = attributes[kCTFontAttributeName] else { continue }
            let font = value as! CTFont // swiftlint:disable:this force_cast
            let size = CTFontGetSize(font)
            // A line well outside the clip is not looked at: two of its font's sizes above its baseline, one below.
            guard baseline / scale - 2 * size < clip.maxY, baseline / scale + size > clip.minY else { continue }
            let width = CGFloat(CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), nil, nil, nil))
            // The run's place on the line, found without copying its glyphs: left to right, from its first glyph's; right
            // to left (rare in code), from all of them.
            let rtl = CTRunGetStatus(run).contains(.rightToLeft)
            var all: [CGPoint]?
            var start = CGPoint.zero
            if rtl {
                var positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
                start.x = positions.map(\.x).min() ?? 0
                all = positions
            } else {
                CTRunGetPositions(run, CFRange(location: 0, length: 1), &start)
            }
            let left = origin.x + start.x
            // A run past the clip's sides (a long line that does not wrap) is not looked at, nor copied.
            guard left - 2 * size < clip.maxX, left + width + 2 * size > clip.minX else { continue }
            // Of a run in view, only its glyphs in view are copied: found by halving, as a left-to-right run's go right.
            var range = 0..<count
            if !rtl {
                func x(_ index: Int) -> CGFloat {
                    if let pointer = CTRunGetPositionsPtr(run) { return origin.x + pointer[index].x }
                    var point = CGPoint.zero
                    CTRunGetPositions(run, CFRange(location: index, length: 1), &point)
                    return origin.x + point.x
                }
                func first(_ past: (CGFloat) -> Bool) -> Int {
                    var (low, high) = (0, count)
                    while low < high {
                        let middle = (low + high) / 2
                        if past(x(middle)) { high = middle } else { low = middle + 1 }
                    }
                    return low
                }
                range = first { $0 + 2 * size > clip.minX }..<first { $0 - size >= clip.maxX }
            }
            let runColor = RunColors.resolve(attributes[NSAttributedString.Key.foregroundColor] as? NSColor ?? color, dark: !onLight, appearance).opacity(opacity)
            var glyphs = [CGGlyph](repeating: 0, count: range.count), positions = [CGPoint](repeating: .zero, count: range.count)
            if !range.isEmpty {
                CTRunGetGlyphs(run, CFRange(location: range.lowerBound, length: range.count), &glyphs)
                if let all { positions = Array(all[range]) } else { CTRunGetPositions(run, CFRange(location: range.lowerBound, length: range.count), &positions) }
            }
            if let background = attributes[NSAttributedString.Key.backgroundColor] as? NSColor {
                let top = pixel(origin.y - CTFontGetAscent(font)), bottom = pixel(origin.y + CTFontGetDescent(font))
                shape(CGRect(x: pixel(left), y: top, width: pixel(left + width) - pixel(left), height: bottom - top),
                      fill: RunColors.resolve(background, dark: !onLight, appearance).opacity(opacity))
            }
            if let style = attributes[NSAttributedString.Key.underlineStyle] as? Int, style != 0 {
                let thickness = max(CTFontGetUnderlineThickness(font), 1 / scale)
                // Core Text's position is up from the baseline: an underline's is below it.
                let y = pixel(origin.y - CTFontGetUnderlinePosition(font) - thickness / 2)
                let ink = (attributes[NSAttributedString.Key.underlineColor] as? NSColor).map { RunColors.resolve($0, dark: !onLight, appearance).opacity(opacity) } ?? runColor
                decorations.append((CGRect(x: left, y: y, width: width, height: max(pixel(thickness), 1 / scale)), ink))
            }
            for (glyph, position) in zip(glyphs, positions) {
                let x = origin.x + position.x
                // Past the clip's sides (a long line that does not wrap): not looked at.
                guard x + 2 * size > clip.minX, x - size < clip.maxX else { continue }
                let (pixel, phase) = GlyphCache.phase(of: x * scale)
                guard let entry = cache.entry(font: font, glyph: glyph, phase: phase, scale: scale, smoothed: smoothed, darkText: onLight),
                      !entry.isEmpty else { continue }
                let y = baseline - (position.y * scale).rounded()
                let rect = CGRect(x: CGFloat(pixel + entry.left) / scale, y: (y + CGFloat(entry.top)) / scale,
                                  width: CGFloat(entry.width) / scale, height: CGFloat(entry.height) / scale)
                let uv = SIMD4(Float(entry.x), Float(entry.y), Float(entry.x + entry.width), Float(entry.y + entry.height))
                add(rect, uv: uv, color: entry.colored ? CanvasColor(r: 1, g: 1, b: 1, a: runColor.a) : runColor,
                    kind: entry.colored ? .colored : .mask)
            }
        }
        for (rect, ink) in decorations { shape(rect, fill: ink) } // over the glyphs, as Core Text draws them
    }
}

/// The colours of runs, resolved once per colour and appearance, not for every run of every frame: an editor's text has
/// a few colours (its theme's), and resolving one (in its appearance, into the canvas's space) is the costly part.
@MainActor
enum RunColors {
    private struct Key: Hashable {
        let color: ObjectIdentifier
        let dark: Bool
    }

    /// Kept with its colour, so that an identity is never a colour let go of and another made in its place.
    private static var resolved: [Key: (color: NSColor, value: CanvasColor)] = [:]

    static func resolve(_ color: NSColor, dark: Bool, _ appearance: NSAppearance?) -> CanvasColor {
        let key = Key(color: ObjectIdentifier(color), dark: dark)
        if let have = resolved[key] { return have.value }
        if resolved.count > 512 { resolved.removeAll(keepingCapacity: true) }
        let value = CanvasColor(color, in: appearance)
        resolved[key] = (color, value)
        return value
    }
}
