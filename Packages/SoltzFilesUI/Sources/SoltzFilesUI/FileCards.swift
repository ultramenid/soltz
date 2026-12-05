// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// The Files pane's popups as the app draws them (its canvas cards), handed to `FilePaneView` as
/// `transferConflicts(_:card:)` takes the copy conflict's card: each is given what it asks and does, and is the sheet's
/// content. The package has no popups of its own for these.
public struct FilesCards {
    public var search: @MainActor (FileSearchCard) -> AnyView
    public var permissions: @MainActor (FilePermissionsCard) -> AnyView

    public init(search: @escaping @MainActor (FileSearchCard) -> AnyView, permissions: @escaping @MainActor (FilePermissionsCard) -> AnyView) {
        (self.search, self.permissions) = (search, permissions)
    }
}

/// What a search finds (`FileSearch.run`): the items, and what to tell the user when the walk stopped at a cap.
public struct FileSearchResults: Equatable, Sendable {
    public var entries: [FileEntry] = []
    public var cutShort: String?

    public init() {}
}

/// Search Subfolders…: a folder's items found by name, folder by folder (`FileSearch`).
public struct FileSearchCard {
    /// "Search “folder”".
    public let title: String
    /// What the field starts with: the pane's filter.
    public let query: String
    private let provider: any FileProvider
    private let root: String
    private let showHidden: Bool
    private let picked: (FileEntry) -> Void

    init(provider: any FileProvider, root: String, showHidden: Bool, query: String, pick: @escaping (FileEntry) -> Void) {
        (self.provider, self.root, self.showHidden, self.query, picked) = (provider, root, showHidden, query, pick)
        title = "Search “\(Paths.name(root))”"
    }

    /// The items under the folder whose names contain `text`, `found` told what there is so far after each folder that
    /// adds to it; cancelled with its task (the next text typed, or the card closed).
    @MainActor
    public func search(_ text: String, found: @MainActor (FileSearchResults) -> Void) async throws -> FileSearchResults {
        try await FileSearch.run(text, under: root, on: provider, showHidden: showHidden, found: found)
    }

    /// The folder `entry` is in, from the folder searched: "" for one of its own.
    public func folder(of entry: FileEntry) -> String { FileSearch.folder(of: entry.path, under: root) }

    /// Shown in the pane: a folder opened, a file selected in its own folder.
    public func pick(_ entry: FileEntry) { picked(entry) }
}

/// Permissions…: the mode bits of one or more items, the owning user and group, and whether folders pass it on
/// (upstream PermissionsDialog.tsx). Twelve bits in its grid's order (owner, group, others rwx; set user ID, set group ID,
/// sticky), each true, false, or nil where the items disagree.
public struct FilePermissionsCard {
    public let title: String
    /// "Apply", or "Apply to 3 Items".
    public let applyTitle: String
    public let initial: [Bool?]
    /// The user and group are offered: on a host (this Mac changes them only as an administrator).
    public let ownership: Bool
    /// A folder is among the items: what is inside can be changed too.
    public let folders: Bool
    private let onApply: (_ set: UInt32, _ clear: UInt32, _ owner: String?, _ group: String?, _ recursive: Bool) -> Void

    init(entries: [FileEntry], ownership: Bool, onApply: @escaping (UInt32, UInt32, String?, String?, Bool) -> Void) {
        title = entries.count == 1 ? "Permissions for “\(entries[0].name)”" : "Permissions for \(entries.count) Items"
        applyTitle = entries.count == 1 ? "Apply" : "Apply to \(entries.count) Items"
        initial = PermissionBits.tri(entries.compactMap(\.permissions))
        folders = entries.contains(where: \.isDir)
        (self.ownership, self.onApply) = (ownership, onApply)
    }

    /// Three digits, four with a special bit; nil while a bit is mixed.
    public func octal(_ bits: [Bool?]) -> String? { PermissionBits.octal(bits) }
    /// The bits `text` says (three digits keep the special bits of `current`); nil while it is not an octal mode.
    public func parse(_ text: String, current: [Bool?]) -> [Bool?]? { PermissionBits.parseOctal(text, current: current) }
    /// `ls -l`'s `rwxr-xr-x`, or "Mixed".
    public func symbolic(_ bits: [Bool?]) -> String { PermissionBits.mode(bits).map(FileRules.symbolic) ?? "Mixed" }

    /// Whether Apply would change anything.
    public func changes(_ bits: [Bool?], owner: String, group: String) -> Bool {
        bits != initial || Self.typed(owner) != nil || Self.typed(group) != nil
    }

    /// Only the bits changed here, inside folders too: a folder's whole mode on its files would make them all
    /// executable, a file's on folders would close them.
    public func apply(_ bits: [Bool?], owner: String, group: String, recursive: Bool) {
        let change = PermissionBits.change(from: initial, to: bits)
        onApply(change.set, change.clear, Self.typed(owner), Self.typed(group), recursive)
    }

    private static func typed(_ text: String) -> String? {
        let name = text.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}
