// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
@testable import SoltzVT

/// A terminal, and what it answered the program in it.
private func answering(_ written: String, columns: UInt16 = 20, rows: UInt16 = 4, before: (VTTerminal) -> Void = { _ in }) throws -> [String] {
    let terminal = try #require(VTTerminal(columns: columns, rows: rows))
    var answers: [String] = []
    terminal.onReply = { answers.append(String(decoding: $0, as: UTF8.self)) }
    before(terminal)
    terminal.write(Data(written.utf8))
    return answers
}

@Test func aProgramsTitleIsToldAndItsEndIsNoBell() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    var titles: [String] = [], bells = 0
    terminal.onTitleChange = { titles.append($0) }
    terminal.onBell = { bells += 1 }
    terminal.write(Data("\u{1b}]2;hello\u{7}\u{1b}]0;deploy@web: ~/app\u{1b}\\".utf8))
    #expect(titles == ["hello", "deploy@web: ~/app"])
    #expect(bells == 0)
}

@Test func theBellIsTold() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    var bells = 0
    terminal.onBell = { bells += 1 }
    terminal.write(Data("done\u{7}".utf8))
    #expect(bells == 1)
}

@Test func theFolderAShellReportsIsToldAsItWroteIt() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    var folders: [String] = []
    terminal.onWorkingDirectoryChange = { folders.append($0) }
    terminal.write(Data("\u{1b}]7;file://mac.local/Users/me/a%20b\u{7}\u{1b}]7;\u{7}".utf8))
    #expect(folders == ["file://mac.local/Users/me/a%20b", ""])
}

@Test func aNotificationIsToldWithWhatItSays() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    var said: [[String]] = [], bells = 0
    terminal.onNotification = { said.append([$0, $1]) }
    terminal.onBell = { bells += 1 }
    terminal.write(Data("\u{1b}]9;build done\u{7}\u{1b}]777;notify;Claude;needs you\u{1b}\\".utf8))
    #expect(said == [["", "build done"], ["Claude", "needs you"]])
    #expect(bells == 0)
}

@Test func textAProgramWantsOnTheClipboardIsHandedOverDecoded() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    var copied: [String] = []
    terminal.onClipboardWrite = { copied.append($0) }
    // "hello" for the clipboard; "secret" for X11's primary selection, which a Mac has not; what is no base64; and
    // "tmux", with no clipboard named, as tmux writes it.
    terminal.write(Data("\u{1b}]52;c;aGVsbG8=\u{7}\u{1b}]52;p;c2VjcmV0\u{7}\u{1b}]52;c;***\u{7}\u{1b}]52;;dG11eA==\u{1b}\\".utf8))
    #expect(copied == ["hello", "tmux"])
}

@Test func aProgramThatAsksToReadTheClipboardGetsNothing() throws {
    var copied: [String] = []
    let answers = try answering("\u{1b}]52;c;?\u{7}\u{1b}]52;c;?\u{1b}\\") { $0.onClipboardWrite = { copied.append($0) } }
    #expect(answers.isEmpty)
    #expect(copied.isEmpty)
}

@Test func whatItIsIsAnsweredAsTheShippedEngineDoes() throws {
    #expect(try answering("\u{1b}[c") == ["\u{1b}[?62;22;52c"])
    #expect(try answering("\u{1b}[>c") == ["\u{1b}[>1;10;0c"])
    let version = try #require(try answering("\u{1b}[>q").first)
    #expect(version.hasPrefix("\u{1b}P>|ghostty ") && version.hasSuffix("\u{1b}\\") && version.count > 14)
}

@Test func itsSizeIsAnsweredInPixelsAndInCells() throws {
    let sized: (VTTerminal) -> Void = { #expect($0.resize(columns: 80, rows: 24, cellWidth: 8, cellHeight: 16)) }
    #expect(try answering("\u{1b}[14t", before: sized) == ["\u{1b}[4;384;640t"])
    #expect(try answering("\u{1b}[16t", before: sized) == ["\u{1b}[6;16;8t"])
    #expect(try answering("\u{1b}[18t", before: sized) == ["\u{1b}[8;24;80t"])
    // Not sized yet: the grid it was made with, and no pixels.
    #expect(try answering("\u{1b}[18t") == ["\u{1b}[8;4;20t"])
}

@Test func lightOrDarkIsAnsweredAndToldToAProgramThatFollowsIt() throws {
    #expect(try answering("\u{1b}[?996n") == ["\u{1b}[?997;2n"])
    #expect(try answering("\u{1b}[?996n") { $0.isDark = true } == ["\u{1b}[?997;1n"])

    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    var answers: [String] = []
    terminal.onReply = { answers.append(String(decoding: $0, as: UTF8.self)) }
    terminal.isDark = true
    #expect(answers.isEmpty) // nobody asked to be told
    terminal.write(Data("\u{1b}[?2031h".utf8))
    terminal.isDark = false
    terminal.isDark = false
    #expect(answers == ["\u{1b}[?997;2n"])
}

@Test func aFrameAProgramHasNotFinishedIsNotToBeDrawn() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    #expect(!terminal.isSynchronized)
    terminal.write(Data("\u{1b}[?2026hhalf".utf8))
    #expect(terminal.isSynchronized)
    terminal.write(Data(" a frame\u{1b}[?2026l".utf8))
    #expect(!terminal.isSynchronized)
    // A resize ends a frame its program never finished.
    terminal.write(Data("\u{1b}[?2026h".utf8))
    terminal.resize(columns: 30, rows: 4, cellWidth: 8, cellHeight: 16)
    #expect(!terminal.isSynchronized)
}

@Test func theAlternateScreenAndAnyModeCanBeAsked() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 4))
    #expect(!terminal.isAlternateScreen && !terminal.mode(2004))
    terminal.write(Data("\u{1b}[?1049h\u{1b}[?2004h\u{1b}[4h".utf8))
    #expect(terminal.isAlternateScreen && terminal.mode(2004))
    #expect(terminal.mode(4, ansi: true) && !terminal.mode(4)) // insert mode is ANSI 4; DEC 4 is another
    terminal.write(Data("\u{1b}[?1049l".utf8))
    #expect(!terminal.isAlternateScreen)
}

@Test func whatScrolledOffIsKeptWellPastThePageTheLibraryKeeps() throws {
    let terminal = try #require(VTTerminal(columns: 80, rows: 24))
    let line = String(repeating: "x", count: 70)
    for number in 0..<40000 { terminal.write(Data("\(number) \(line)\r\n".utf8)) }
    #expect(terminal.text()?.hasPrefix("0 \(line)\n") == true)
}

@Test func aFrameAProgramNeverFinishedCanBeEndedForIt() throws {
    let terminal = try #require(VTTerminal(columns: 20, rows: 3))
    terminal.write(Data("\u{1b}[?2026h".utf8))
    terminal.write(Data("\r\n$ the shell, after the program died".utf8))
    #expect(terminal.isSynchronized)
    terminal.endSynchronized()
    #expect(!terminal.isSynchronized)
}
