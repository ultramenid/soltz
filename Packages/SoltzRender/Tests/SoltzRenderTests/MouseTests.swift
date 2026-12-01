// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Foundation
import SoltzVT
import Testing
@testable import SoltzRender

/// What a surface sent its program.
private final class Told: @unchecked Sendable {
    var bytes = Data()
    /// What was sent since last asked.
    var text: String {
        defer { bytes = Data() }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// A surface in no window, 40 cells by 6, whose program has written `output`.
@MainActor private func pointed(after output: String) throws -> (TerminalSurface, Told) {
    let (surface, told) = (try #require(TerminalSurface()), Told())
    surface.setFrameSize(NSSize(width: 100, height: 100)) // makes the renderer, whose cell the next size is counted in
    let cell = try #require(surface.renderer?.cell)
    surface.setFrameSize(NSSize(width: cell.width * 40 / surface.scale, height: cell.height * 6 / surface.scale))
    #expect(surface.columns == 40 && surface.rows == 6)
    surface.onInput = { told.bytes.append($0) }
    surface.feed(Data(output.utf8))
    return (surface, told)
}

/// The pointer over a cell, `across` of the way over it, as AppKit would hand it to the view.
@MainActor private func mouse(_ type: NSEvent.EventType, on surface: TerminalSurface, _ column: Int, _ row: Int, across: CGFloat = 0.2,
                              clicks: Int = 1, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
    let cell = try #require(surface.renderer?.cell)
    let at = NSPoint(x: (CGFloat(column) + across) * cell.width / surface.scale,
                     y: surface.bounds.height - (CGFloat(row) + 0.5) * cell.height / surface.scale)
    return try #require(NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: 1, windowNumber: 0,
                                           context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
}

@MainActor private func selected(_ surface: TerminalSurface) -> String? { surface.withTerminal { $0.selectedText() } }

@MainActor @Test func aDragOverTheViewSelectsWhatIsUnderIt() throws {
    let (surface, told) = try pointed(after: "hello world\r\nsecond line")
    surface.mouseDown(with: try mouse(.leftMouseDown, on: surface, 0, 0))
    surface.mouseDragged(with: try mouse(.leftMouseDragged, on: surface, 4, 0, across: 0.8))
    surface.mouseUp(with: try mouse(.leftMouseUp, on: surface, 4, 0, across: 0.8))
    #expect(selected(surface) == "hello")
    #expect(surface.validateUserInterfaceItem(NSMenuItem(title: "Copy", action: #selector(TerminalSurface.copy(_:)), keyEquivalent: "c")))

    // Shift and a click carries it on; two clicks take a word, three the line, one takes it away.
    surface.mouseDown(with: try mouse(.leftMouseDown, on: surface, 5, 1, across: 0.8, .shift))
    #expect(selected(surface) == "hello world\nsecond")
    surface.mouseDown(with: try mouse(.leftMouseDown, on: surface, 8, 1, clicks: 2))
    #expect(selected(surface) == "line")
    surface.mouseDown(with: try mouse(.leftMouseDown, on: surface, 8, 1, clicks: 3))
    #expect(selected(surface) == "second line")
    surface.mouseDown(with: try mouse(.leftMouseDown, on: surface, 8, 1))
    surface.mouseUp(with: try mouse(.leftMouseUp, on: surface, 8, 1))
    #expect(selected(surface) == nil)
    #expect(!surface.validateUserInterfaceItem(NSMenuItem(title: "Copy", action: #selector(TerminalSurface.copy(_:)), keyEquivalent: "c")))

    surface.selectAll(nil)
    #expect(selected(surface) == "hello world\nsecond line")
    #expect(told.text == "") // none of it is the program's business
}

@MainActor @Test func aProgramThatAskedForTheMouseGetsTheClicksAndShiftKeepsThemFromIt() throws {
    let (surface, told) = try pointed(after: "hello world\u{1b}[?1002h\u{1b}[?1006h")
    surface.selectAll(nil)

    surface.mouseDown(with: try mouse(.leftMouseDown, on: surface, 3, 1))
    #expect(told.text == "\u{1b}[<0;4;2M")
    #expect(selected(surface) == nil) // what was selected went with the click
    surface.mouseDragged(with: try mouse(.leftMouseDragged, on: surface, 5, 1))
    #expect(told.text == "\u{1b}[<32;6;2M")
    // The release is the program's though Shift is down by now: it had the press.
    surface.mouseUp(with: try mouse(.leftMouseUp, on: surface, 5, 1, .shift))
    #expect(told.text == "\u{1b}[<4;6;2m")
    #expect(selected(surface) == nil)

    surface.rightMouseDown(with: try mouse(.rightMouseDown, on: surface, 0, 0))
    surface.rightMouseUp(with: try mouse(.rightMouseUp, on: surface, 0, 0))
    #expect(told.text == "\u{1b}[<2;1;1M\u{1b}[<2;1;1m")

    // With Shift the mouse is the user's again.
    surface.mouseDown(with: try mouse(.leftMouseDown, on: surface, 0, 0, .shift))
    surface.mouseDragged(with: try mouse(.leftMouseDragged, on: surface, 4, 0, across: 0.8, .shift))
    surface.mouseUp(with: try mouse(.leftMouseUp, on: surface, 4, 0, across: 0.8, .shift))
    #expect(selected(surface) == "hello" && told.text == "")
}

@MainActor @Test func aLinkIsHandedOnOnlyWithCommandAndOnlyIfABrowserOrMailOpensIt() throws {
    func link(_ address: String) -> String { "\u{1b}]8;;\(address)\u{1b}\\link\u{1b}]8;;\u{1b}\\ " }
    let (surface, _) = try pointed(after: link("https://example.com/a") + link("file:///etc/passwd") + "plain")
    var opened: [URL] = []
    surface.pointer.onLink = { opened.append($0) }
    func click(_ column: Int, _ flags: NSEvent.ModifierFlags) throws {
        surface.mouseDown(with: try mouse(.leftMouseDown, on: surface, column, 0, flags))
        surface.mouseUp(with: try mouse(.leftMouseUp, on: surface, column, 0, flags))
    }
    try click(1, [])
    try click(6, .command) // the file: a host does not get to open one here
    try click(11, .command) // no link
    #expect(opened.isEmpty)
    try click(1, .command)
    #expect(opened == [URL(string: "https://example.com/a")])
    // Command held, but dragged off the link and let go elsewhere: a selection, not a click.
    surface.mouseDown(with: try mouse(.leftMouseDown, on: surface, 12, 0, .command))
    surface.mouseDragged(with: try mouse(.leftMouseDragged, on: surface, 1, 0, .command))
    surface.mouseUp(with: try mouse(.leftMouseUp, on: surface, 1, 0, .command))
    #expect(opened.count == 1)

    #expect(TerminalSurface.opens("HTTPS://example.com") != nil && TerminalSurface.opens("mailto:a@example.com") != nil)
    for unsafe in ["file:///etc/passwd", "javascript:alert(1)", "x-apple.systempreferences:", "ssh://host", "example.com", ""] {
        #expect(TerminalSurface.opens(unsafe) == nil, "\(unsafe) was handed on")
    }
}

/// A turn of the wheel as AppKit would hand it over: by the pixel, as a trackpad tells it, or by the notch.
@MainActor private func wheel(_ amount: Int32, pixels: Bool) throws -> NSEvent {
    let turned = try #require(CGEvent(scrollWheelEvent2Source: nil, units: pixels ? .pixel : .line, wheelCount: 1,
                                      wheel1: amount, wheel2: 0, wheel3: 0))
    return try #require(NSEvent(cgEvent: turned))
}

@MainActor @Test func theWheelGoesThroughTheScrollbackByWholeRows() throws {
    let (surface, told) = try pointed(after: (1 ... 50).map { "line-\($0)" }.joined(separator: "\r\n"))
    let high = try #require(surface.renderer?.cell.height) / surface.scale
    func isAtBottom() -> Bool { surface.withTerminal { $0.isAtBottom } }

    // Less than a row is kept, and counts with what comes after it.
    let most = Int32(high) - 2
    surface.scrollWheel(with: try wheel(most, pixels: true))
    #expect(isAtBottom())
    surface.scrollWheel(with: try wheel(most, pixels: true))
    #expect(!isAtBottom())
    surface.scrollWheel(with: try wheel(-most * 2, pixels: true))
    #expect(isAtBottom())

    // A notch of a wheel is three rows, as Ghostty's and Rex's is.
    surface.scrollWheel(with: try wheel(1, pixels: false))
    surface.withTerminal { $0.scroll(rows: 2) }
    #expect(!isAtBottom())
    surface.withTerminal { $0.scroll(rows: 1) }
    #expect(isAtBottom())
    surface.scrollWheel(with: try wheel(1, pixels: false))
    surface.scrollWheel(with: try wheel(-1, pixels: false))
    #expect(isAtBottom() && told.text == "")

    // A program that asked for the mouse is told instead, a report a row, and the viewport stays.
    surface.feed(Data("\u{1b}[?1000h\u{1b}[?1006h".utf8))
    surface.scrollWheel(with: try wheel(1, pixels: false))
    let reports = told.text
    #expect(reports.hasPrefix("\u{1b}[<64;") && reports.utf8.filter { $0 == UInt8(ascii: "M") }.count == 3 && isAtBottom())
}
