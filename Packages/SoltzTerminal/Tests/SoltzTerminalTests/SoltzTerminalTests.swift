// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzVT
@testable import SoltzTerminal
import Synchronization
import Testing

@MainActor private func model(onInput: @escaping @Sendable (Data) -> Void = { _ in },
                              onResize: @escaping @Sendable (SoltzTerminalSize) -> Void = { _ in }) -> SoltzTerminalModel {
    SoltzTerminalModel(onInput: onInput, onResize: onResize)
}

/// Lets what a terminal handed on to the main thread arrive there.
@MainActor private func settled() async {
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
}

@Test func aFontSettingIsOneALineCanBeDrawnAt() {
    #expect(SoltzTerminalModel.font(family: " SF Mono\n", size: 14, lineHeight: 1.2) == ("SF Mono", 14, 1.2))
    #expect(SoltzTerminalModel.font(family: "  ", size: 13, lineHeight: 1) == (nil, 13, 1))
    // Synced settings can hold anything.
    #expect(SoltzTerminalModel.font(family: nil, size: .nan, lineHeight: -3) == (nil, 13, 1))
    #expect(SoltzTerminalModel.font(family: nil, size: 1e9, lineHeight: 1e9) == (nil, 200, 4))
}

@MainActor @Test func theTerminalHasThePaletteOfEachAppearance() throws {
    let model = model()
    let frame = try #require(VTFrame())
    func colours() -> (VTColor, VTColor) {
        model.view.withTerminal { _ = frame.update(from: $0) }
        return (frame.background, frame.foreground)
    }
    model.colour(dark: false)
    #expect(colours() == (0xF7F7F7, 0x000000))
    model.colour(dark: true)
    #expect(colours() == (0x212121, 0xD0D0D0))
    // The dark palette's grey is lighter than Afterglow's own, which is the shade of the glass it is on.
    model.feed(Data("\u{1b}[90mx".utf8))
    model.view.withTerminal { _ = frame.update(from: $0) }
    var grey: VTColor?
    frame.eachRow(dirtyOnly: false) { _, cells in grey = grey ?? cells.first?.foreground }
    #expect(grey == 0x969696)
    #expect(model.setFont(family: nil, size: 15, lineHeight: 1))
}

/// The system going light or dark by itself, as Auto does at sunset, with the app following it: no setting changed,
/// and the terminals take the other palette all the same.
@MainActor @Test func theTerminalFollowsTheSystemGoingDarkOrLightByItself() async throws {
    let app = NSApplication.shared
    let before = app.appearance
    defer { app.appearance = before }
    app.appearance = NSAppearance(named: .aqua)
    let model = model()
    let frame = try #require(VTFrame())
    func foreground() -> VTColor? {
        model.view.withTerminal { _ = frame.update(from: $0) }
        return frame.foreground
    }
    #expect(foreground() == 0x000000)
    app.appearance = NSAppearance(named: .darkAqua) // what the system's own switch does to the app's effective one
    await settled()
    #expect(foreground() == 0xD0D0D0)
    app.appearance = NSAppearance(named: .aqua)
    await settled()
    #expect(foreground() == 0x000000)
}

/// Selected text reads clearly on its selection, in both appearances: the pair is the system's, and at least WCAG's
/// 4.5:1 apart.
@MainActor @Test func selectedTextContrastsWithItsSelection() {
    func luminance(_ colour: VTColor) -> Double {
        func linear(_ part: UInt8) -> Double {
            let c = Double(part) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(colour.red) + 0.7152 * linear(colour.green) + 0.0722 * linear(colour.blue)
    }
    for dark in [false, true] {
        guard let pair = SoltzTerminalModel.selection(dark: dark) else {
            Issue.record("no selection colours")
            continue
        }
        let (a, b) = (luminance(pair.background), luminance(pair.text))
        #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) >= 4.5, "\(pair.text) on \(pair.background)")
    }
}

@Test func aFolderIsTakenFromAShellOnThisMacOnly() {
    #expect(SoltzTerminalModel.folder("file:///Users/me/a%20b") == "/Users/me/a b")
    #expect(SoltzTerminalModel.folder("file://localhost/tmp") == "/tmp")
    #expect(SoltzTerminalModel.folder("file://\(ProcessInfo.processInfo.hostName)/tmp") == "/tmp")
    // What a shell on a host says is no folder here, and a host can print anything.
    #expect(SoltzTerminalModel.folder("file://prod-web-01/etc") == nil)
    #expect(SoltzTerminalModel.folder("https://example.com/etc") == nil)
    // A shell prints its folder as it is: a sign in a name is the name's, and a path with a control character is none.
    #expect(SoltzTerminalModel.folder("file:///Users/me/C# work?/50% off") == "/Users/me/C# work?/50% off")
    #expect(SoltzTerminalModel.folder("file:///tmp/a%0Ab") == nil)
    #expect(SoltzTerminalModel.folder("file:///tmp/a%1B%5D2;x%07") == nil)
    #expect(SoltzTerminalModel.folder("/etc") == nil)
    #expect(SoltzTerminalModel.folder("") == nil)
}

@MainActor @Test func whatAProgramTellsReachesTheApp() async {
    let model = model()
    var titles: [String] = [], folders: [String] = [], calls: [String?] = [], attention: [Bool] = []
    model.onTitleChange = { titles.append($0) }
    model.onWorkingDirectoryChange = { folders.append($0) }
    model.onCall = { calls.append($0) }
    model.onAttention = { attention.append($0) }
    let said = "\u{1b}]2;one\u{7}\u{1b}]2;one\u{7}\u{1b}]2;two\u{7}" // a title, the same again, another
        + "\u{1b}]7;file:///tmp\u{7}\u{1b}]7;file://elsewhere/etc\u{7}"
        + "\u{7}\u{1b}]9;done\u{7}\u{1b}]777;notify;Build;finished\u{7}"
    model.feed(Data(said.utf8))
    await settled()
    #expect(titles == ["one", "two"])
    #expect(folders == ["/tmp"])
    #expect(calls == [nil, "done"]) // the second notification within the second is not passed on
    #expect(attention == [true, true]) // in no window, it has no keys
    #expect(model.readScreenText() == nil) // nor a screen anybody could read
}

@MainActor @Test func aTerminalIsCalledByItsShellsFolderUntilAProgramNamesIt() async {
    let model = model()
    var titles: [String] = []
    model.onTitleChange = { titles.append($0) }
    // A folder, another, a program's title, a folder under it, and the title given up.
    model.feed(Data("\u{1b}]7;file:///tmp\u{7}\u{1b}]7;file:///var\u{7}\u{1b}]2;vim\u{7}\u{1b}]7;file:///etc\u{7}\u{1b}]2;\u{7}".utf8))
    await settled()
    #expect(titles == ["/tmp", "/var", "vim", "/etc"])
}

@MainActor @Test func aHostCannotRingWithoutEnd() async {
    let model = model()
    var calls = 0
    model.onCall = { _ in calls += 1 }
    model.feed(Data(String(repeating: "\u{7}", count: 5000).utf8))
    model.feed(Data(String(repeating: "\u{1b}]9;again\u{7}", count: 500).utf8))
    await settled()
    #expect(calls == 2) // one bell and one notification
}

@MainActor @Test func aClosedTerminalTellsNothing() async {
    let model = model()
    var told = 0
    model.onTitleChange = { _ in told += 1 }
    model.close()
    model.feed(Data("\u{1b}]2;late\u{7}".utf8))
    await settled()
    #expect(told == 0 && !model.isShown)
}

@MainActor @Test func itsProgramIsToldOfAGridThatChangedAndWhatItAsksIsAnswered() async {
    let sizes = Mutex([SoltzTerminalSize]())
    let answers = Mutex(Data())
    let model = model(onInput: { bytes in answers.withLock { $0.append(bytes) } }, onResize: { size in sizes.withLock { $0.append(size) } })
    model.view.setFrameSize(NSSize(width: 400, height: 200))
    model.view.setFrameSize(NSSize(width: 400, height: 200))
    model.view.setFrameSize(NSSize(width: 600, height: 300))
    let told = sizes.withLock { $0 }
    #expect(told.count == 2 && told[0].columns < told[1].columns && told[0].rows < told[1].rows)
    model.feed(Data("\u{1b}[c".utf8)) // what are you?
    #expect(answers.withLock { String(decoding: $0, as: UTF8.self) } == "\u{1b}[?62;22;52c")
    model.feed(Data("typed\r\n".utf8))
    #expect(model.view.withTerminal { $0.text() } == "typed")
}
