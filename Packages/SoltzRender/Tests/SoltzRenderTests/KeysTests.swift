// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Foundation
import SoltzVT
import Testing
@testable import SoltzRender

/// What a surface sent its program.
private final class Sent: @unchecked Sendable {
    var bytes = Data()
    /// What was sent since last asked.
    var text: String {
        defer { bytes = Data() }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// A surface in no window, whose program has written `output`.
@MainActor private func surface(after output: String = "") throws -> (TerminalSurface, Sent) {
    let (surface, sent) = (try #require(TerminalSurface()), Sent())
    surface.onInput = { sent.bytes.append($0) }
    surface.feed(Data(output.utf8))
    return (surface, sent)
}

/// A key as AppKit would hand it over. `characters` is what AppKit says it typed: a private character for an arrow,
/// a control character with Control.
@MainActor private func key(_ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [],
                            _ type: NSEvent.EventType = .keyDown) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: 0, context: nil,
                                  characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
}

@MainActor @Test func appKitsKeyIsTheEncodersWithoutControlOrPrivateCharacters() throws {
    let up = TerminalSurface.key(try key(126, "\u{F700}"), action: .press)
    #expect(up.keyCode == 126 && up.mods == [] && up.action == .press)
    #expect(TerminalSurface.text(try key(126, "\u{F700}")) == "")
    #expect(TerminalSurface.text(try key(36, "\r")) == "")
    #expect(TerminalSurface.text(try key(51, "\u{7f}")) == "")

    let capital = try key(0, "A", .shift)
    #expect(TerminalSurface.text(capital) == "A")
    #expect(TerminalSurface.key(capital, action: .repeat).consumed == .shift)

    // Control-C comes from AppKit as U+0003; the encoder is given the key's letter, whatever the layout has there.
    let interrupt = try key(8, "\u{03}", .control)
    let letter = try #require(TerminalSurface.text(interrupt).unicodeScalars.first)
    #expect(letter.value > 0x20)
    #expect(TerminalSurface.key(interrupt, action: .press).mods == .control)
    #expect(TerminalSurface.key(interrupt, action: .press).consumed == [])

    // Option as Alt: held, and no part of what the layout typed.
    let alt = TerminalSurface.key(try key(11, "∫", .option), action: .press, typedWith: [])
    #expect(alt.mods == .alt && alt.consumed == [])
}

@MainActor @Test func aKeyGoesToTheProgramAsItsModesHaveIt() throws {
    let (plain, sent) = try surface()
    plain.keyDown(with: try key(126, "\u{F700}"))
    #expect(sent.text == "\u{1b}[A")
    plain.keyUp(with: try key(126, "\u{F700}", [], .keyUp))
    #expect(sent.text == "")

    // vim's cursor keys, and the kitty protocol with releases and modifiers as keys of their own.
    let (asked, told) = try surface(after: "\u{1b}[?1h")
    asked.keyDown(with: try key(126, "\u{F700}"))
    #expect(told.text == "\u{1b}OA")
    asked.feed(Data("\u{1b}[>11u".utf8))
    asked.keyUp(with: try key(53, "\u{1b}", [], .keyUp))
    #expect(told.text == "\u{1b}[27;1:3u")
    let leftShift = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | UInt(NX_DEVICELSHIFTKEYMASK))
    asked.flagsChanged(with: try key(56, "", leftShift, .flagsChanged))
    #expect(told.text == "\u{1b}[57441;2u")
    asked.flagsChanged(with: try key(56, "", [], .flagsChanged))
    #expect(told.text == "\u{1b}[57441;1:3u")
}

@MainActor @Test func aPasteThatCouldRunCommandsIsTheUsersCall() throws {
    let (bare, sent) = try surface()
    bare.paste(text: "ls -la")
    #expect(sent.text == "ls -la")
    bare.paste(text: "rm -rf build\n") // nobody to ask
    #expect(sent.text == "")
    var asked: [String] = []
    bare.onUnsafePaste = { text, paste in
        asked.append(text)
        paste()
    }
    bare.paste(text: "rm -rf build\n")
    #expect(asked == ["rm -rf build\n"])
    #expect(sent.text == "rm -rf build\r")

    // A shell that brackets its pastes takes the line end as text: nothing to ask.
    let (bracketed, taken) = try surface(after: "\u{1b}[?2004h")
    bracketed.onUnsafePaste = { _, _ in Issue.record("asked about a bracketed paste") }
    bracketed.paste(text: "ls\nexit")
    #expect(taken.text == "\u{1b}[200~ls\nexit\u{1b}[201~")
}

@MainActor @Test func theKeysComingAndGoingAreToldToAProgramThatAsked() throws {
    let (deaf, nothing) = try surface()
    deaf.focus(true)
    deaf.focus(false)
    #expect(nothing.text == "")

    let (listening, sent) = try surface(after: "\u{1b}[?1004h")
    // In no window, so without the keys: becoming the one typed in is not having them yet.
    #expect(listening.becomeFirstResponder())
    #expect(sent.text == "")
    listening.focus(true)
    #expect(sent.text == "\u{1b}[I")
    #expect(listening.resignFirstResponder())
    #expect(sent.text == "\u{1b}[O")
}

@MainActor @Test func whatAnInputMethodHoldsIsMarkedAndWhatItCommitsIsSent() throws {
    let (surface, sent) = try surface()
    let nowhere = NSRange(location: NSNotFound, length: 0)
    surface.setMarkedText("ㅎ", selectedRange: nowhere, replacementRange: nowhere)
    surface.setMarkedText(NSAttributedString(string: "하"), selectedRange: nowhere, replacementRange: nowhere)
    #expect(surface.keys.marked == "하" && surface.hasMarkedText() && surface.markedRange() == NSRange(location: 0, length: 1))
    #expect(sent.text == "")

    surface.insertText("한", replacementRange: nowhere)
    #expect(surface.keys.marked == "" && !surface.hasMarkedText())
    #expect(sent.text == "한")

    // During a key the text waits for `keyDown`, which sends it with that key.
    surface.keys.committed = []
    surface.insertText("é", replacementRange: nowhere)
    #expect(surface.keys.committed == ["é"])
    #expect(sent.text == "")
}

@MainActor @Test func typingComesBackDownFromTheScrollbackAndAModifierDoesNot() throws {
    // More lines than the screen has, for a program that hears of modifiers too (the kitty protocol, all of it).
    let lines = (1 ... 60).map { "line \($0)\r\n" }.joined()
    let (surface, sent) = try surface(after: lines + "\u{1b}[>11u")
    func isAtBottom() -> Bool { surface.withTerminal { $0.isAtBottom } }

    surface.withTerminal { $0.scroll(rows: -10) }
    let leftShift = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | UInt(NX_DEVICELSHIFTKEYMASK))
    surface.flagsChanged(with: try key(56, "", leftShift, .flagsChanged)) // Shift, as held to select up there
    #expect(sent.text != "" && !isAtBottom())
    surface.keyDown(with: try key(126, "\u{F700}"))
    #expect(sent.text != "" && isAtBottom())

    surface.withTerminal { $0.scroll(rows: -10) }
    surface.paste(text: "ls")
    #expect(isAtBottom())
}

@MainActor @Test func aDroppedFilesPathIsOneWordToAShell() {
    #expect(TerminalSurface.escaped("/Users/me/My Files/a(1)&b's.txt") == "/Users/me/My\\ Files/a\\(1\\)\\&b\\'s.txt")
    #expect(TerminalSurface.escaped("/plain/path-1.txt") == "/plain/path-1.txt")
}
