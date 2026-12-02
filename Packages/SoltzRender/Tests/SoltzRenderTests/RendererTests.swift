// SPDX-License-Identifier: AGPL-3.0-only
import CoreGraphics
import Foundation
import Metal
import SoltzVT
import Testing
@testable import SoltzRender

/// A terminal with `text` written to it, in white on black so a test knows which pixel is which, and its picture.
@MainActor private struct Drawn {
    let terminal: VTTerminal
    let frame: VTFrame
    let renderer: TerminalRenderer
    let wide, high: Int

    init(_ text: String, columns: UInt16 = 20, rows: UInt16 = 2, renderer: TerminalRenderer? = nil) throws {
        terminal = try #require(VTTerminal(columns: columns, rows: rows))
        frame = try #require(VTFrame())
        self.renderer = try #require(renderer ?? TerminalRenderer(pointSize: 13, scale: 2))
        (wide, high) = (Int(self.renderer.cell.width), Int(self.renderer.cell.height))
        terminal.setForeground(VTColor(red: 255, green: 255, blue: 255))
        terminal.setBackground(VTColor(red: 0, green: 0, blue: 0))
        write(text)
    }

    /// The lines whose pixels the text changed.
    @discardableResult
    func write(_ text: String) -> IndexSet {
        terminal.write(Data(text.utf8))
        defer { frame.clean() }
        return renderer.prepare(frame, dirty: frame.update(from: terminal))
    }

    func image() throws -> CGImage { try #require(renderer.image(width: wide * frame.columns, height: high * frame.rows)) }

    /// Every pixel of a cell, each blue, green, red, alpha.
    func cell(_ column: Int, _ row: Int = 0) throws -> [[UInt8]] {
        let image = try image()
        return (0 ..< high).flatMap { y in (0 ..< wide).map { x in pixel(image, x: column * wide + x, y: row * high + y) } }
    }
}

private let white: [UInt8] = [255, 255, 255, 255], black: [UInt8] = [0, 0, 0, 255], clear: [UInt8] = [0, 0, 0, 0]

@MainActor @Test func anEmojiKeepsItsColours() throws {
    let drawn = try Drawn("🙂 M")
    let face = try drawn.cell(0) + drawn.cell(1)
    #expect(face.contains { $0[3] > 200 && abs(Int($0[2]) - Int($0[0])) > 60 }, "the emoji is grey") // yellow: red without blue
    #expect(try drawn.cell(3).allSatisfy { $0[0] == $0[1] && $0[1] == $0[2] }, "a letter has a colour")
}

@MainActor @Test func aBlockCursorLeavesTheLetterUnderItToBeRead() throws {
    let drawn = try Drawn("M\r") // the cursor back on the M
    var cell = try drawn.cell(0)
    #expect(cell.contains(white) && cell.contains(black) && !cell.contains(clear)) // the block, and the letter dark in it

    drawn.renderer.cursorVisible = false // the dark half of a blink: the letter as it is without a cursor
    cell = try drawn.cell(0)
    #expect(cell.contains(white) && cell.contains(clear) && !cell.contains(black))

    drawn.renderer.cursorVisible = true
    drawn.terminal.setCursorColor(VTColor(red: 255, green: 0, blue: 0))
    drawn.write("")
    #expect(try drawn.cell(0).contains([0, 0, 255, 255]), "the cursor is not in its own colour")
}

@MainActor @Test func textBeingComposedStandsWhereTheCursorWas() throws {
    let drawn = try Drawn("ab")
    #expect(try drawn.cell(2).allSatisfy { $0 == white }) // the block cursor, on nothing
    drawn.renderer.preedit = "か"
    drawn.write("")
    // Two cells of the background with the text and its underline on them, and no cursor after.
    for column in 2 ... 3 {
        let cell = try drawn.cell(column)
        #expect(cell.contains(white) && cell.contains(black) && !cell.contains(clear))
    }
    #expect(try drawn.cell(4).allSatisfy { $0 == clear })
}

@MainActor @Test func renderersOfOneFontShareItsGlyphsAndThePipeline() async throws {
    await Task.detached { TerminalRenderer.warm() }.value // from a thread that is not the one that draws
    let a = try #require(TerminalRenderer(pointSize: 13, scale: 2))
    let b = try #require(TerminalRenderer(pointSize: 13, scale: 2, lineHeight: 1.3))
    let other = try #require(TerminalRenderer(pointSize: 11, scale: 2))
    #expect(a.atlas === b.atlas && a.shared === b.shared)
    #expect(a.atlas !== other.atlas && a.shared === other.shared)
    #expect(a.atlas.texture === b.atlas.texture)
}

@MainActor @Test func boxLinesMeetAcrossCellsAtAnyLineHeight() throws {
    for lineHeight in [1.0, 1.45] {
        let renderer = try #require(TerminalRenderer(pointSize: 13, scale: 2, lineHeight: lineHeight))
        let drawn = try Drawn("│─╮\r\n│─┃", renderer: renderer)
        #expect(drawn.high == Int((renderer.atlas.cell.height * lineHeight).rounded()))
        let image = try drawn.image()
        // The vertical line: one column of pixels solid from the top of the first line to the bottom of the second.
        let x = try #require((0 ..< drawn.wide).first { pixel(image, x: $0, y: 0)[3] == 255 })
        #expect((0 ..< drawn.high * 2).allSatisfy { pixel(image, x: x, y: $0) == white }, "a gap in │ at line height \(lineHeight)")
        // The horizontal one reaches both sides of its cell, and the rounded corner after it goes on from there.
        let y = try #require((0 ..< drawn.high).first { pixel(image, x: drawn.wide, y: $0)[3] == 255 })
        #expect((drawn.wide ..< drawn.wide * 2).allSatisfy { pixel(image, x: $0, y: y) == white })
        #expect(pixel(image, x: drawn.wide * 2, y: y)[3] > 200)
        // And the corner's other end is over the heavy line under it.
        #expect((drawn.wide * 2 ..< drawn.wide * 3).contains {
            pixel(image, x: $0, y: drawn.high - 1)[3] > 200 && pixel(image, x: $0, y: drawn.high)[3] == 255
        })
    }
}

@MainActor @Test func aPaletteColourGivenToTheTerminalIsTheCellsBackground() throws {
    let drawn = try Drawn("")
    drawn.terminal.setPalette([VTColor(red: 0, green: 0, blue: 0), VTColor(red: 200, green: 30, blue: 40)])
    drawn.write("\u{1b}[41m \u{1b}[44m日\u{1b}[0m")
    #expect(try drawn.cell(0).allSatisfy { $0 == [40, 30, 200, 255] })
    // A wide character's background is behind both of its cells.
    #expect(try (drawn.cell(1) + drawn.cell(2)).allSatisfy { $0[3] == 255 })
    #expect(try drawn.cell(2)[0] == drawn.cell(1)[0])
}

@MainActor @Test func anUnderlineHasItsKindAndItsOwnColour() throws {
    let drawn = try Drawn("\u{1b}[4:3;58;2;255;0;0mM\u{1b}[0m \u{1b}[4:2mM\u{1b}[0m \u{1b}[4mM")
    let red: ([UInt8]) -> Bool = { $0[2] > 200 && $0[0] < 40 && $0[1] < 40 }
    #expect(try drawn.cell(0).contains(where: red) && drawn.cell(0).contains(white)) // a red wave under a white letter
    #expect(try !drawn.cell(2).contains(where: red))
    // Two lines are more of the bottom of a cell than one.
    let under: (Int) throws -> Int = { column in try drawn.cell(column).suffix(drawn.wide * 8).count { $0 == white } }
    #expect(try under(2) > under(4) && under(4) >= drawn.wide)
}

@MainActor @Test func anAtlasWithNoRoomLeftStartsOverAndDrawsTheSame() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let shared = try #require(RenderResources.shared(for: device))
    let small = try #require(GlyphAtlas(device: shared.device, fontName: nil, size: 26, side: 128))
    let drawn = try Drawn("", columns: 100, renderer: TerminalRenderer(shared: shared, atlas: small))
    // More glyphs than it holds, then others, which fit once it has let the first go.
    let ascii = String((33 ..< 127).map { Character(UnicodeScalar($0)) })
    drawn.write(ascii + "\r\n\u{1b}[1m" + ascii + "\u{1b}[0m")
    #expect(small.generation > 0)
    let text = "\u{1b}[2J\u{1b}[H\u{1b}[3mSOLTZ on glass\u{1b}[0m"
    drawn.write(text)
    #expect(!small.isFull)

    let roomy = try Drawn(text, columns: 100)
    #expect(roomy.renderer.atlas !== small)
    #expect(try drawn.image().dataProvider?.data as Data? == roomy.image().dataProvider?.data as Data?)
}

@MainActor @Test func aLineClearedInAColourHasItToItsEnd() throws {
    // What vim and htop fill their bars with: no text, no style, only what the line was erased in.
    let drawn = try Drawn("\u{1b}[48;2;0;0;255m\u{1b}[K\u{1b}[0m")
    #expect(try drawn.cell(19).allSatisfy { $0 == [255, 0, 0, 255] })
    #expect(try drawn.cell(19, 1).allSatisfy { $0 == clear })
}

@MainActor @Test func selectedTextIsTheTerminalsColoursChangedPlacesOrTheSelectionsOwn() throws {
    let drawn = try Drawn("\u{1b}[31mM")
    drawn.terminal.selectAll()
    _ = drawn.frame.update(from: drawn.terminal)
    drawn.renderer.prepare(drawn.frame, dirty: .full)
    var cell = try drawn.cell(0)
    #expect(cell.contains(white) && cell.contains(black) && !cell.contains(clear)) // dark on light, not red on it

    drawn.renderer.selection = (VTColor(red: 0, green: 0, blue: 255), VTColor(red: 255, green: 255, blue: 0))
    drawn.renderer.prepare(drawn.frame, dirty: .full)
    cell = try drawn.cell(0)
    #expect(cell.contains([255, 0, 0, 255]) && cell.contains([0, 255, 255, 255]) && !cell.contains(white))
}

@MainActor @Test func signsSideBySideAreJoinedAsTheFontJoinsThemButNotUnderTheCursor() throws {
    /// How much ink the first two cells have, the cursor hidden so only the text is counted.
    func ink(_ text: String) throws -> Int {
        let drawn = try Drawn("\u{1b}[?25l" + text)
        let image = try #require(drawn.renderer.image(width: drawn.wide * 20, height: drawn.high * 2))
        return (0 ..< drawn.wide * 2).reduce(0) { sum, x in (0 ..< drawn.high).reduce(sum) { $0 + Int(pixel(image, x: x, y: $1)[3]) } }
    }
    // The built-in font draws -> as one arrow: other ink than a dash and a wedge apart, which is what two signs of
    // two colours are, a shade apart here.
    let (joined, apart) = (try ink("->"), try ink("-\u{1b}[38;2;255;255;254m>"))
    #expect(joined != apart)
    // Letters are never a run, and a sign alone is itself.
    #expect(try ink("ab") == ink("a\u{1b}[38;2;255;255;254mb"))
    // Under the cursor each sign is as it was typed: the cursor back on the wedge, shown as a bar to leave the ink alone.
    let under = try Drawn("->\u{8}\u{1b}[6 q")
    under.renderer.cursorVisible = false
    let image = try #require(under.renderer.image(width: under.wide * 20, height: under.high * 2))
    let seen = (0 ..< under.wide * 2).reduce(0) { sum, x in (0 ..< under.high).reduce(sum) { $0 + Int(pixel(image, x: x, y: $1)[3]) } }
    #expect(seen == apart)
}

@MainActor @Test func aCopyIsConfirmedByALightAcrossWhatIsSelectedAndNothingElse() throws {
    let drawn = try Drawn("\u{1b}[?25lcopied text\r\nleft alone")
    // The first line selected, by a drag along it: the terminal has to know its cells' size for that.
    drawn.terminal.resize(columns: 20, rows: 2, cellWidth: UInt32(drawn.wide), cellHeight: UInt32(drawn.high))
    let (gesture, middle) = (try #require(VTGesture(drawn.terminal)), Double(drawn.high) / 2)
    gesture.press(at: VTPoint(x: 1, y: middle))
    gesture.drag(to: VTPoint(x: Double(drawn.wide) * 11, y: middle))
    gesture.release(at: VTPoint(x: Double(drawn.wide) * 11, y: middle))
    /// The blue of every pixel of a line added up: its text and its ground alike.
    func light(_ row: Int) throws -> Int {
        drawn.renderer.prepare(drawn.frame, dirty: drawn.frame.update(from: drawn.terminal))
        let image = try drawn.image()
        return (0 ..< drawn.wide * 20).reduce(0) { sum, x in (0 ..< drawn.high).reduce(sum) { $0 + Int(pixel(image, x: x, y: row * drawn.high + $1)[0]) } }
    }
    let (plain, other) = (try light(0), try light(1))
    drawn.renderer.shine = 0.5 // half way across
    #expect(try light(0) < plain) // on white, which this selection is, it is a shade: light would not be seen
    #expect(try light(1) == other)
    drawn.renderer.shine = nil
    #expect(try light(0) == plain)
}

@MainActor @Test func linesWrittenAgainAsTheyWereChangeNoPixel() throws {
    // An agent's spinner line, erased and written again whole, as its live region is.
    let drawn = try Drawn("", columns: 20, rows: 3)
    #expect(drawn.write("\r\u{1b}[2K✻ working") == [0])
    #expect(drawn.write("\r\u{1b}[2K✻ working").isEmpty)
    #expect(drawn.write("\r\u{1b}[2K✶ working") == [0]) // a cell that changed, and only its line
    #expect(drawn.write("\r\n") == [0, 1]) // the cursor moved down a line: where it was and where it is
    #expect(drawn.write("").isEmpty)
    drawn.renderer.cursorVisible = false // the dark half of a blink
    #expect(drawn.write("") == [1])
}

@MainActor @Test func theLightOfACopyChangesTheLinesItCrosses() throws {
    let drawn = try Drawn("\u{1b}[?25lcopied\r\n\r\n\r\n\r\nleft alone", columns: 20, rows: 6)
    drawn.terminal.selectAll()
    #expect(!drawn.write("").isEmpty)
    #expect(drawn.write("").isEmpty)
    drawn.renderer.shine = 0.5
    #expect(drawn.write("") == IndexSet(0 ..< 6)) // selected: every line, and what swells with it
    drawn.renderer.shine = nil
    #expect(drawn.write("") == IndexSet(0 ..< 6))
    #expect(drawn.write("").isEmpty)
}

@MainActor @Test func aPictureDrawnInBandsIsThePictureDrawnWhole() throws {
    // Glyphs that hang over a line's edge, box lines that meet across it, an emoji, a background to the line's end.
    let drawn = try Drawn("\u{1b}[?2027hgjpqy ÅÉ ┃╭─╮ 🙂 👍🏽\r\n\u{1b}[4:3mcurly\u{1b}[0m ┃│ ╰─╯ ▰▱\r\n\u{1b}[44m\u{1b}[K日本\u{1b}[0m\r\n▁▂▃█ ⏺ ✳",
                          columns: 20, rows: 5)
    let (width, height) = (drawn.wide * 20, drawn.high * 5)
    func same() -> Bool {
        let whole = drawn.renderer.image(width: width, height: height)?.dataProvider?.data as Data?
        return [1, 2, 3].allSatisfy { rows in
            drawn.renderer.image(width: width, height: height, band: drawn.high * rows)?.dataProvider?.data as Data? == whole
        }
    }
    #expect(same())
    // And the light of a copy, which leans down the whole picture, with what is selected swelling about its middle.
    drawn.terminal.selectAll()
    drawn.renderer.shine = 0.4
    drawn.write("")
    #expect(same())
}

/// An image a program sends (kitty graphics) is drawn where it was placed and at the size it asked for, its lines are
/// presented when it comes and when it goes, and the text it is behind or over is drawn in the library's order.
@MainActor @Test func anImageIsDrawnWhereItsProgramPlacedIt() throws {
    let terminal = try #require(VTTerminal(columns: 10, rows: 4))
    let (frame, renderer) = (try #require(VTFrame()), try #require(TerminalRenderer(pointSize: 13, scale: 2)))
    let (wide, high) = (Int(renderer.cell.width), Int(renderer.cell.height))
    #expect(terminal.resize(columns: 10, rows: 4, cellWidth: UInt32(wide), cellHeight: UInt32(high)))
    func draw(_ output: String) throws -> (IndexSet, CGImage) {
        terminal.write(Data(output.utf8))
        let dirty = frame.update(from: terminal)
        for image in frame.images where renderer.needsPixels(image) {
            terminal.withImagePixels(id: image.id) { renderer.upload(image, width: $0, height: $1, rgba: $2) }
        }
        defer { frame.clean() }
        let changed = renderer.prepare(frame, dirty: dirty)
        return (changed, try #require(renderer.image(width: wide * 10, height: high * 4)))
    }
    func colour(_ picture: CGImage, column: Int, row: Int) -> [UInt8] { pixel(picture, x: column * wide + wide / 2, y: row * high + high / 2) }
    _ = try draw("")

    // One red pixel, two cells wide and a line high, on the second line from the third column: over no text.
    let red = Data([255, 0, 0, 255]).base64EncodedString()
    var (changed, picture) = try draw("\r\n  \u{1b}_Ga=T,f=32,i=1,s=1,v=1,c=2,r=1,C=1;\(red)\u{1b}\\")
    #expect(changed.contains(1) && !changed.contains(3))
    #expect(colour(picture, column: 2, row: 1) == [0, 0, 255, 255] && colour(picture, column: 3, row: 1) == [0, 0, 255, 255]) // BGRA
    #expect(colour(picture, column: 4, row: 1) == clear && colour(picture, column: 2, row: 0) == clear)

    // Deleted: its line is presented again, and is clear.
    (changed, picture) = try draw("\u{1b}_Ga=d,d=A\u{1b}\\")
    #expect(changed.contains(1) && colour(picture, column: 3, row: 1) == clear) // column 2 has the cursor
}
