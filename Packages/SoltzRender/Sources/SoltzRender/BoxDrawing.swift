// SPDX-License-Identifier: AGPL-3.0-only
import CoreGraphics

/// Box drawing and block elements (U+2500 to U+259F), drawn here to the cell's own size and not by a font: a font's
/// are made for its own line height, and leave a gap between two lines of a taller one. A line is on the same pixels
/// in every cell, so what is drawn in one meets what is drawn in the next.
// shortcut: Braille, the sextants of legacy computing and Powerline's shapes are still the font's, and so may not
// meet across cells at a line height that is not the font's; draw them here once a program shown in the app needs them.
enum BoxDrawing {
    static func draws(_ scalar: UInt32) -> Bool { 0x2500 ... 0x259F ~= scalar }

    /// The arms of U+2500 to U+257F from the cell's middle, a digit each for up, right, down and left: 0 none, 1 light,
    /// 2 heavy, 3 double. 0000 is one that is no set of arms (dashes, arcs, diagonals), drawn by `special`.
    private static let arms = Array("""
    0101020210102020000000000000000000000000000000000110021001200220\
    0011001200210022110012002100220010011002200120021110121021101120\
    2120221012202220101110122011102120212012102220220111011202110212\
    0121012202210222110111021201120221012102220122021111111212111212\
    2111112121212112221111221221221212222122222122220000000000000000\
    0303303003100130033000130031003313003100330010033001300313103130\
    3330101330313033031301310333130331013303131331313333000000000000\
    0000000000000000000110000100001000022000020000200201102001022010
    """.utf8)

    /// The quarters of U+2596 to U+259F: 1 upper left, 2 upper right, 4 lower left, 8 lower right.
    private static let quarters: [UInt8] = [4, 8, 1, 13, 9, 7, 11, 2, 6, 14]

    /// Draws the character over a whole cell of `width` by `height` pixels, white on the context's black. The context
    /// has its first row at the top (y down); `stroke` is a light line's thickness.
    static func draw(_ scalar: UInt32, in context: CGContext, width: Int, height: Int, stroke: Int) {
        func fill(_ x: Int, _ y: Int, _ wide: Int, _ high: Int, _ grey: CGFloat = 1) {
            context.setFillColor(gray: grey, alpha: 1)
            context.fill(CGRect(x: x, y: y, width: wide, height: high))
        }
        guard scalar < 0x2580 else {
            let (halfWide, halfHigh) = (width / 2, height / 2)
            switch scalar {
            case 0x2580: fill(0, 0, width, halfHigh)
            case 0x2581 ... 0x2588: // an eighth to all of it, from the bottom
                let high = scalar == 0x2584 ? height - halfHigh : Int((Double(Int(scalar - 0x2580) * height) / 8).rounded())
                fill(0, height - high, width, high)
            case 0x2589 ... 0x258F: fill(0, 0, scalar == 0x258C ? halfWide : Int((Double(Int(0x2590 - scalar) * width) / 8).rounded()), height)
            case 0x2590: fill(halfWide, 0, width - halfWide, height)
            case 0x2591 ... 0x2593: fill(0, 0, width, height, CGFloat(scalar - 0x2590) / 4) // a shade is the cell at part strength
            case 0x2594: fill(0, 0, width, max(1, height / 8))
            case 0x2595: fill(width - max(1, width / 8), 0, max(1, width / 8), height)
            default:
                let which = quarters[Int(scalar - 0x2596)]
                if which & 1 != 0 { fill(0, 0, halfWide, halfHigh) }
                if which & 2 != 0 { fill(halfWide, 0, width - halfWide, halfHigh) }
                if which & 4 != 0 { fill(0, halfHigh, halfWide, height - halfHigh) }
                if which & 8 != 0 { fill(halfWide, halfHigh, width - halfWide, height - halfHigh) }
            }
            return
        }

        let at = Int(scalar - 0x2500) * 4
        let (up, right, down, left) = (Int(arms[at] - 48), Int(arms[at + 1] - 48), Int(arms[at + 2] - 48), Int(arms[at + 3] - 48))
        guard up + right + down + left > 0 else { return special(scalar, in: context, width: width, height: height, stroke: stroke) }
        // Where a line of each weight starts across the cell: light and double share a middle, to the pixel.
        func start(_ weight: Int, in length: Int) -> Int { (length - weight * stroke) / 2 }
        // One arm, between its edge of the cell and the lines it meets (`a`, `b`): as far as their far side, so a
        // corner is whole. A double line is three strokes filled and the middle one taken out again (`channel`).
        func arm(_ weight: Int, vertical: Bool, toEnd: Bool, opposite: Int, _ a: Int, _ b: Int, channel: Bool) {
            let (across, along) = vertical ? (width, height) : (height, width)
            var near = toEnd ? start(max(a, b), in: along) : start(max(a, b), in: along) + max(a, b) * stroke
            if channel {
                near = start(1, in: along) + (toEnd ? 0 : stroke)
            } else if weight < 3, opposite == 0, a == 3, b == 3 {
                // A single line that ends on a double one stops at the nearer of its two lines.
                near = start(3, in: along) + (toEnd ? 2 : 1) * stroke
            }
            let (from, long) = toEnd ? (near, along - near) : (0, near)
            let (thick, side) = (channel ? stroke : weight * stroke, start(channel ? 1 : weight, in: across))
            if vertical { fill(side, from, thick, long, channel ? 0 : 1) } else { fill(from, side, long, thick, channel ? 0 : 1) }
        }
        // Doubles, then their channels, then the single lines, which cross a channel where they go through.
        for pass in 0 ..< 3 {
            for (weight, vertical, toEnd, opposite, a, b) in [
                (up, true, false, down, left, right), (down, true, true, up, left, right),
                (left, false, false, right, up, down), (right, false, true, left, up, down),
            ] where weight > 0 && (weight == 3) == (pass < 2) {
                arm(weight, vertical: vertical, toEnd: toEnd, opposite: opposite, a, b, channel: pass == 1)
            }
        }
    }

    private static func special(_ scalar: UInt32, in context: CGContext, width: Int, height: Int, stroke: Int) {
        let (wide, high, thick) = (CGFloat(width), CGFloat(height), CGFloat(stroke))
        // The middle of a light line, where the straight ones have theirs.
        let (x, y) = (CGFloat((width - stroke) / 2) + thick / 2, CGFloat((height - stroke) / 2) + thick / 2)
        context.setStrokeColor(gray: 1, alpha: 1)
        context.setLineWidth(thick)
        switch scalar {
        case 0x2504 ... 0x250B, 0x254C ... 0x254F: // two, three or four dashes, with half a gap at each end of the cell
            let bits = Int(scalar - (scalar < 0x254C ? 0x2504 : 0x254C))
            let (dashes, weight, vertical) = (scalar >= 0x254C ? 2 : bits < 4 ? 3 : 4, 1 + bits & 1, bits & 2 != 0)
            let length = vertical ? height : width
            context.setFillColor(gray: 1, alpha: 1)
            for dash in 0 ..< dashes {
                let (a, b) = (dash * length / dashes, (dash + 1) * length / dashes)
                let gap = max(1, (b - a) / 4)
                let (from, long, across) = (a + gap / 2, b - a - gap, ((vertical ? width : height) - weight * stroke) / 2)
                context.fill(vertical ? CGRect(x: across, y: from, width: weight * stroke, height: long)
                    : CGRect(x: from, y: across, width: long, height: weight * stroke))
            }
        case 0x256D ... 0x2570: // a rounded corner: from the top or bottom edge, round the middle, to the left or right edge
            let (toRight, toBottom) = (scalar == 0x256D || scalar == 0x2570, scalar <= 0x256E)
            context.move(to: CGPoint(x: x, y: toBottom ? high : 0))
            context.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: CGPoint(x: toRight ? wide : 0, y: y), radius: min(x, y, wide - x, high - y))
            context.addLine(to: CGPoint(x: toRight ? wide : 0, y: y))
            context.strokePath()
        default: // the diagonals
            if scalar != 0x2572 { context.move(to: CGPoint(x: wide, y: 0)); context.addLine(to: CGPoint(x: 0, y: high)) }
            if scalar != 0x2571 { context.move(to: .zero); context.addLine(to: CGPoint(x: wide, y: high)) }
            context.strokePath()
        }
    }
}
