// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import SoltzCanvas
import SwiftUI

/// Settings as a card on the canvas: the rows the SwiftUI form had, in its order, each written to
/// `UserDefaults` as it changes (a slider at every step of its drag), which the app reads as before (`SettingsBridge`,
/// `WindowBackdrop`, `Updates`). It fits the window it opens in: nothing scrolls. Done, or Return, closes it.
struct SettingsSheetCanvas: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Workspace.self) private var workspace
    @AppStorage(SettingsKey.appearance) private var appearance = AppearanceSetting.system
    @AppStorage(SettingsKey.blur) private var blur = 0.0
    @AppStorage(SettingsKey.transparency) private var transparency = 1.0
    @AppStorage(SettingsKey.fontFamily) private var fontFamily = ""
    @AppStorage(SettingsKey.fontSize) private var fontSize = Theme.terminalSize
    @AppStorage(SettingsKey.lineHeight) private var lineHeight = Theme.terminalLineHeight
    @AppStorage(SettingsKey.resume) private var resume = true
    @AppStorage(SettingsKey.agents) private var agents = false
    @AppStorage(SettingsKey.paneControl) private var paneControl = false
    @AppStorage(Updates.automatic) private var checksForUpdates = true
    @ViewState private var families: [String] = []

    var body: some View {
        let given = workspace.agentsSetUp.map(\.rawValue).formatted(.list(type: .and))
        let shows = SettingsCard.Shows(
            appearance: appearance, blur: blur, transparency: transparency, fontFamily: fontFamily, families: families, fontSize: fontSize,
            lineHeight: lineHeight, resume: resume, agents: agents, paneControl: paneControl, checksForUpdates: checksForUpdates,
            socket: agents ? workspace.agentSocket?.path(percentEncoded: false) : nil,
            footer: "Agents reach only hosts with a tab open here, programs only local panes. While on, so can any program you run."
                + (agents && !given.isEmpty ? " Added to \(given): start an agent again to use it." : ""))
        SettingsCard(shows: shows) { dismiss() }
            .frame(width: SettingsCard.width, height: SettingsCard.height(shows))
            .glassSheet()
            .task { families = await SettingsView.cachedMonospacedFamilies(including: fontFamily) }
    }
}

struct SettingsCard: NSViewRepresentable {
    /// What the rows show: the settings as they are now.
    struct Shows: Equatable {
        var appearance: AppearanceSetting
        var blur, transparency: Double
        var fontFamily: String
        var families: [String]
        var fontSize, lineHeight: Double
        var resume, agents, paneControl, checksForUpdates: Bool
        /// The agents' socket, while they may use it: Copy MCP Command is beside their switch.
        var socket: String?
        var footer: String
    }

    let shows: Shows
    let done: () -> Void

    static let width: CGFloat = 420
    /// Under the last section, Done: 6 (it was under a scroll view's own inset).
    static let actionsGap: CGFloat = 6

    /// The card's height: only the footer's words and whether Copy MCP Command shows change it, so it is measured once
    /// for each (the sheet's body asks it at every step of a slider's drag).
    static func height(_ shows: Shows) -> CGFloat {
        let key = "\(shows.socket != nil)\u{0}\(shows.footer)"
        if let have = heights[key] { return have }
        let controls = measuring ?? Controls(shows)
        measuring = controls
        let root = CardRoot(form: CanvasForm(controls.sections(shows)))
        root.actionsGap = actionsGap
        let height = root.height(forWidth: width)
        heights[key] = height
        return height
    }

    @MainActor private static var heights: [String: CGFloat] = [:]
    @MainActor private static var measuring: Controls?

    func makeCoordinator() -> Coordinator { Coordinator(shows) }

    func makeNSView(context: Context) -> CardView {
        let view = CardView() ?? CardView(renderer: nil)!
        let coordinator = context.coordinator
        let root = CardRoot(form: CanvasForm(coordinator.controls.sections(shows)))
        root.title = "Settings"
        root.actionsGap = Self.actionsGap
        let ok = PillControl("Done", font: CardRoot.actionFont, prominent: true) { [weak coordinator] in coordinator?.done() }
        root.setActions([ok])
        view.root = root
        view.onDefaultAction = { [weak coordinator] in coordinator?.done() }
        (coordinator.view, coordinator.root) = (view, root)
        return view
    }

    func updateNSView(_ view: CardView, context: Context) {
        let coordinator = context.coordinator
        coordinator.done = done
        guard shows != coordinator.shows else { return }
        let rowsChanged = shows.socket != coordinator.shows.socket || shows.footer != coordinator.shows.footer
        coordinator.shows = shows
        coordinator.controls.show(shows)
        if rowsChanged { coordinator.root?.form.sections = coordinator.controls.sections(shows) }
        view.needsLayout = true
        view.setNeedsFrame()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: CardView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// The card's controls, made once and shown again as the settings change: each writes its setting as the user
    /// changes it, which is read back through `Shows`.
    @MainActor final class Controls {
        let theme = CanvasSegmented(AppearanceSetting.allCases.map(\.title))
        let blur = CanvasSlider(value: 0), transparency = CanvasSlider(value: 1)
        let font = CanvasPopUp([.title("Default")])
        let size = CanvasStepper(value: Theme.terminalSize, in: 8...36)
        let sizeText = CanvasLabel("")
        let lineMin = CanvasLabel("1×", secondary: true, fontSize: 10), lineMax = CanvasLabel("2×", secondary: true, fontSize: 10) // NSSlider's end labels
        let line = CanvasSlider(value: Theme.terminalLineHeight, in: 1...2, step: 0.05, ticks: true)
        let lineText = CanvasLabel("", secondary: true)
        let resume = CanvasToggle(), agents = CanvasToggle(), paneControl = CanvasToggle(), updates = CanvasToggle()
        let copy = CanvasButton("Copy MCP Command")
        private var families: [String] = []
        private var socket: String?

        init(_ shows: Shows) {
            // As measured in settings.png: the segments and the sliders as wide as the Form made them; the pop-up's box,
            // the stepper and its value, and the line height's ends, as far apart as there.
            theme.width = 177
            (blur.width, transparency.width, line.width) = (198, 198, 165.5)
            (size.spacingBefore, sizeText.spacingBefore) = (10, 4.5)
            (line.spacingBefore, lineMax.spacingBefore, lineText.spacingBefore) = (3.5, 4, 9.5) // settings.png: "1×" 538–548, track 553, "2×" 723–734.5, value 747
            (sizeText.monospacedDigits, lineText.monospacedDigits) = (true, true)
            size.label = "Size"
            line.label = "Line Height"
            set()
            show(shows)
        }

        private func write(_ value: Any, _ key: String) { UserDefaults.standard.set(value, forKey: key) }

        private func set() {
            theme.onChange = { [weak self] index in
                guard let self else { return }
                write(AppearanceSetting.allCases[index].rawValue, SettingsKey.appearance)
            }
            blur.onChange = { [weak self] in self?.write($0, SettingsKey.blur) }
            transparency.onChange = { [weak self] in self?.write($0, SettingsKey.transparency) }
            font.onChange = { [weak self] index in
                guard let self else { return }
                write(index == 0 ? "" : families[index - 1], SettingsKey.fontFamily)
            }
            size.onChange = { [weak self] value in
                guard let self else { return }
                write(value, SettingsKey.fontSize)
                sizeText.text = "\(Int(value)) pt"
            }
            line.onChange = { [weak self] value in
                guard let self else { return }
                write(value, SettingsKey.lineHeight)
                lineText.text = Self.multiple(value)
            }
            resume.onChange = { [weak self] in self?.write($0, SettingsKey.resume) }
            agents.onChange = { [weak self] in self?.write($0, SettingsKey.agents) }
            paneControl.onChange = { [weak self] in self?.write($0, SettingsKey.paneControl) }
            paneControl.toolTip = "terminal-browser and, with Use Connected Hosts on, an agent, run in a terminal on this Mac, can open a terminal beside it, read one, type into it and close it; never a host’s session."
            updates.onChange = { [weak self] in self?.write($0, Updates.automatic) }
            copy.onPress = { [weak self] in
                guard let socket = self?.socket else { return }
                // What an agent is given as its MCP server, e.g. `claude mcp add soltz -- nc -U "<socket>"`.
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("nc -U \"\(socket)\"", forType: .string)
            }
        }

        /// A line height as the old card wrote it: two places, in the user's own way of writing numbers.
        static func multiple(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) }

        /// The settings as they are now, onto the controls (without telling: only the user's hand writes).
        func show(_ shows: Shows) {
            theme.selectedIndex = AppearanceSetting.allCases.firstIndex(of: shows.appearance) ?? 0
            (blur.value, transparency.value) = (shows.blur, shows.transparency)
            if shows.families != families || font.items.isEmpty {
                families = shows.families
                font.items = [.title("Default")] + families.map { .title($0) }
            }
            font.selectedIndex = shows.fontFamily.isEmpty ? 0 : (families.firstIndex(of: shows.fontFamily).map { $0 + 1 } ?? 0)
            size.value = shows.fontSize
            sizeText.text = "\(Int(shows.fontSize)) pt"
            line.value = shows.lineHeight
            lineText.text = Self.multiple(shows.lineHeight)
            (resume.isOn, agents.isOn, paneControl.isOn, updates.isOn) = (shows.resume, shows.agents, shows.paneControl, shows.checksForUpdates)
            socket = shows.socket
        }

        /// The rows, in the order the SwiftUI form had them.
        func sections(_ shows: Shows) -> [CanvasForm.Section] {
            [CanvasForm.Section(header: "Appearance", rows: [
                CanvasForm.Row("Theme", accessories: [theme]),
                CanvasForm.Row("Blur", accessories: [blur]),
                CanvasForm.Row("Transparency", accessories: [transparency]),
            ]),
             CanvasForm.Section(header: "Terminal", rows: [
                CanvasForm.Row("Font", accessories: [font, size, sizeText]),
                CanvasForm.Row("Line Height", accessories: [lineMin, line, lineMax, lineText]),
                CanvasForm.Row("Reopen Agents", accessories: [resume]),
             ]),
             CanvasForm.Section(header: "Agents", footer: shows.footer, rows: [
                // The copy button in the switch's own row: the card has no height for a row more.
                CanvasForm.Row("Use Connected Hosts", accessories: (shows.socket == nil ? [] : [copy]) + [agents], spacing: 10),
                CanvasForm.Row("Let Programs Open Panes", accessories: [paneControl]),
             ]),
             // No header of its own: the card has no height for one more (the version is the switch's second line).
             CanvasForm.Section(rows: [
                CanvasForm.Row("Check for Updates Automatically", subtitle: "Version \(Updates.current)", accessories: [updates]),
             ])]
        }
    }

    @MainActor final class Coordinator {
        var shows: Shows
        let controls: Controls
        var done: () -> Void = {}
        weak var view: CardView?
        var root: CardRoot?

        init(_ shows: Shows) {
            self.shows = shows
            controls = Controls(shows)
        }
    }
}
