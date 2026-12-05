// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
@testable import Soltz
import SoltzCanvas
import SoltzHostsUI
import SoltzModel
import SwiftUI
import Testing

@MainActor
struct HostEditorCardTests {
    /// The full host editor taller than its card: Notes, below what is in sight, is scrolled into sight as it takes the keys.
    @Test func notesScrollsIntoSightAsItTakesTheKeys() async throws {
        let workspace = Workspace()
        let ftp = try Connection(json: ["id": "e1", "name": "files", "host": "files.local", "port": 21, "username": "deploy", "tags": [],
                                        "created_at": "", "updated_at": "", "clocks": [:], "connection_type": "ftp"])
        let form = HostForm(ftp, isNew: false)
        let card = HostEditorCard(shows: .init(form, workspace: workspace, detectedPorts: []), form: .constant(form), cancel: {}, save: {})
        let hosting = NSHostingView(rootView: card.frame(width: 520, height: 655))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 520, height: 655), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
        let canvas = try #require(views(hosting).compactMap { $0 as? CardView }.first)
        canvas.layoutSubtreeIfNeeded()
        let scroller = try #require((canvas.root as? CardRoot)?.scroller)
        let notes = try #require(views(canvas).compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Notes" })
        let box = try #require(notes.enclosingScrollView)
        #expect(scroller.maxOffset > 0 && box.superview.map { $0.bounds.contains(box.frame) } == false) // out of sight first
        try await Task.sleep(for: .milliseconds(200)) // the card's own first field has taken the keys (`CardView.firstField`)
        window.makeFirstResponder(notes)
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(20))
            canvas.layoutSubtreeIfNeeded()
        }
        #expect(scroller.offset > 0)
        #expect(box.superview.map { $0.bounds.contains(box.frame) } == true)
    }
}
