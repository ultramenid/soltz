// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Combine
import Foundation
import GhosttyKit
import GhosttyTerminal
import SwiftUI

/// Grid size reported when the terminal view is laid out or resized.
public struct SoltzTerminalSize: Sendable, Equatable {
    public var columns: Int
    public var rows: Int
    public var widthPixels: Int
    public var heightPixels: Int

    public init(columns: Int, rows: Int, widthPixels: Int, heightPixels: Int) {
        self.columns = columns
        self.rows = rows
        self.widthPixels = widthPixels
        self.heightPixels = heightPixels
    }
}

/// One terminal surface. The terminal never runs a process: bytes come in through `feed`,
/// keystrokes and protocol replies go out through `onInput`.
@MainActor
public final class SoltzTerminalModel {
    private static let liveModels = NSHashTable<SoltzTerminalModel>.weakObjects()
    private static var systemColorsObserver: AnyCancellable?

    let state: TerminalViewState
    let view: SoltzAppTerminalView
    private var fontConfig: TerminalConfiguration
    /// Whether its pane is on screen. One that is not draws nothing, whatever its shell prints, until it is again.
    public var isShown: Bool {
        get { state.isSurfaceVisible }
        set {
            guard state.isSurfaceVisible != newValue else { return }
            state.isSurfaceVisible = newValue
            view.setSurfaceVisible(newValue)
        }
    }
    nonisolated let session: InMemoryTerminalSession
    private var subscriptions: Set<AnyCancellable> = []
    /// The user allowed this terminal's programs to set the clipboard until it closes.
    private var allowsClipboardWrites = false

    /// Window title set by the remote side (OSC 0/2).
    public var onTitleChange: ((String) -> Void)?
    /// Working directory reported by the remote shell (OSC 7), as Ghostty decodes it.
    public var onWorkingDirectoryChange: ((String) -> Void)?
    /// True when the terminal's program calls for the user (the bell, or a notification: OSC 9, OSC 777) while the
    /// keys are elsewhere; false once the terminal has them.
    public var onAttention: ((Bool) -> Void)?
    /// The terminal's program calls for the user, wherever the keys are: the bell (nil), or a notification and what
    /// it says.
    public var onCall: ((String?) -> Void)?
    /// The terminal has the keys.
    public var isFocused: Bool { state.isFocused }

    private static func currentAppearanceScheme() -> TerminalColorScheme? {
        guard let app = NSApp else { return nil }
        let effective = app.appearance ?? app.effectiveAppearance
        return effective.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    private static func ensureSystemColorsObserver() {
        guard systemColorsObserver == nil else { return }
        // One process-wide observer so accent colour changes refresh every open terminal without N observers.
        systemColorsObserver = NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)
            .sink { _ in
                MainActor.assumeIsolated {
                    let palette = theme()
                    for model in liveModels.allObjects {
                        _ = model.state.controller.setTheme(palette)
                    }
                }
            }
    }

    /// Updates every open terminal's font when the configuration changed.
    @discardableResult
    public static func setSharedFont(family: String?, size: Double, lineHeight: Double) -> Bool {
        let config = configuration(fontFamily: family, fontSize: size, lineHeight: lineHeight)
        var allOK = true
        for model in liveModels.allObjects {
            if model.fontConfig != config {
                let ok = model.state.controller.setTerminalConfiguration(config)
                if ok { model.fontConfig = config } else { allOK = false }
            }
        }
        return allOK
    }

    /// Pushes the app's current appearance to every open terminal controller.
    public static func syncAppearance() {
        guard let scheme = currentAppearanceScheme() else { return }
        for model in liveModels.allObjects {
            model.state.controller.setColorScheme(scheme)
        }
    }

    /// Colours follow the system appearance: the library's built-in light (Alabaster) and dark
    /// (Afterglow) palettes, picked from the view's effective appearance.
    /// - Parameters:
    ///   - fontFamily: `nil` for Ghostty's built-in font.
    ///   - lineHeight: multiplier; 1.2 makes each cell 20% taller.
    ///   - onInput: bytes to send to the remote side. Called on a Ghostty I/O thread.
    ///   - onResize: new grid size. Called on any thread.
    public init(
        fontFamily: String? = nil,
        fontSize: Double = 13,
        lineHeight: Double = 1,
        onInput: @escaping @Sendable (Data) -> Void,
        onResize: @escaping @Sendable (SoltzTerminalSize) -> Void
    ) {
        session = InMemoryTerminalSession(write: onInput, resize: { v in
            onResize(SoltzTerminalSize(
                columns: Int(v.columns), rows: Int(v.rows),
                widthPixels: Int(v.widthPixels), heightPixels: Int(v.heightPixels)
            ))
        }, suppressesPixelOnlyResizes: true)
        let config = Self.configuration(fontFamily: fontFamily, fontSize: fontSize, lineHeight: lineHeight)
        fontConfig = config
        // Each terminal keeps its own TerminalController so wakeups from one printing pane never trigger
        // main-thread Metal redraws across idle sibling panes (`TerminalController.handleWakeup` fans out to all
        // surfaces attached to a controller).
        let controller = TerminalController(
            configSource: .generated(TerminalConfiguration.default.rendered),
            theme: Self.theme(),
            terminalConfiguration: config
        )
        if let scheme = Self.currentAppearanceScheme() {
            controller.setColorScheme(scheme)
        }
        state = TerminalViewState(controller: controller)
        state.configuration = TerminalSurfaceOptions(backend: .inMemory(session))
        // The surface (screen + scrollback) lives as long as its NSView. Owning the view here instead
        // of letting SwiftUI make a new one per mount keeps the terminal across tab switches.
        let view = SoltzAppTerminalView(frame: .zero)
        view.delegate = state
        view.controller = controller
        view.configuration = state.configuration
        view.setSurfaceVisible(true)
        state.makePlatformView = { view }
        self.view = view
        Self.ensureSystemColorsObserver()
        Self.liveModels.add(self)
        // A program in the terminal setting the clipboard (OSC 52), or a paste Ghostty flags as able to run commands,
        // is the user's call: asked about here, never decided silently. Reading the clipboard is refused.
        state.onClipboardConfirmationRequest = { [weak self, weak view] request in
            guard let self, let window = view?.window else { return request.respond(allow: false) }
            self.confirm(request, in: window)
        }
        state.$title.dropFirst().removeDuplicates()
            .sink { [weak self] in self?.onTitleChange?($0) }
            .store(in: &subscriptions)
        state.$workingDirectory.compactMap(\.self).removeDuplicates()
            .sink { [weak self] in self?.onWorkingDirectoryChange?($0) }
            .store(in: &subscriptions)
        state.$bellCount.dropFirst().map { _ in true }
            .merge(with: state.$lastDesktopNotificationAt.dropFirst().map { _ in true })
            .filter { [weak self] _ in self?.state.isFocused == false }
            .merge(with: state.$isFocused.filter(\.self).map { _ in false })
            .sink { [weak self] in self?.onAttention?($0) }
            .store(in: &subscriptions)
        state.$bellCount.dropFirst().map { _ in String?.none }
            // The notification's text is set before its time is.
            .merge(with: state.$lastDesktopNotificationAt.dropFirst().map { [weak self] _ in self?.state.lastDesktopNotificationBody })
            .sink { [weak self] in self?.onCall?($0) }
            .store(in: &subscriptions)
    }

    /// Stops drawing, drops pending output, and frees the underlying Ghostty surface once any fade-out completes.
    public func close() {
        Self.liveModels.remove(self)
        subscriptions.removeAll()
        onTitleChange = nil
        onWorkingDirectoryChange = nil
        onAttention = nil
        onCall = nil
        state.onClipboardConfirmationRequest = nil
        session.discardPendingOutput()
        isShown = false
        let tearDown: @MainActor () -> Void = { [view] in
            view.controller = nil
            view.delegate = nil
        }
        if view.window == nil {
            tearDown()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: tearDown)
        }
    }

    /// The library's palettes with the system's own selection: its selected-text colours, the accent's shade behind
    /// white text in dark and black text in light. The palettes' own selection drew text in the background colour on
    /// a dark grey block, which could not be read on glass; text left in its own colours was faint where a program
    /// had dimmed it.
    static func theme() -> TerminalTheme {
        func selecting(_ palette: TerminalConfiguration, _ appearance: NSAppearance.Name) -> TerminalConfiguration {
            var colours: [String] = []
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
                for colour in [NSColor.selectedTextBackgroundColor, .selectedTextColor] {
                    guard let rgb = colour.usingColorSpace(.sRGB) else { continue }
                    let parts = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { Int(($0 * 255).rounded()) }
                    colours.append(String(format: "%02X%02X%02X", parts[0], parts[1], parts[2]))
                }
            }
            return TerminalConfiguration(startingFrom: palette) { c in
                // Both or neither: one of them alone could land on a colour too close to the other's.
                guard colours.count == 2 else { return c.withSelectionForeground("cell-foreground") }
                c.withSelectionBackground(colours[0])
                c.withSelectionForeground(colours[1])
            }
        }
        return TerminalTheme(light: selecting(.alabaster, .aqua), dark: selecting(.afterglow, .darkAqua).palette(8, color: darkGrey))
    }

    /// Selects everything in the terminal, scrollback included (Ghostty's `select_all`).
    @discardableResult
    public func selectAll() -> Bool {
        state.performBindingAction("select_all")
    }

    /// Output from the remote side. Thread-safe and non-blocking; bytes fed before the view
    /// appears are buffered (oldest dropped past 1 MiB).
    // shortcut: once the view is attached the parse queue is unbounded; expose the session's
    // setOutputBacklogHandler when the Rust core needs backpressure for fast streams.
    public nonisolated func feed(_ data: Data) {
        session.receive(data)
    }

    /// `false` when Ghostty rejected the resulting config; the previous font then stays.
    @discardableResult
    public func setFont(family: String?, size: Double, lineHeight: Double) -> Bool {
        let config = Self.configuration(fontFamily: family, fontSize: size, lineHeight: lineHeight)
        guard fontConfig != config else { return true }
        let ok = state.controller.setTerminalConfiguration(config)
        if ok { fontConfig = config }
        return ok
    }

    private func confirm(_ request: TerminalClipboardConfirmationRequest, in window: NSWindow) {
        switch request.kind {
        case .osc52Read: return request.respond(allow: false)
        case .osc52Write where allowsClipboardWrites: return request.respond(allow: true)
        default: break
        }
        let write = request.kind == .osc52Write
        let alert = NSAlert()
        alert.messageText = write ? "Let This Terminal Change the Clipboard?" : "Paste This Text?"
        let shown = request.contents.count > 300 ? request.contents.prefix(300) + "…" : request.contents
        alert.informativeText = (write ? "A program in the terminal wants to copy:" : "It could run commands as soon as it is pasted:")
            + "\n\n\(shown)"
        // The first button is the default: Return never allows.
        alert.addButton(withTitle: write ? "Don’t Allow" : "Cancel")
        alert.addButton(withTitle: write ? "Allow" : "Paste")
        if write {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = "Allow until this terminal closes"
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            let allowed = response == .alertSecondButtonReturn
            if allowed, write, alert.suppressionButton?.state == .on { self?.allowsClipboardWrites = true }
            request.respond(allow: allowed)
        }
    }

    nonisolated static let faint = 0.75
    /// The dark palette's grey ("bright black", what programs draw their asides in): Afterglow's own, 505050, is
    /// the shade of the glass it is on.
    static let darkGrey = "969696"

    /// Settings can arrive from synced data, so the family is stripped of control characters:
    /// a newline would otherwise inject arbitrary config keys.
    nonisolated static func configuration(fontFamily: String?, fontSize: Double, lineHeight: Double) -> TerminalConfiguration {
        TerminalConfiguration { c in
            // The default background is left fully transparent, so whatever the host puts behind the
            // view shows through: the system window background, or glass/material. The palette's own
            // background still drives reverse video and OSC 11 replies.
            c.withBackgroundOpacity(0)
            // Ghostty's default lets any output set the Mac's clipboard; here it asks first (see `confirm`).
            c.withCustom("clipboard-write", "ask")
            // Text a program dims is read on glass, and in a pane that is itself dimmed for not having the keys:
            // it keeps more of its colour than Ghostty's half. (`minimum-contrast` is no help here: with a clear
            // background it measures against black, and turns what fails pure white, or all text white in light.)
            c.withCustom("faint-opacity", "\(Self.faint)")
            let family = String((fontFamily ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
                .trimmingCharacters(in: .whitespaces)
            if !family.isEmpty { c.withFontFamily(family) }
            if fontSize.isFinite, fontSize > 0 { c.withFontSize(Float(fontSize)) }
            if lineHeight.isFinite, lineHeight > 0, lineHeight != 1 {
                c.withCustom("adjust-cell-height", "\(Int(((lineHeight - 1) * 100).rounded()))%")
            }
        }
    }

    /// Makes the terminal the first responder (it then receives keys and Edit menu copy/paste).
    public func focus() {
        view.requestFocus()
    }

    /// Scrollback plus screen as text, soft-wrapped rows joined. `nil` until the view has appeared.
    /// Reflects output parsed so far; `feed` is asynchronous.
    public func readScreenText() -> String? {
        // shortcut: GhosttyTerminal keeps the raw surface internal, so it is reached by reflection;
        // upgrade to a wrapper API before shipping. A renamed field returns nil, which --smoke catches.
        guard let surface = state.surface,
              let raw = Mirror(reflecting: surface).descendant("surface") as? ghostty_surface_t
        else { return nil }
        let everything = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false
        )
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(raw, everything, &text) else { return nil }
        defer { ghostty_surface_free_text(raw, &text) }
        guard let bytes = text.text else { return "" }
        return String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len)), as: UTF8.self)
    }
}

/// Subclass of Ghostty's AppKit terminal view that avoids spurious `layout()` redraws during ancestor pane
/// animations and handles direct focus replay.
@MainActor
final class SoltzAppTerminalView: TerminalView {
    private var pendingFocus = false
    private var lastLayoutSize = NSSize.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        // AppTerminalView.layout() unconditionally calls fitToSize() + requestImmediateTick(). Skip when our own
        // bounds have not changed so animating an ancestor pane never forces 120 Hz Metal redraws.
        if bounds.size == lastLayoutSize, lastLayoutSize.width > 0 { return }
        lastLayoutSize = bounds.size
        super.layout()
    }

    override func setFrameSize(_ newSize: NSSize) {
        lastLayoutSize = newSize
        super.setFrameSize(newSize)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, pendingFocus {
            DispatchQueue.main.async { [weak self] in self?.replayPendingFocus() }
        }
    }

    func requestFocus() {
        pendingFocus = true
        DispatchQueue.main.async { [weak self] in self?.replayPendingFocus() }
    }

    private func replayPendingFocus() {
        guard pendingFocus, let window, !isHiddenOrHasHiddenAncestor else { return }
        if window.firstResponder !== self {
            window.makeFirstResponder(self)
        }
        pendingFocus = false
    }
}

/// The terminal surface for SwiftUI, mounted directly without `@ObservedObject TerminalViewState`
/// or a nested `NSHostingView`. Its background is transparent outside the drawn cells, so it can sit
/// directly on window glass. Show at most one view per model at a time (one NSView backs both).
public struct SoltzTerminalView: NSViewRepresentable {
    let model: SoltzTerminalModel
    let unseen: Bool
    let animated: Bool
    let onClick: (() -> Void)?

    public init(_ model: SoltzTerminalModel, unseen: Bool = false, animated: Bool = true, onClick: (() -> Void)? = nil) {
        self.model = model
        self.unseen = unseen
        self.animated = animated
        self.onClick = onClick
    }

    public func makeNSView(context _: Context) -> Host {
        let host = Host(model: model, animated: animated, onClick: onClick)
        host.applyUnseen(unseen, initial: true)
        return host
    }

    public func updateNSView(_ host: Host, context _: Context) {
        host.animated = animated
        host.onClick = onClick
        host.attach(model: model)
        host.applyUnseen(unseen, initial: false)
    }

    @MainActor
    public final class Host: NSView {
        private var model: SoltzTerminalModel
        var animated: Bool
        var onClick: (() -> Void)?
        private var unseen = false
        private var lastClickEventNumber: Int?

        init(model: SoltzTerminalModel, animated: Bool, onClick: (() -> Void)?) {
            self.model = model
            self.animated = animated
            self.onClick = onClick
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .never
            autoresizesSubviews = false
            clipsToBounds = true
            addSubview(model.view)
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { nil }

        override public var isFlipped: Bool { true }

        func attach(model: SoltzTerminalModel) {
            guard self.model !== model else { return }
            if self.model.view.superview === self {
                self.model.view.removeFromSuperview()
            }
            self.model = model
            if model.view.superview !== self {
                model.view.removeFromSuperview()
                addSubview(model.view)
            }
            if !unseen { settle() }
        }

        func applyUnseen(_ next: Bool, initial: Bool) {
            guard initial || next != unseen else { return }
            unseen = next
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hide), object: nil)
            if next {
                // Stop GPU rendering immediately while fading out; hide from AppKit drag/hit-testing once faded.
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settle), object: nil)
                model.isShown = false
                if !initial, animated {
                    perform(#selector(hide), with: nil, afterDelay: 0.35, inModes: [.common])
                } else {
                    isHidden = true
                }
            } else {
                // Size and enable drawing BEFORE unhiding so the first visible frame is fresh and correctly sized.
                settle()
                model.isShown = true
                isHidden = false
            }
        }

        @objc private func hide() {
            if unseen { isHidden = true }
        }

        override public func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(hide), object: nil)
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settle), object: nil)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override public func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            // Hidden tabs never reflow or send remote tmux resize commands when the window resizes.
            guard !unseen else {
                NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settle), object: nil)
                // But its first size it gets: a shell started in a pane not yet seen (a tab reopened at launch)
                // otherwise prints for a terminal of no size, and its prompt stands rows down once the pane is shown.
                if model.view.frame.isEmpty, size.width > 0, size.height > 0 { model.view.frame = bounds }
                return
            }
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settle), object: nil)
            let held = !inLiveResize && NSEvent.pressedMouseButtons == 0 && animated
            if held, model.view.frame.width > 0 {
                perform(#selector(settle), with: nil, afterDelay: 0.05, inModes: [.common])
            } else {
                settle()
            }
        }

        @objc private func settle() {
            guard !unseen else { return }
            if model.view.frame != bounds { model.view.frame = bounds }
        }

        override public func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            if hit != nil, let event = NSApp.currentEvent, event.type == .leftMouseDown,
               event.eventNumber != lastClickEventNumber
            {
                lastClickEventNumber = event.eventNumber
                let click = onClick
                DispatchQueue.main.async { click?() }
            }
            return hit
        }
    }
}
