// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas

/// How a control on the canvas is drawn now: the row's `RowState.hoveredRegion` and `pressedRegion` say which.
struct ControlState: Equatable {
    var hovered = false
    var pressed = false
    /// `Pill(prominent: true)`: the one main action, inverted.
    var prominent = false
    var enabled = true
}

/// What a control shows: words, or an SF Symbol.
enum ControlLabel: Hashable {
    case title(String)
    case symbol(String, size: CGFloat, weight: NSFont.Weight)
    /// SwiftUI's `Label`: the symbol at the font's size and weight, `labelGap` before the words, both centred on a line.
    case labeled(symbol: String, title: String)
}

/// The app's buttons as the canvas draws them (docs/gpu-interface.md), for rows of a `ListElement`: each `…Rect` says
/// where a control is without drawing it (what a row's `regions` returns: asked for hit tests, never painted), and the
/// painter draws in that rectangle and returns it, so what is drawn and what is pressed are one place.
@MainActor
enum CanvasControls {
    // MARK: The look on the glass. A canvas cannot draw the system's glass (its lensing, its edge light): these are the
    // translucent shapes that read closest to it, to be tuned from the captures, dark and light.

    /// A plain pill's fill, white over the card, as `.regular` glass lightens what it is on. Measured: Cancel 51 on the
    /// card's 41 in dark (new-host.png), 245 on 225 in light (new-group-light.png).
    static let pillFillDark: Float = 0.047, pillFillLight: Float = 0.67
    /// A pill under the cards' height is fainter in dark: ":3000" 49.5 on 43 (workspace.png), the Key file Pill 53 on
    /// 47 (new-host-key.png), the transfers card's small glass buttons 52–53 on 46–47 (files-transfer.png).
    static let smallPillFillDark: Float = 0.03
    /// The glass's rim, as the captures have it on every Pill (Cancel, Connect, Create, ":3000"): its top and bottom lit,
    /// inside, a point deep (white at these strengths); a dark half point round it outside, darkest at the sides. Measured,
    /// per 2x pixel over the fill: dark Cancel 0.30 then 0.17, light Cancel whole, light Create 0.62 then 0.29, Done
    /// in dark whole then 0.74, `+` in light 0.14; the sides' outer pixel 15 on 41 (dark), 159 and 125 on 225 (light).
    static let rimLightDark: Float = 0.24, rimLightLight: Float = 0.8, rimProminentDark: Float = 0.85, rimProminentLight: Float = 0.14
    static let rimDarkDark: Float = 0.35, rimDarkLight: Float = 0.18
    /// More fill under the pointer: `.interactive()` glass brightens.
    static let pillHoverExtra: Float = 0.05
    /// A pill's label against `labelColor`: whole, as vibrancy draws it (measured: Cancel 255 in dark, 0 in light; Done's 0 on its fill).
    static func pillInk(_: PaintContext) -> Float { 1 / 0.85 } // labelColor's own alpha, made opaque
    /// A prominent pill: glass tinted with the primary colour (measured on a card, settings.png's Done: 224 on 43, labelColor
    /// whole; 0.9 drew 204).
    static let prominentFill: Float = 1
    /// A disabled prominent pill keeps this much of its fill (measured: Create 94–96 on 41 in dark, white α 0.25;
    /// 197–200 on 225 in light, black α 0.125; new-group.png, new-host-key.png).
    static func prominentDisabledFill(dark: Bool) -> Float { dark ? 0.29 : 0.15 }

    /// Pill's press and disabled looks.
    /// Disabled: `Pill`'s 0.45 reads as 0.52 on the glass (measured: Create's label 100 on 208 in light).
    static let pressedOpacity: Float = 0.75, pressedScale: CGFloat = 0.96, disabledOpacity: Float = 0.52
    /// A plain symbol button's press (SwiftUI's `.plain` style dims it) and disabled look.
    static let iconPressedOpacity: Float = 0.6, iconDisabledOpacity: Float = 0.3
    /// A pane header's icon button (SwiftUI's `PaneButton` before): at rest 0.6, under the pointer 1, disabled 0.3; pressed, 0.9 of its size, not dimmed.
    static let paneRestOpacity: Float = 0.6, paneDisabledOpacity: Float = 0.3, panePressedScale: CGFloat = 0.9
    /// Between a `Label`'s symbol and its words (measured: SwiftUI's `Label` in a hosting view).
    static let labelGap: CGFloat = 8

    // MARK: Pill

    /// The pill's size: its label and `height / 2` before and after it (a circle: `height` square).
    static func pillSize(_ label: ControlLabel, font: NSFont, height: CGFloat, circle: Bool = false) -> CGSize {
        CGSize(width: circle ? height : (labelSize(label, font: font).width + height).rounded(.up), height: height)
    }

    /// A pill whose right edge is `trailing`, centred on `midY`.
    static func pillRect(_ label: ControlLabel, font: NSFont, height: CGFloat, circle: Bool = false, trailing: CGFloat, midY: CGFloat) -> CGRect {
        let size = pillSize(label, font: font, height: height, circle: circle)
        return CGRect(x: trailing - size.width, y: midY - height / 2, width: size.width, height: height)
    }

    /// A pill whose left edge is `leading`, centred on `midY`.
    static func pillRect(_ label: ControlLabel, font: NSFont, height: CGFloat, circle: Bool = false, leading: CGFloat, midY: CGFloat) -> CGRect {
        let size = pillSize(label, font: font, height: height, circle: circle)
        return CGRect(x: leading, y: midY - height / 2, width: size.width, height: height)
    }

    /// Theme.swift's `Pill` in `rect`: a capsule (or a circle) with its label in the middle; pressed, fainter and a
    /// little smaller; prominent, the primary colour with its label in the other appearance.
    @discardableResult
    static func pill(_ label: ControlLabel, font: NSFont, in rect: CGRect, state: ControlState,
                     _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) -> CGRect {
        let scale = state.pressed ? pressedScale : 1, shrink = (1 - scale) / 2
        let shape = rect.insetBy(dx: rect.width * shrink, dy: rect.height * shrink)
        // As `Pill`: disabled dims the label only (a prominent one keeps a faint fill); the press dims it all.
        let opacity = state.pressed ? pressedOpacity : 1, labelOpacity = (state.enabled ? 1 : disabledOpacity) * opacity
        let inverted = state.prominent && state.enabled
        let dark = paint.isDark
        if state.prominent {
            let fill = prominentFill * (state.enabled ? 1 : prominentDisabledFill(dark: dark)) * opacity
            scene.shape(shape, radius: shape.height / 2, fill: paint.color(.labelColor).opacity(fill))
        } else {
            let fill = (dark ? (rect.height < Theme.buttonHeight ? smallPillFillDark : pillFillDark) : pillFillLight)
                + (state.hovered && state.enabled ? pillHoverExtra : 0)
            scene.shape(shape, radius: shape.height / 2, fill: CanvasColor(r: 1, g: 1, b: 1, a: fill * opacity))
        }
        let lit = inverted ? (dark ? rimProminentDark : rimProminentLight) : (dark ? rimLightDark : rimLightLight)
        rim(shape, light: lit * opacity, dark: (dark ? rimDarkDark : rimDarkLight) * opacity, &scene)
        // The label: in the other appearance on the prominent pill, which inverts with it.
        let appearance = inverted ? CanvasInk.appearance(dark: !paint.isDark) : paint.appearance
        let ink = pillInk(paint) * labelOpacity
        // The press's `scaleEffect` scales the label with the capsule.
        let drawn = scale == 1 ? font : pressedFont(font, scale)
        var scaled = label
        if case .symbol(let name, let size, let weight) = label, scale != 1 { scaled = .symbol(name, size: size * scale, weight: weight) }
        draw(scaled, font: drawn, center: CGPoint(x: shape.midX, y: shape.midY), appearance: appearance, ink: ink, &scene, paint)
        return rect
    }

    /// The glass's rim round a capsule: lit along its top and bottom quarters, inside; a dark half point round it, outside.
    private static func rim(_ shape: CGRect, light: Float, dark: Float, _ scene: inout SoltzCanvas.Scene) {
        let band = shape.height / 4, radius = shape.height / 2
        for y in [shape.minY - 1, shape.maxY - band] {
            scene.pushClip(CGRect(x: shape.minX - 1, y: y, width: shape.width + 2, height: band + 1))
            scene.shape(shape, radius: radius, border: CanvasColor(r: 1, g: 1, b: 1, a: light), width: 1)
            scene.popClip()
        }
        // All round: cut to the sides, its ends stood out as brackets (rename-group-light.png).
        scene.shape(shape.insetBy(dx: -0.5, dy: -0.5), radius: radius + 0.5, border: CanvasColor(r: 0, g: 0, b: 0, a: dark), width: 0.5)
    }

    private static var pressedFonts: [String: NSFont] = [:]

    /// `font` at `scale` of its size, made once: a pressed pill is drawn each frame of its press.
    private static func pressedFont(_ font: NSFont, _ scale: CGFloat) -> NSFont {
        let key = "\(font.fontName)\u{0}\(font.pointSize)\u{0}\(scale)"
        if let have = pressedFonts[key] { return have }
        let made = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale) ?? font
        pressedFonts[key] = made
        return made
    }

    // MARK: A plain symbol button

    /// A symbol button `width` wide and `height` tall, its left edge at `x`, centred on `midY`: the whole of it is pressed.
    static func iconRect(x: CGFloat, midY: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: x, y: midY - height / 2, width: width, height: height)
    }

    /// A symbol in the middle of `rect`, in `color` (the label greys as the canvas draws symbols on the glass), as a
    /// `.plain` button draws it: dimmed as far as it is pressed (`press` 0…1, for a caller that animates it). A plain
    /// button has no hover look. `ink`: how strong its colour is drawn (`CanvasInk` for a symbol SwiftUI drew; nil, as an
    /// AppKit symbol is, `onGlass(symbol: true)`).
    @discardableResult
    static func icon(_ symbol: String, size: CGFloat, weight: NSFont.Weight, color: NSColor = .secondaryLabelColor, ink: Float? = nil,
                     in rect: CGRect, press: CGFloat, enabled: Bool = true, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) -> CGRect {
        let opacity = enabled ? 1 - (1 - iconPressedOpacity) * Float(press) : iconDisabledOpacity
        scene.symbol(symbol, center: CGPoint(x: rect.midX, y: rect.midY), size: size, weight: weight,
                     color: paint.color(color).opacity((ink ?? paint.onGlass(symbol: true)) * opacity), cache: paint.cache, scale: paint.scale,
                     monochrome: true) // as SwiftUI's Image draws a symbol of layers: all of it in its colour
        return rect
    }

    /// The same, pressed or not at once.
    @discardableResult
    static func icon(_ symbol: String, size: CGFloat, weight: NSFont.Weight, color: NSColor = .secondaryLabelColor, ink: Float? = nil,
                     in rect: CGRect, state: ControlState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) -> CGRect {
        icon(symbol, size: size, weight: weight, color: color, ink: ink, in: rect, press: state.pressed ? 1 : 0, enabled: state.enabled, &scene, paint)
    }

    /// A pane header's icon button, `Theme.paneButton` square and centred on `center`.
    static func paneButtonRect(center: CGPoint) -> CGRect {
        CGRect(x: center.x - Theme.paneButton / 2, y: center.y - Theme.paneButton / 2, width: Theme.paneButton, height: Theme.paneButton)
    }

    /// A pane header's icon button in `rect`, as far as it is hovered and pressed (`hover`, `press` 0…1, for a caller that animates
    /// them with `Theme.motion`): the symbol at `Theme.paneIcon` in the primary colour, 0.6 at rest to whole under the
    /// pointer, a quiet circle (`.fill.tertiary`) arriving under it then (`Theme.arrival`: faded in from 0.97 of its
    /// size); pressed, all of it to 0.9 of its size, not dimmed; disabled, 0.3, with no hover or press.
    @discardableResult
    static func paneButton(_ symbol: String, in rect: CGRect, hover: CGFloat, press: CGFloat, enabled: Bool = true,
                           _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) -> CGRect {
        let (hover, press) = enabled ? (min(max(hover, 0), 1), min(max(press, 0), 1)) : (0, 0)
        let scale = 1 - (1 - panePressedScale) * press, center = CGPoint(x: rect.midX, y: rect.midY)
        if hover > 0.001 {
            let side = min(rect.width, rect.height) * scale * (0.97 + 0.03 * hover)
            scene.shape(CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side), radius: side / 2,
                        fill: paint.color(.tertiarySystemFill).opacity(Float(hover)))
        }
        let opacity = enabled ? paneRestOpacity + (1 - paneRestOpacity) * Float(hover) : paneDisabledOpacity
        // SwiftUI's labelColor symbol on the glass (`CanvasInk`, ink-measured.md), at its own 0.6 / 1 / 0.3 on top.
        scene.symbol(symbol, center: center, size: Theme.paneIcon * scale, weight: .regular,
                     color: paint.color(.labelColor).opacity(CanvasInk.swiftUI(.primarySymbol, paint) * opacity), cache: paint.cache, scale: paint.scale,
                     monochrome: true)
        return rect
    }

    /// The same, hovered and pressed or not at once.
    @discardableResult
    static func paneButton(_ symbol: String, in rect: CGRect, state: ControlState, _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) -> CGRect {
        paneButton(symbol, in: rect, hover: state.hovered ? 1 : 0, press: state.pressed ? 1 : 0, enabled: state.enabled, &scene, paint)
    }

    /// A fold's chevron: pointing at what is folded away, or down over what shows.
    static func chevron(folded: Bool) -> String { folded ? "chevron.right" : "chevron.down" }

    // MARK: Labels

    private static var titles: [String: TextLayout] = [:]
    private static var symbolSizes: [ControlLabel: CGSize] = [:]

    private static func title(_ text: String, font: NSFont) -> TextLayout {
        let key = "\(text)\u{0}\(font.fontName)\u{0}\(font.pointSize)"
        if let have = titles[key] { return have }
        if titles.count > 500 { titles.removeAll(keepingCapacity: true) }
        let made = TextLayout(text, font: font, color: .labelColor) // the colour is resolved as it is drawn
        titles[key] = made
        return made
    }

    /// A font's weight, for a symbol drawn beside its words.
    private static func weight(of font: NSFont) -> NSFont.Weight {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        return NSFont.Weight((traits?[.weight] as? CGFloat) ?? 0)
    }

    private static func labelSize(_ label: ControlLabel, font: NSFont) -> CGSize {
        switch label {
        case .title(let text): return title(text, font: font).size
        case .labeled(let symbol, let text):
            let icon = labelSize(.symbol(symbol, size: font.pointSize, weight: weight(of: font)), font: font), words = title(text, font: font).size
            return CGSize(width: icon.width + labelGap + words.width, height: max(icon.height, words.height))
        case .symbol(let name, let size, let weight):
            if let have = symbolSizes[label] { return have }
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: weight))
            let measured = image?.size ?? CGSize(width: size, height: size)
            symbolSizes[label] = measured
            return measured
        }
    }

    private static func draw(_ label: ControlLabel, font: NSFont, center: CGPoint, appearance: NSAppearance, ink: Float,
                             _ scene: inout SoltzCanvas.Scene, _ paint: PaintContext) {
        switch label {
        case .title(let text):
            let laid = title(text, font: font)
            // Centred as SwiftUI centres a label, on a pixel: its line's top on the ascender rounded up, as SwiftUI sets it
            // (measured: Cancel, Connect, Done and ":3000" were 0.5–0.7 points low without it; `CanvasStrip.raise`).
            let x = ((center.x - laid.size.width / 2) * paint.scale).rounded() / paint.scale
            let y = ((center.y - laid.size.height / 2 - (font.ascender.rounded(.up) - font.ascender)) * paint.scale).rounded() / paint.scale
            scene.text(laid, at: CGPoint(x: x, y: y), cache: paint.cache, scale: paint.scale, appearance: appearance, opacity: ink)
        case .labeled(let symbol, let text):
            let icon = ControlLabel.symbol(symbol, size: font.pointSize, weight: weight(of: font))
            let iconWidth = labelSize(icon, font: font).width, whole = labelSize(label, font: font).width
            let left = center.x - whole / 2
            draw(icon, font: font, center: CGPoint(x: left + iconWidth / 2, y: center.y), appearance: appearance, ink: ink, &scene, paint)
            let words = title(text, font: font).size.width
            draw(.title(text), font: font, center: CGPoint(x: left + iconWidth + labelGap + words / 2, y: center.y), appearance: appearance,
                 ink: ink, &scene, paint)
        case .symbol(let name, let size, let weight):
            scene.symbol(name, center: center, size: size, weight: weight, color: CanvasColor(.labelColor, in: appearance).opacity(ink),
                         cache: paint.cache, scale: paint.scale, monochrome: true)
        }
    }
}

/// Theme.swift's `Pill` as a control: Tab reaches it under Full Keyboard Access (its focus ring round the capsule), Space
/// and VoiceOver press it, a click that comes up in it presses it; drawn by `CanvasControls.pill`, pressed and disabled as
/// a Pill is. For a card's actions (Cancel, the main one); a Pill in a row of a list stays a region.
final class PillControl: CanvasControl {
    var title: String { didSet { if title != oldValue { setNeedsFrame() } } }
    let font: NSFont
    let height: CGFloat
    let prominent: Bool
    var onPress: (() -> Void)?

    init(_ title: String, font: NSFont, height: CGFloat = Theme.buttonHeight, prominent: Bool = false, onPress: (() -> Void)? = nil) {
        (self.title, self.font, self.height, self.prominent, self.onPress) = (title, font, height, prominent, onPress)
        super.init()
    }

    override var intrinsicSize: CGSize { CanvasControls.pillSize(.title(title), font: font, height: height) }

    override func activate() { onPress?() }

    override func paint(_ scene: inout SoltzCanvas.Scene, _ context: PaintContext) {
        CanvasControls.pill(.title(title), font: font, in: frame,
                            state: ControlState(hovered: hovered, pressed: pressed, prominent: prominent, enabled: enabled), &scene, context)
        paintFocus(frame, radius: frame.height / 2, &scene, context)
    }

    override var accessibilityTitle: String { label.isEmpty ? title : label }

    override func accessibilityElement(in view: NSView) -> CanvasAccessibilityElement? {
        CanvasAccessibilityElement(view: view, frame: accessibilityFrame(in: view), role: .button, label: accessibilityTitle, enabled: enabled,
                                   press: { [weak self] in self?.activate() })
    }
}

/// How strong the canvas must draw text and symbols in the label colours for them to read as SwiftUI drew them on the
/// glass, where vibrancy makes `.primary` opaque (white in dark, black in light) and the greys their own strengths:
/// the factor to multiply the colour's opacity by (`labelColor`, `secondaryLabelColor`, `tertiaryLabelColor` as they
/// are, or a colour of its own). Measured from the same build's captures of the SwiftUI views and the canvas (before the SwiftUI ones went)
/// (`ink-measured.md`: the old glyphs' core strength, and their ink, within 5%). AppKit's labels are `PaintContext.onGlass`.
@MainActor
enum CanvasInk {
    enum Style {
        /// `.primary` text: `labelColor` made opaque.
        case primary
        /// `.secondary` text and symbols.
        case secondary
        /// `.tertiary` text.
        case tertiary
        /// A symbol in `labelColor` (a pane header's icon's, at its own 0.6 at rest).
        case primarySymbol
        /// Text or a symbol in a colour of its own (git's, the tint): as it is.
        case colored
    }

    static func swiftUI(_ style: Style, dark: Bool) -> Float {
        switch style {
        // labelColor's 0.847 past whole: its core 255 on the dark glass and 0 on the light, its edges as heavy (by ink, 4 titles each)
        case .primary: dark ? 1.19 : 1.27
        case .secondary: dark ? 0.68 : 0.86 // 0.372 and 0.429 of white and black, over secondaryLabelColor's 0.549 and 0.498
        case .tertiary: dark ? 0.98 : 1.22 // 0.244 and 0.315, over tertiaryLabelColor's 0.247 and 0.259
        // By ink, with the symbols drawn at SwiftUI's size (GlyphCache's CTM): workspace.png's Maximize and Close were
        // 0.934 and 0.918 (light) of the old at 1.10 and 1.15. As `.primary`'s: labelColor made opaque.
        case .primarySymbol: dark ? 1.18 : 1.25
        case .colored: 1 // git's green: the same core strength, dark and light (provisional: measured again once the canvas draws in P3)
        }
    }

    static func swiftUI(_ style: Style, _ paint: PaintContext) -> Float { swiftUI(style, dark: paint.isDark) }

    /// A system colour SwiftUI drew on the glass, as the canvas must draw it to look the same: the glass's vibrancy drew
    /// SwiftUI's coloured fills and text brighter (dark) or deeper (light) than the colour itself, which no opacity can
    /// reach. Measured from the same build's captures of the SwiftUI views and the canvas (before the SwiftUI ones went), in Display P3 (the captures' own
    /// profile, and a `CanvasColor` literal's space; ink-measured.md). Fills and text of a colour measure alike. The tint,
    /// git's colours and any colour not here are drawn as they are (they measured the same).
    static func onGlass(_ color: NSColor, dark: Bool) -> CanvasColor {
        let key = Glassed(color: color, dark: dark)
        if let have = glassed[key] { return have }
        let appearance = appearance(dark: dark), own = CanvasColor(color, in: appearance)
        var made = own
        for (system, darkP3, lightP3) in substitutes {
            guard let substitute = dark ? darkP3 : lightP3, CanvasColor(system, in: appearance).isNear(own) else { continue }
            made = substitute.opacity(own.a)
            break
        }
        if glassed.count > 256 { glassed.removeAll(keepingCapacity: true) }
        glassed[key] = made
        return made
    }

    /// What `onGlass` answered, by colour and appearance: a paint asks it again each frame. A system colour is one
    /// object for the app's life, so it is found by itself; the appearance it is resolved in is the key's other half.
    private struct Glassed: Hashable {
        let color: NSColor
        let dark: Bool
    }

    private static var glassed: [Glassed: CanvasColor] = [:]

    /// The plain appearances, made once.
    private static let darkAppearance = NSAppearance(named: .darkAqua)!, lightAppearance = NSAppearance(named: .aqua)!
    static func appearance(dark: Bool) -> NSAppearance { dark ? darkAppearance : lightAppearance }

    static func onGlass(_ color: NSColor, _ paint: PaintContext) -> CanvasColor { onGlass(color, dark: paint.isDark) }

    /// By system colour, what was on screen: dark, light (nil: not in any capture, drawn as it is).
    private static let substitutes: [(NSColor, CanvasColor?, CanvasColor?)] = [
        // Dots (sidebar, tab strip) and the Changes header's "+N": (92–94, 250–254, 130–134) against the colour's (104, 206, 103).
        (.systemGreen, CanvasColor(r: 93 / 255, g: 253 / 255, b: 132 / 255), CanvasColor(r: 33 / 255, g: 185 / 255, b: 72 / 255)),
        // The Changes header's "−N", dark only: (255, 99, 99) against (232, 82, 77).
        (.systemRed, CanvasColor(r: 1, g: 99 / 255, b: 99 / 255), nil),
        // An agent's badge asking (`AgentMark`), sidebar and tab strip.
        (.systemOrange, CanvasColor(r: 1, g: 186 / 255, b: 80 / 255), CanvasColor(r: 238 / 255, g: 128 / 255, b: 32 / 255)),
    ]

    /// SwiftUI's `.orange` filling an agent's badge: `onGlass(.systemOrange, dark:)`; on a selected sidebar row's pill,
    /// whose glass lights it further (workspace.png and workspace-light.png: (254, 217, 111) and (244, 133, 37)).
    static func askingOrange(dark: Bool, selected: Bool = false) -> CanvasColor {
        guard selected else { return onGlass(.systemOrange, dark: dark) }
        return dark ? CanvasColor(r: 254 / 255, g: 217 / 255, b: 111 / 255) : CanvasColor(r: 244 / 255, g: 133 / 255, b: 37 / 255)
    }
}

private extension CanvasColor {
    /// The same colour, give or take a 255th in each channel.
    func isNear(_ other: CanvasColor) -> Bool { abs(r - other.r) < 0.01 && abs(g - other.g) < 0.01 && abs(b - other.b) < 0.01 }
}
