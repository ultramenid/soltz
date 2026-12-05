// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI
import SwiftUI

// Test harness: compiled only into SoltzTest.app (SOLTZ_HARNESS), as Smoke.swift.
#if SOLTZ_HARNESS
/// A host that copies without end: progress a thousandth a tick until the copy is stopped, a skipped path first when
/// asked. Nothing is read or written; everything else is This Mac's.
final class HeldFiles: FileProvider, @unchecked Sendable {
    let name = "held", isLocal = false
    private let local = LocalFileProvider()
    var skips = false
    /// Stands still at this many thousandths once there, for a capture that reads the same each run.
    var holds: UInt64?

    func list(_ path: String) async throws -> [FileEntry] { try await local.list(path) }
    func stat(_ path: String) async throws -> Bool? { nil }
    func home() async throws -> String { "/" }
    func realpath(_ path: String) async throws -> String { path }
    func mkdir(_: String) async throws {}
    func createFile(_: String) async throws {}
    func rename(_: String, to _: String) async throws {}
    func delete(_: String) async throws {}
    func changeMode(_: [String], set _: UInt32, clear _: UInt32, owner _: String?, group _: String?, recursive _: Bool) async throws {}
    func copy(_: String, to _: String) async throws {}
    func compress(_: [String], to _: String) async throws {}
    func extract(_: String, into _: String) async throws {}
    func read(_: String, maxBytes _: Int) async throws -> Data { Data() }
    func write(_: String, _: Data) async throws {}

    func transfer(_: FileEntry, from _: any FileProvider, to _: String, id _: String, resume _: Bool,
                  events: @escaping @Sendable (TransferEvent) -> Void,
                  onConflict _: @escaping @Sendable (TransferConflict) async -> ConflictChoice) async throws {
        if skips { events(.skipped("logs/old.log")) }
        let total: UInt64 = 1_000_000_000
        var sent: UInt64 = 0
        if let holds {
            events(.progress(transferred: total / 1000 * holds, total: total))
            while true { try await Task.sleep(for: .seconds(1)) }
        }
        while true {
            try await Task.sleep(for: .milliseconds(15)) // a stop cancels the task: this throws, and the copy ends
            sent = min(sent + total / 1000, total - 1)
            events(.progress(transferred: sent, total: total))
        }
    }
}

extension Smoke {
    /// The Transfers card on the canvas (`TransfersCanvas`), with copies to a host that never finishes them: what
    /// VoiceOver reads, Stop, Retry, Stop All and Clear, the line's tip, the skipped paths, and how often it draws.
    static func canvasTransfers(_ check: (String, Bool, String) -> Void) async {
        let name = "the canvas transfers card"
        let queue = TransferQueue(), held = HeldFiles(), local = LocalFileProvider()
        held.skips = true
        let host = NSHostingView(rootView: TransfersCanvas(queue: queue).environment(\.filesStyle, .soltz).frame(width: 640))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        window.orderFrontRegardless() // on screen: a canvas draws no frame for a window that is not
        defer {
            queue.cancelAll()
            window.orderOut(nil)
            window.contentView = nil
        }
        func canvases(_ view: NSView) -> [CanvasView] { (view as? CanvasView).map { [$0] } ?? view.subviews.flatMap(canvases) }
        func card() -> CanvasView? { canvases(host).first }
        let one = FileEntry(name: "db-dump.sql.gz", path: "/tmp/db-dump.sql.gz", size: 1_000_000_000)
        queue.enqueue([one], from: local, to: held, into: "/srv")
        guard await waitHeaders(until: { card().map { labels($0).contains { $0.hasPrefix("db-dump.sql.gz, ") } } ?? false }), let canvas = card() else {
            return check(name, false, "no row on the canvas: \(canvases(host).map { labels($0).joined(separator: ", ") })")
        }
        // Its value says how far it is once the first progress came, "In progress" before.
        func row() -> CanvasAccessibilityElement? { spoken(canvas).first { $0.accessibilityLabel()?.hasPrefix("db-dump.sql.gz, ") == true } }
        _ = await waitHeaders(until: { (row()?.accessibilityValue() as? String)?.hasSuffix("percent") == true })
        let read = labels(canvas), row = row()
        check("\(name): VoiceOver reads the title, the row with its route and state, its progress, Stop and what it skipped",
              read.first == "Transfers" && read.contains("Stop") && read.contains("1 item skipped") && !read.contains("Stop All")
                  && (row?.accessibilityValue() as? String)?.hasSuffix("percent") == true,
              "\(read.joined(separator: " | ")); value \(row?.accessibilityValue() ?? "none")")

        // Progress comes in some 70 times a second (12 after the queue's own pacing): a 20th apart at most.
        let start = canvas.framesDrawn
        try? await Task.sleep(for: .seconds(1))
        let drawn = canvas.framesDrawn - start
        check("\(name): a running copy is drawn 20 times a second at most", drawn > 2 && drawn <= 21, "\(drawn) frames in a second")

        // The skipped paths open under the row, and close.
        let tall = canvas.bounds.height
        press("1 item skipped", on: canvas)
        let opened = await waitHeaders(until: { canvas.bounds.height > tall })
        let selectable = await waitHeaders(until: {
            canvas.subviews.contains { ($0 as? NSTextField).map { $0.isSelectable && $0.stringValue == "logs/old.log" && !$0.isHidden } ?? false }
        })
        press("1 item skipped", on: canvas)
        let closed = await waitHeaders(until: { abs(canvas.bounds.height - tall) < 0.5 })
        let gone = !canvas.subviews.contains { $0 is NSTextField }
        check("\(name): \"1 item skipped\" opens its paths under the row as text to select, and closes them", opened && selectable && closed && gone,
              "height \(tall) → opened \(opened), selectable \(selectable), closed \(closed), field gone \(gone)")

        // A second copy: Stop All stops both; each can be retried; Clear takes the finished ones away.
        held.skips = false
        queue.enqueue([FileEntry(name: "media.tar", path: "/tmp/media.tar", size: 1)], from: local, to: held, into: "/srv")
        let both = await waitHeaders(until: { labels(canvas).contains("Stop All") })
        press("Stop All", on: canvas)
        let stopped = await waitHeaders(until: { queue.transfers.allSatisfy { queue.canRetry($0.id) } && labels(canvas).filter { $0 == "Retry" }.count == 2 })
        check("\(name): with two running, Stop All shows and stops them, and each row offers Retry", both && stopped,
              "\(labels(canvas).joined(separator: " | "))")
        // At rest, nothing is drawn.
        try? await Task.sleep(for: .milliseconds(300))
        let rest = canvas.framesDrawn
        try? await Task.sleep(for: .milliseconds(500))
        check("\(name): a card with nothing running draws nothing", canvas.framesDrawn == rest, "\(canvas.framesDrawn - rest) frames at rest")
        press("Retry", on: canvas)
        let retried = await waitHeaders(until: { queue.transfers.contains { $0.status == .running } && labels(canvas).contains("Stop") })
        check("\(name): Retry runs it again", retried, "\(labels(canvas).joined(separator: " | "))")
        queue.cancelAll()
        let settled = await waitHeaders(until: { queue.transfers.allSatisfy(\.settled) && labels(canvas).contains("Clear") })
        press("Clear", on: canvas)
        let cleared = await waitHeaders(until: { !queue.hasTransfers })
        check("\(name): Clear takes the finished copies away", settled && cleared, "settled \(settled), \(queue.transfers.count) left")
    }
}
#endif
