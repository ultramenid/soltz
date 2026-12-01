// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import SoltzVT

/// The Mac's key codes of the keys pressed here.
private let (keyB, keyC, escape, up, leftShift): (UInt16, UInt16, UInt16, UInt16, UInt16) = (11, 8, 53, 126, 56)

/// A terminal a program has written `output` to, and what a key then sends that program.
private func typing(_ key: VTKeyEvent, after output: String = "", optionAsAlt: Bool = false) throws -> String {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    terminal.write(Data(output.utf8))
    let bytes = try #require(VTKeyEncoder()).encode(key, for: terminal, optionAsAlt: optionAsAlt)
    return String(decoding: bytes, as: UTF8.self)
}

@Test func anArrowIsWhatTheProgramsCursorKeyModeSays() throws {
    #expect(try typing(VTKeyEvent(keyCode: up)) == "\u{1b}[A")
    #expect(try typing(VTKeyEvent(keyCode: up), after: "\u{1b}[?1h") == "\u{1b}OA") // vim, less: application mode
    #expect(try typing(VTKeyEvent(keyCode: up, mods: .shift)) == "\u{1b}[1;2A")
}

@Test func aLetterIsItsTextAndControlMakesItsControlCharacter() throws {
    #expect(try typing(VTKeyEvent(keyCode: keyC, text: "c", unshifted: 99)) == "c")
    #expect(try typing(VTKeyEvent(keyCode: keyC, mods: .shift, consumed: .shift, text: "C", unshifted: 99)) == "C")
    #expect(try typing(VTKeyEvent(keyCode: keyC, mods: .control, text: "c", unshifted: 99)) == "\u{03}")
    // Control-/ is handed on as Control-_ (AppKit beeps at the first): the slash key still, typing an underscore.
    #expect(try typing(VTKeyEvent(keyCode: 44, mods: .control, text: "_", unshifted: 47)) == "\u{1f}")
    // Text of no key, as an input method commits, and longer than the encoder's first buffer.
    let committed = String(repeating: "한글", count: 40)
    #expect(try typing(VTKeyEvent(keyCode: nil, text: committed)) == committed)
}

@Test func optionIsAltOnlyWhereItIsSaidToBe() throws {
    let alt = VTKeyEvent(keyCode: keyB, mods: .alt, text: "b", unshifted: 98)
    #expect(try typing(alt, optionAsAlt: true) == "\u{1b}b")
    // Where Option is the layout's, the layout has typed with it and that is all the program gets.
    let layouts = VTKeyEvent(keyCode: keyB, mods: .alt, consumed: .alt, text: "∫", unshifted: 98)
    #expect(try typing(layouts) == "∫")
}

@Test func whatIsNothingToTheProgramSendsNothing() throws {
    #expect(try typing(VTKeyEvent(keyCode: leftShift, mods: .shift)) == "")
    #expect(try typing(VTKeyEvent(keyCode: keyC, action: .release, text: "c", unshifted: 99)) == "")
    #expect(try typing(VTKeyEvent(keyCode: keyC, text: "c", unshifted: 99, composing: true)) == "")
    #expect(try typing(VTKeyEvent(keyCode: keyC, mods: .command, text: "c", unshifted: 99)) == "") // ⌘C is the app's
}

@Test func theKittyProtocolTellsKeysApartOnceTheProgramTurnsItOn() throws {
    #expect(try typing(VTKeyEvent(keyCode: escape)) == "\u{1b}")
    #expect(try typing(VTKeyEvent(keyCode: escape), after: "\u{1b}[>1u") == "\u{1b}[27u")
    #expect(try typing(VTKeyEvent(keyCode: keyC, mods: .control, text: "c", unshifted: 99), after: "\u{1b}[>1u") == "\u{1b}[99;5u")
    // Releases only for a program that asked for them too (flag 2).
    #expect(try typing(VTKeyEvent(keyCode: escape, action: .release), after: "\u{1b}[>1u") == "")
    #expect(try typing(VTKeyEvent(keyCode: escape, action: .release), after: "\u{1b}[>3u") == "\u{1b}[27;1:3u")
}

@Test func aPasteIsBracketedForAProgramThatAskedAndReturnsOtherwise() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    #expect(terminal.paste("ls\nexit") == Data("ls\rexit".utf8))
    #expect(!terminal.pasteIsSafe("ls\nexit"))
    #expect(terminal.pasteIsSafe("ls -la"))

    terminal.write(Data("\u{1b}[?2004h".utf8))
    #expect(terminal.paste("ls\nexit") == Data("\u{1b}[200~ls\nexit\u{1b}[201~".utf8))
    #expect(terminal.pasteIsSafe("ls\nexit"))
    // Text that carries the end mark cannot close the paste early: its escape goes as a blank.
    #expect(terminal.paste("a\u{1b}[201~rm") == Data("\u{1b}[200~a [201~rm\u{1b}[201~".utf8))
}

@Test func focusIsReportedOnlyToAProgramThatAsked() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    #expect(terminal.focusReport(true) == nil)
    terminal.write(Data("\u{1b}[?1004h".utf8))
    #expect(terminal.focusReport(true) == Data("\u{1b}[I".utf8))
    #expect(terminal.focusReport(false) == Data("\u{1b}[O".utf8))
}

@Test func theCursorsCellFollowsWhatIsWritten() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    terminal.write(Data("one\r\ntwo".utf8))
    #expect(terminal.cursorCell == (3, 1))
}
