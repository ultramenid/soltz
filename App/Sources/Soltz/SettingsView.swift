// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SwiftUI

/// `UserDefaults` keys of the settings: the appearance and the terminal font, which the main window applies live.
enum SettingsKey {
    static let appearance = "appearance"
    /// How much the window blurs beyond its glass's own (`WindowBackdrop.Layers`): 0, the glass alone, to 1.
    static let blur = "windowBlur"
    /// How much of what is behind the window comes through its glass: 1, all the glass lets through, to 0, none.
    static let transparency = "windowTransparency"
    static let fontFamily = "terminalFontFamily"
    static let fontSize = "terminalFontSize"
    static let lineHeight = "terminalLineHeight"
    /// Agents on this Mac may run commands on the connected hosts (Agents.swift); off unless turned on.
    static let agents = "agentAccess"
    /// terminal-browser in a local shell may open, type into and focus local panes, and an agent read, type into,
    /// open and close them (PaneControl.swift); off unless turned on.
    static let paneControl = "paneControl"
    /// A launch starts the agent that was in a reopened local shell where it left off (`Workspace.resumes`); on
    /// unless turned off.
    static let resume = "reopenAgents"
    /// The main window's frame from before it filled the screen (`AppDelegate.unfilledFrame`).
    static let unfilledFrame = "windowUnfilledFrame"
}

/// Light, dark, or as the system is. One setting for the whole app (`NSApp.appearance`, set in `ContentView`), so
/// Home, the terminals and their palette, the file panes, popups, alerts and menus always change together.
enum AppearanceSetting: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: Self { self }
    var title: String { rawValue.capitalized }
    /// nil follows the system.
    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// The fixed-pitch families Settings offers for the terminal (`SettingsSheetCanvas`).
@MainActor
enum SettingsView {
    @MainActor private static var cachedFamilies: [String]?

    /// Installed fixed-pitch families, computed once off the main actor, plus the saved one even if uninstalled.
    static func cachedMonospacedFamilies(including saved: String) async -> [String] {
        let fixed: [String]
        if let cached = cachedFamilies {
            fixed = cached
        } else {
            fixed = await Task.detached(priority: .userInitiated) {
                Self.monospacedFamilies(including: "")
            }.value
            cachedFamilies = fixed
        }
        return saved.isEmpty || fixed.contains(saved) ? fixed : [saved] + fixed
    }

    /// Installed fixed-pitch families, plus the saved one even if it is not (or no longer) installed.
    nonisolated static func monospacedFamilies(including saved: String) -> [String] {
        let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
        let fixed = Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName }).sorted()
        return saved.isEmpty || fixed.contains(saved) ? fixed : [saved] + fixed
    }
}
