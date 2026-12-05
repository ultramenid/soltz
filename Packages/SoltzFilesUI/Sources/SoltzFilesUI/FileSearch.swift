// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// Finds items by name anywhere under a folder by listing it folder by folder, which works the same on this Mac
/// and on a host (no remote shell).
enum FileSearch {
    static let maxResults = 500
    /// Items looked at, so a search from "/" on a host ends.
    static let maxVisited = 20_000

    typealias Results = FileSearchResults

    /// The items under `root` whose names contain `query` (case- and accent-blind, as the pane's filter), the
    /// nearest folders first. `found` gets what there is so far after each folder that adds to it.
    static func run(_ query: String, under root: String, on provider: any FileProvider, showHidden: Bool,
                    maxResults: Int = maxResults, maxVisited: Int = maxVisited,
                    found: @MainActor (Results) -> Void = { _ in }) async throws -> Results {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var results = Results()
        guard !query.isEmpty else { return results }
        var folders = [root], next = 0, visited = 0
        walk: while next < folders.count {
            let folder = folders[next]
            next += 1
            let listed: [FileEntry]
            do {
                listed = try await provider.list(folder)
            } catch where folder != root {
                // A folder that cannot be read (permission denied) is passed over. The one the search starts in
                // is on screen, so failing there is the connection and is said.
                listed = []
            }
            try Task.checkCancellation()
            let before = results.entries.count
            for entry in listed where showHidden || !entry.name.hasPrefix(".") {
                guard visited < maxVisited else {
                    results.cutShort = "Stopped after \(maxVisited.formatted()) items. Search from a folder further in."
                    break walk
                }
                visited += 1
                if entry.name.localizedStandardContains(query) {
                    guard results.entries.count < maxResults else {
                        results.cutShort = "Showing the first \(maxResults.formatted()) matches. Type more to narrow them."
                        break walk
                    }
                    results.entries.append(entry)
                }
                // Not through a link: it can lead back up, and the walk would never end.
                if entry.isDir, !entry.isSymlink { folders.append(entry.path) }
            }
            if results.entries.count > before { await found(results) }
        }
        return results
    }

    /// The folder holding `path`, as a path from `root`: "" for an item of `root` itself.
    static func folder(of path: String, under root: String) -> String {
        let folder = Paths.parent(path) ?? "/"
        guard Paths.isSameOrUnder(folder, root) else { return folder }
        return folder.split(separator: "/").dropFirst(root.split(separator: "/").count).joined(separator: "/")
    }
}
