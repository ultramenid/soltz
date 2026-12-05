// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SoltzFilesUI

#if SOLTZ_HARNESS // a test harness, never in build/Soltz.app (CLAUDE.md: Security rules)
extension Smoke {
    /// A copy's name conflict on the canvas (`ConflictCanvasView`), met as a user meets it: two files copied by the
    /// queue into a folder of a temporary folder that has both already. VoiceOver reads the question, Apply to All and
    /// the three buttons; Return skips (the file there is kept), and the next asks with no Apply to All; Escape stops.
    static func canvasConflict(_ workspace: Workspace, _ check: (String, Bool, String) -> Void) async {
        let name = "the canvas copy conflict card"
        let fm = FileManager.default, root = fm.temporaryDirectory.appending(path: "soltz-conflict-\(UUID().uuidString)")
        let from = root.appending(path: "from"), into = root.appending(path: "into")
        defer {
            workspace.transfers.cancelAll()
            try? fm.removeItem(at: root)
        }
        for folder in [from, into] { try? fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        for file in ["a.txt", "b.txt"] {
            try? "new\n".write(to: from.appending(path: file), atomically: true, encoding: .utf8)
            try? "kept\n".write(to: into.appending(path: file), atomically: true, encoding: .utf8)
        }
        let files = workspace.localFiles
        guard let items = try? await files.list(from.path(percentEncoded: false)).filter({ !$0.isDir }).sorted(by: { $0.name < $1.name }), items.count == 2
        else { return check(name, false, "no files to copy") }
        workspace.transfers.enqueue(items, from: files, to: files, into: into.path(percentEncoded: false))

        func card() -> CardView? {
            func find(_ view: NSView) -> CardView? { (view as? CardView) ?? view.subviews.lazy.compactMap(find).first }
            return NSApp.windows.lazy.compactMap(\.attachedSheet).compactMap { $0.contentView.flatMap(find) }.first
        }
        func read() -> [String] { (card()?.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() } }
        func key(_ code: UInt16, _ characters: String) {
            guard let window = card()?.window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { return }
            _ = window.performKeyEquivalent(with: event)
        }
        let title = "An item named “a.txt” already exists in this location."
        guard await waitConflict(until: { card() != nil && read().contains(title) }) else {
            return check(name, false, "no conflict card: \(workspace.transfers.conflicts.count) pending, read \(read())")
        }
        let first = read()
        check("\(name): VoiceOver reads the question, what replacing does, Apply to All while more wait, Stop, Replace and Skip",
              ["Do you want to replace it with the one you’re copying?", "Apply to All", "Stop", "Replace", "Skip"].allSatisfy(first.contains),
              "read \(first)")

        // Return: skipped, the file there kept; the second asks, with nothing more to apply to.
        key(36, "\r")
        let second = "An item named “b.txt” already exists in this location."
        let skipped = await waitConflict(until: { read().contains(second) })
        let kept = (try? String(contentsOf: into.appending(path: "a.txt"), encoding: .utf8)) == "kept\n"
        let alone = !read().contains("Apply to All")
        // Escape: stopped, nothing asked, the second file kept too.
        key(53, "\u{1b}")
        let stopped = await waitConflict(until: { workspace.transfers.conflicts.isEmpty && card() == nil })
        let keptToo = (try? String(contentsOf: into.appending(path: "b.txt"), encoding: .utf8)) == "kept\n"
        check("\(name): Return skips and keeps the file there, the next asks without Apply to All, Escape stops and replaces nothing",
              skipped && kept && alone && stopped && keptToo,
              "skipped \(skipped), kept \(kept), alone \(alone), stopped \(stopped), kept too \(keptToo)")
    }

    private static func waitConflict(_ seconds: Double = 5, until done: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
}
#endif
