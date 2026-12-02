// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Foundation
import SoltzRender
import SoltzVT
import SwiftUI
import Synchronization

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

/// One terminal: Ghostty's terminal-state library (`SoltzVT`) under the app's own renderer and view (`SoltzRender`).
/// It never runs a process: bytes come in through `feed`, keystrokes and protocol replies go out through `onInput`.
@MainActor
public final class SoltzTerminalModel {
    private static let liveModels = NSHashTable<SoltzTerminalModel>.weakObjects()
    private static var systemColorsObserver: NSObjectProtocol?
    /// The system going light or dark by itself (Auto, or the user in System Settings) while the app follows it: only
    /// a change of Settings' own choice calls `syncAppearance` otherwise, and the terminals kept the other palette.
    private static var appearanceObserver: NSKeyValueObservation?

    /// The terminal's view, which lives as long as the model: SwiftUI mounts it and takes it down (`SoltzTerminalView`),
    /// and the screen and its scrollback stay across a change of tab.
    nonisolated let view: TerminalSurface
    /// Whether its pane is on screen. One that is not draws nothing, whatever its shell prints, until it is again.
    public var isShown: Bool {
        get { view.isShown }
        set { view.isShown = newValue }
    }
    /// The user allowed this terminal's programs to set the clipboard until it closes.
    private var allowsClipboardWrites = false
    /// Asked for the keys before it could take them (`focus`, `refocus`).
    private var pendingFocus = false
    /// Its view has been in a window (`Host.viewDidMoveToWindow`, `readScreenText`).
    var appeared = false
    /// The title the app was last told, the one a program last set (none for none, or an empty one), and the
    /// folder a shell last reported.
    private var title: String?, named = "", folder: String?

    /// Window title set by the remote side (OSC 0/2).
    public var onTitleChange: ((String) -> Void)?
    /// Working directory reported by a shell on this Mac (OSC 7), as a path.
    public var onWorkingDirectoryChange: ((String) -> Void)?
    /// True when the terminal's program calls for the user (the bell, or a notification: OSC 9, OSC 777) while the
    /// keys are elsewhere; false once the terminal has them.
    public var onAttention: ((Bool) -> Void)?
    /// The terminal's program calls for the user, wherever the keys are: the bell (nil), or a notification and what
    /// it says.
    public var onCall: ((String?) -> Void)?
    /// The terminal has the keys.
    public var isFocused: Bool { view.hasKeys }
    /// How many frames it has drawn: what a measurement of its scrolling counts.
    public var framesDrawn: Int { view.framesDrawn }

    /// Updates every open terminal's font when the configuration changed.
    @discardableResult
    public static func setSharedFont(family: String?, size: Double, lineHeight: Double) -> Bool {
        for model in liveModels.allObjects { model.setFont(family: family, size: size, lineHeight: lineHeight) }
        return true
    }

    /// Pushes the app's current appearance to every open terminal.
    public static func syncAppearance() {
        let dark = isDark
        for model in liveModels.allObjects { model.colour(dark: dark) }
    }

    private static var isDark: Bool {
        guard let app = NSApp else { return false }
        return (app.appearance ?? app.effectiveAppearance).bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// Colours follow the app's appearance: the light (Alabaster) and dark (Afterglow) palettes.
    /// - Parameters:
    ///   - fontFamily: `nil` for the built-in font.
    ///   - lineHeight: multiplier; 1.2 makes each cell 20% taller.
    ///   - onInput: bytes to send to the remote side. Keys come on the main thread, the terminal's own answers on
    ///     the thread that calls `feed`.
    ///   - onResize: new grid size.
    public init(
        fontFamily: String? = nil,
        fontSize: Double = 13,
        lineHeight: Double = 1,
        onInput: @escaping @Sendable (Data) -> Void,
        onResize: @escaping @Sendable (SoltzTerminalSize) -> Void
    ) {
        let font = Self.font(family: fontFamily, size: fontSize, lineHeight: lineHeight)
        // Nil only when the library cannot have the memory for a screen of 80 by 24.
        guard let view = TerminalSurface(fontName: font.name, pointSize: font.size, lineHeight: font.lineHeight) else {
            fatalError("no memory for a terminal")
        }
        self.view = view
        view.onInput = onInput
        // Its program is told of a grid that changed, not of the same grid on a display of another scale: every
        // telling is a resize of the session on its host.
        let grid = Mutex<[Int]>([])
        view.onResize = { columns, rows, width, height in
            let changed = grid.withLock { last in
                defer { last = [columns, rows] }
                return last != [columns, rows]
            }
            if changed { onResize(SoltzTerminalSize(columns: columns, rows: rows, widthPixels: width, heightPixels: height)) }
        }
        view.onFocusChange = { [weak self] has in if has { self?.onAttention?(false) } }
        view.onLink = { NSWorkspace.shared.open($0) }
        // Lines pasted into a program that takes each as typed, and a program setting the clipboard (OSC 52), are the
        // user's call: asked about here, never decided silently. Reading the clipboard is refused by the terminal itself.
        view.onUnsafePaste = { [weak self] text, paste in self?.confirm(write: false, text) { paste() } }
        view.withTerminal { listen(to: $0) }
        colour(dark: Self.isDark)
        Self.liveModels.add(self)
        // One for the process: the accent's colour is the selection's in every open terminal.
        if Self.appearanceObserver == nil, let app = NSApp {
            Self.appearanceObserver = app.observe(\.effectiveAppearance) { _, _ in
                DispatchQueue.main.async { Self.syncAppearance() }
            }
        }
        if Self.systemColorsObserver == nil {
            Self.systemColorsObserver = NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { Self.syncAppearance() }
            }
        }
    }

    /// What the terminal reports of its program: on the thread its output is read on and with the terminal held, so
    /// each is handed on to the main thread and nothing is asked of the terminal meanwhile.
    private nonisolated func listen(to terminal: VTTerminal) {
        terminal.onTitleChange = { [weak self] title in self?.onMain { $0.titled(title) } }
        terminal.onWorkingDirectoryChange = { [weak self] raw in self?.onMain { $0.moved(raw) } }
        // No more than a bell in a tenth of a second and a notification in a second, as Ghostty's surface let through:
        // a host can print bells without end, and each is work on the main thread. One call at a time is in here, so
        // the times need no lock.
        var (rung, notified) = (0.0, 0.0)
        terminal.onBell = { [weak self] in
            let now = ProcessInfo.processInfo.systemUptime
            guard now - rung >= 0.1 else { return }
            rung = now
            self?.onMain { $0.called(nil) }
        }
        terminal.onNotification = { [weak self] title, body in
            let now = ProcessInfo.processInfo.systemUptime
            guard now - notified >= 1 else { return }
            notified = now
            self?.onMain { $0.called(body.isEmpty ? title : body) }
        }
        terminal.onClipboardWrite = { [weak self] text in self?.onMain { $0.copy(text) } }
    }

    private nonisolated func onMain(_ body: @escaping @MainActor (SoltzTerminalModel) -> Void) {
        DispatchQueue.main.async { [weak self] in if let self { body(self) } }
    }

    /// A program's title. An empty one is none again: the terminal is called by its shell's folder until a program
    /// names it, as under Ghostty's own surface (a shell that sets no title has its tab follow `cd`).
    private func titled(_ next: String) {
        named = next
        tell(next.isEmpty ? folder ?? "" : next)
    }

    private func tell(_ next: String) {
        guard next != title else { return }
        title = next
        onTitleChange?(next)
    }

    private func moved(_ raw: String) {
        guard let next = Self.folder(raw), next != folder else { return }
        folder = next
        onWorkingDirectoryChange?(next)
        if named.isEmpty { tell(next) }
    }

    /// The folder a shell on this Mac says it is in (`file://host/path`), or nil: what a shell on another machine
    /// says is no folder here, and a host can print anything.
    /// Read as the core reads it (`osc7_path`), not as a URL: a shell prints its folder as it is, so a `#` or a `?`
    /// is part of a name, and a `%` may be one too. No path with a control character in it is a folder's.
    nonisolated static func folder(_ raw: String) -> String? {
        guard raw.hasPrefix("file://") else { return nil }
        let rest = raw.dropFirst("file://".count)
        guard let slash = rest.firstIndex(of: "/") else { return nil }
        var name = [CChar](repeating: 0, count: 256)
        gethostname(&name, name.count - 1)
        let (host, written) = (String(rest[..<slash]), String(rest[slash...]))
        let here = host.isEmpty || host == "localhost" || host.caseInsensitiveCompare(name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }) == .orderedSame
        let path = written.removingPercentEncoding ?? written
        return here && !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) ? path : nil
    }

    private func called(_ text: String?) {
        if !isFocused { onAttention?(true) }
        onCall?(text)
    }

    /// Stops drawing and stops telling: what its program prints from now on goes nowhere.
    public func close() {
        Self.liveModels.remove(self)
        (onTitleChange, onWorkingDirectoryChange, onAttention, onCall) = (nil, nil, nil, nil)
        (view.onFocusChange, view.onUnsafePaste, view.onLink) = (nil, nil, nil)
        // Its program prints on until the core has closed it too: what it asks from here on is asked of nobody, and
        // the clipboard it was allowed is its no longer.
        allowsClipboardWrites = false
        view.withTerminal { terminal in
            (terminal.onTitleChange, terminal.onWorkingDirectoryChange, terminal.onBell) = (nil, nil, nil)
            (terminal.onNotification, terminal.onClipboardWrite) = (nil, nil)
        }
        isShown = false
    }

    struct Palette {
        var foreground, background, cursor: VTColor
        var colours: [VTColor]
    }

    /// Alabaster.
    static let light = Palette(foreground: 0x000000, background: 0xF7F7F7, cursor: 0x007ACC, colours: [
        0x000000, 0xAA3731, 0x448C27, 0xCB8800, 0x325CC0, 0x7A3E9D, 0x0083B2, 0xF7F7F7,
        0x777777, 0xF03E31, 0x60CB00, 0xFFBC5D, 0x007ACC, 0xE64CE6, 0x00AACB, 0xF7F7F7,
    ])
    /// Afterglow, but for its grey ("bright black", what programs draw their asides in): its own, 505050, is the
    /// shade of the glass it is on.
    static let dark = Palette(foreground: 0xD0D0D0, background: 0x212121, cursor: 0xD0D0D0, colours: [
        0x151515, 0xAC4142, 0x7E8E50, 0xE4B567, 0x6C99BB, 0x9F4E86, 0x7DD5CF, 0xD0D0D0,
        0x969696, 0xAC4142, 0x7E8E50, 0xE4B567, 0x6C99BB, 0x9F4E86, 0x7DD5CF, 0xF5F5F5,
    ])

    /// The system's own selection: its selected-text colours, the accent's shade behind white text in dark and
    /// black text in light. Text left in its own colours was faint where a program had dimmed it. Nil when the
    /// system gives none: the terminal's two colours change places then.
    static func selection(dark: Bool) -> (background: VTColor, text: VTColor)? {
        var colours: [VTColor] = []
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            for colour in [NSColor.selectedTextBackgroundColor, .selectedTextColor] {
                guard let rgb = colour.usingColorSpace(.sRGB) else { continue }
                func part(_ value: CGFloat) -> UInt8 { UInt8((value * 255).rounded().clamped(to: 0 ... 255)) }
                colours.append(VTColor(red: part(rgb.redComponent), green: part(rgb.greenComponent), blue: part(rgb.blueComponent)))
            }
        }
        return colours.count == 2 ? (colours[0], colours[1]) : nil
    }

    /// The palette of an appearance. The terminal's background is the palette's for reverse video and for a program
    /// that asks; where a cell has none of its own nothing is drawn, and what is behind the view shows.
    func colour(dark: Bool) {
        let palette = dark ? Self.dark : Self.light
        view.withTerminal { terminal in
            terminal.setForeground(palette.foreground)
            terminal.setBackground(palette.background)
            terminal.setCursorColor(palette.cursor)
            terminal.setPalette(palette.colours)
            terminal.isDark = dark
        }
        view.selection = Self.selection(dark: dark)
    }

    /// Selects everything in the terminal, scrollback included.
    @discardableResult
    public func selectAll() -> Bool {
        view.selectAll(nil)
        return true
    }

    /// Its programs run on this Mac: they may hand images over in shared memory (terminal-browser's frames). Never
    /// for a host's, which would be naming this Mac's shared memory.
    public func allowSharedMemoryImages() { view.withTerminal { $0.allowSharedMemoryImages() } }

    /// Find in the scrollback and on the screen: the newest match of `text` is selected and shown; "" ends the find.
    /// Which match is selected (1 the newest) and how many there are.
    public func find(_ text: String) -> (current: Int?, total: Int) { view.find(text) }

    /// The next match up through the history (`older`), or back down.
    public func findAgain(older: Bool) -> (current: Int?, total: Int) { view.findAgain(older: older) }

    /// Output from the remote side, from any thread: it returns when the terminal has taken the bytes.
    public nonisolated func feed(_ data: Data) {
        view.feed(data)
    }

    /// Always true: a font the Mac does not have is drawn in the built-in one.
    @discardableResult
    public func setFont(family: String?, size: Double, lineHeight: Double) -> Bool {
        let font = Self.font(family: family, size: size, lineHeight: lineHeight)
        view.setFont(name: font.name, pointSize: font.size, lineHeight: font.lineHeight)
        return true
    }

    /// A setting as the view takes it: no family for a blank one, and a size and a line height that are numbers a
    /// line can be drawn at (settings can arrive from synced data).
    /// The font a terminal with these settings draws in, for text beside it that is to read the same (the editor's).
    @MainActor public static func plainFont(family: String?, size: Double) -> NSFont {
        let font = font(family: family, size: size, lineHeight: 1)
        return TerminalFonts.plain(named: font.name, size: font.size)
    }

    nonisolated static func font(family: String?, size: Double, lineHeight: Double) -> (name: String?, size: CGFloat, lineHeight: CGFloat) {
        let family = (family ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (family.isEmpty ? nil : family, size.isFinite && size > 0 ? min(size, 200) : 13,
                lineHeight.isFinite && lineHeight > 0 ? min(max(lineHeight, 0.5), 4) : 1)
    }

    private func copy(_ text: String) {
        confirm(write: true, text) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    private func confirm(write: Bool, _ contents: String, then allow: @escaping () -> Void) {
        if write, allowsClipboardWrites { return allow() }
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = write ? "Let This Terminal Change the Clipboard?" : "Paste This Text?"
        let shown = contents.count > 300 ? contents.prefix(300) + "…" : contents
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
            guard response == .alertSecondButtonReturn else { return }
            if write, alert.suppressionButton?.state == .on { self?.allowsClipboardWrites = true }
            allow()
        }
    }

    /// Makes the terminal the first responder (it then receives keys and Edit menu copy/paste), now or as soon as it
    /// is in a window and seen.
    public func focus() {
        pendingFocus = true
        DispatchQueue.main.async { [weak self] in self?.refocus() }
    }

    func refocus() {
        guard pendingFocus, let window = view.window, !view.isHiddenOrHasHiddenAncestor else { return }
        if window.firstResponder !== view { window.makeFirstResponder(view) }
        pendingFocus = false
    }

    /// Scrollback plus screen as text, soft-wrapped rows joined: what has been fed so far. `nil` until the view has
    /// appeared: "on screen" is what a test asks of it. From then on it is read wherever the view is, as a session
    /// whose workspace was left is.
    public func readScreenText() -> String? {
        if view.window != nil { appeared = true }
        return appeared ? view.withTerminal { $0.text() } : nil
    }
}

extension VTColor: @retroactive ExpressibleByIntegerLiteral {
    /// 0xRRGGBB.
    public init(integerLiteral hex: UInt32) {
        self.init(red: UInt8(hex >> 16 & 0xFF), green: UInt8(hex >> 8 & 0xFF), blue: UInt8(hex & 0xFF))
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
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

        /// Where the terminal is in it: two points in from every edge, Ghostty's own `window-padding`.
        private var room: NSRect { bounds.width > 4 && bounds.height > 4 ? bounds.insetBy(dx: 2, dy: 2) : .zero }

        func attach(model: SoltzTerminalModel) {
            guard self.model !== model else { return }
            if self.model.view.superview === self {
                self.model.view.removeFromSuperview()
            }
            self.model = model
            if window != nil { model.appeared = true }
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

        override public func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // The keys it was asked to take before it was in a window (`SoltzTerminalModel.focus`).
            guard window != nil else { return }
            model.appeared = true
            DispatchQueue.main.async { [model] in model.refocus() }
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
                if model.view.frame.isEmpty, size.width > 0, size.height > 0 { model.view.frame = room }
                return
            }
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settle), object: nil)
            // The terminal takes a size that has stood, and not each one a glide or a drag goes through: its program
            // is told of every size it takes and draws again for it, and what a shell drew for a size the terminal
            // has left by then wraps where it was not meant to. A prompt with the time at its right was left
            // behind so for each column of a divider's drag, and every one stayed in the scrollback.
            let held = animated || inLiveResize || NSEvent.pressedMouseButtons != 0
            if held, model.view.frame.width > 0 {
                perform(#selector(settle), with: nil, afterDelay: 0.05, inModes: [.common])
            } else {
                settle()
            }
        }

        @objc private func settle() {
            guard !unseen else { return }
            if model.view.frame != room { model.view.frame = room }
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
