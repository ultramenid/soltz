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
    /// terminal-browser in a local shell may open, type into and focus local panes (PaneControl.swift); off unless turned on.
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

/// A setting that is dragged, in a view of its own: it is written at every step of the drag, and whatever reads the
/// setting is worked out again each time. Read by `SettingsView` itself, that was the whole form with every font's
/// name in it, most of a frame a step, and the slider came after the pointer.
private struct SliderRow: View {
    let title: String
    var range = 0.0...1.0
    var step: Double?
    /// The value is a multiple, shown beside the slider with its ends named (Line Height).
    var times = false
    @AppStorage private var value: Double

    init(title: String, key: String, unset: Double, range: ClosedRange<Double> = 0...1, step: Double? = nil, times: Bool = false) {
        (self.title, self.range, self.step, self.times) = (title, range, step, times)
        _value = AppStorage(wrappedValue: unset, key)
    }

    var body: some View {
        LabeledContent(title) {
            if times, let step {
                Slider(value: $value, in: range, step: step) {
                    Text(title)
                } minimumValueLabel: {
                    Text("\(Int(range.lowerBound))×")
                } maximumValueLabel: {
                    Text("\(Int(range.upperBound))×")
                }
                .labelsHidden()
                Text(value, format: .number.precision(.fractionLength(2))).monospacedDigit()
            } else {
                Slider(value: $value, in: range) { Text(title) }.labelsHidden()
            }
        }
    }
}

struct SettingsView: View {
    @AppStorage(SettingsKey.appearance) private var appearance = AppearanceSetting.system
    @AppStorage(SettingsKey.fontFamily) private var fontFamily = ""
    @AppStorage(SettingsKey.fontSize) private var fontSize = Theme.terminalSize
    @AppStorage(Updates.automatic) private var checksForUpdates = true
    @AppStorage(SettingsKey.agents) private var agents = false
    @AppStorage(SettingsKey.paneControl) private var paneControl = false
    @AppStorage(SettingsKey.resume) private var resume = true
    @Environment(Workspace.self) private var workspace
    @ViewState private var families: [String] = []

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $appearance) {
                    ForEach(AppearanceSetting.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                SliderRow(title: "Blur", key: SettingsKey.blur, unset: 0)
                SliderRow(title: "Transparency", key: SettingsKey.transparency, unset: 1)
            }
            Section("Terminal") {
                // With its size, as a font is named: the card fits the window it opens in, and does not scroll.
                LabeledContent("Font") {
                    Picker("Font", selection: $fontFamily) {
                        Text("Default").tag("")
                        ForEach(families, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                    Stepper(value: $fontSize, in: 8...36, step: 1) {
                        Text("\(Int(fontSize)) pt").monospacedDigit()
                    }
                    .accessibilityLabel("Size")
                }
                SliderRow(title: "Line Height", key: SettingsKey.lineHeight, unset: Theme.terminalLineHeight, range: 1...2, step: 0.05, times: true)
                Toggle("Reopen Agents", isOn: $resume)
            }
            Section {
                // The copy button in the switch's own row: the card has no height for a row more.
                LabeledContent("Use Connected Hosts") {
                    if agents, let socket = workspace.agentSocket?.path(percentEncoded: false) {
                        // What an agent is given as its MCP server, e.g. `claude mcp add soltz -- nc -U "<socket>"`.
                        Button("Copy MCP Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("nc -U \"\(socket)\"", forType: .string)
                        }
                    }
                    Toggle("Use Connected Hosts", isOn: $agents).labelsHidden().toggleStyle(.switch) // out of a row of its own it would be a checkbox
                }
                Toggle("Let Programs Open Panes", isOn: $paneControl)
                    .help("terminal-browser, run in a terminal on this Mac, can open a terminal beside it, type into it and give it the keys; never a host’s session.")
            } header: {
                Text("Agents")
            } footer: {
                let given = workspace.agentsSetUp.map(\.rawValue).formatted(.list(type: .and))
                Text("Agents reach only hosts with a tab open here, programs only local panes. While on, so can any program you run."
                    + (agents && !given.isEmpty ? " Added to \(given): start an agent again to use it." : ""))
            }
            // No header of its own: the card has no height for one more (the version is the switch's second line).
            Section {
                Toggle(isOn: $checksForUpdates) {
                    Text("Check for Updates Automatically")
                    Text("Version \(Updates.current)")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden) // inside the card's scroll view it would paint a panel of its own
        .scrollDisabled(true)
        .fixedSize(horizontal: false, vertical: true)
        .task { families = await Self.cachedMonospacedFamilies(including: fontFamily) }
    }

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
