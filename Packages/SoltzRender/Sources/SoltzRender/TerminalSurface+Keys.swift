// SPDX-License-Identifier: AGPL-3.0-only
import AppKit
import Carbon.HIToolbox
import SoltzVT

/// What the keyboard keeps between events.
final class KeyState {
    /// What an input method is still putting together: shown at the cursor, not yet the program's. Empty when none.
    var marked = ""
    /// The text committed during the key now being handled, which `keyDown` sends with that key; nil outside one.
    var committed: [String]?
    let encoder = VTKeyEncoder()
    var onUnsafePaste: ((String, @escaping () -> Void) -> Void)?
}

// MARK: Keys

extension TerminalSurface {
    override public var acceptsFirstResponder: Bool { true }

    override public func keyDown(with event: NSEvent) {
        // Where Option is Alt, the layout is asked what the key types without it: Option-b is b with Alt held, not ∫.
        var typed = event
        if event.modifierFlags.contains(.option), Self.optionIsAlt {
            let flags = event.modifierFlags.subtracting(.option)
            typed = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: flags,
                                     timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                     characters: event.characters(byApplyingModifiers: flags) ?? "",
                                     charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                                     isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event
        }
        // The input method has the key first: it keeps it, commits text with it (`insertText`) or hands it back
        // (`doCommand`). It is given AppKit's own event wherever that will do: Korean input goes wrong on a copy.
        let wasMarked = hasMarkedText()
        keys.committed = []
        interpretKeyEvents([typed])
        let committed = keys.committed ?? []
        keys.committed = nil
        // A key that ended a composition was the input method's too: Delete on the last letter it held rubs out
        // that letter, and nothing of the program's.
        let composing = hasMarkedText() || wasMarked
        var key = Self.key(event, action: event.isARepeat ? .repeat : .press, typedWith: typed.modifierFlags)

        if committed.isEmpty {
            if composing, Self.isControl(event.characters) { return }
            (key.text, key.composing) = (Self.text(typed), composing)
            return send(key)
        }
        for text in committed where !(composing && Self.isControl(text)) {
            // What ends a composition is text of no one key; what a key types at once is that key's text.
            send(wasMarked ? VTKeyEvent(keyCode: nil, text: text) : { key.text = Self.plain(text); return key }())
        }
        // An arrow that ended a composition (Korean commits on one) is still an arrow for the program. Not a bare
        // left one: AppKit has by then left the cursor before the syllable, where the user sent it.
        let held = !event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command])
        if wasMarked, [124, 125, 126].contains(event.keyCode) || (event.keyCode == 123 && held) {
            key.text = ""
            send(key)
        }
    }

    override public func keyUp(with event: NSEvent) {
        send(Self.key(event, action: .release), typing: false)
    }

    override public func flagsChanged(with event: NSEvent) {
        // The bit of the flags that is each modifier key's own, left apart from right: set, that key went down.
        let own: [UInt16: Int32] = [56: NX_DEVICELSHIFTKEYMASK, 60: NX_DEVICERSHIFTKEYMASK, 59: NX_DEVICELCTLKEYMASK,
                                    62: NX_DEVICERCTLKEYMASK, 58: NX_DEVICELALTKEYMASK, 61: NX_DEVICERALTKEYMASK,
                                    55: NX_DEVICELCMDKEYMASK, 54: NX_DEVICERCMDKEYMASK, 57: NX_ALPHASHIFTMASK]
        guard let bit = own[event.keyCode], !hasMarkedText() else { return }
        send(Self.key(event, action: event.modifierFlags.rawValue & UInt(bit) != 0 ? .press : .release), typing: false)
    }

    /// Two keys AppKit keeps from `keyDown`: Control-Return, which it has for a contextual menu, and Control-/, at
    /// which it beeps. The second goes as Control-_, which is the character a terminal sends for it.
    override public func performKeyEquivalent(with event: NSEvent) -> Bool {
        let held = event.modifierFlags.intersection([.shift, .control, .option, .command])
        // Every view of the window is asked, not the one with the keys alone.
        guard event.type == .keyDown, window?.firstResponder === self, held.contains(.control) else { return false }
        switch event.charactersIgnoringModifiers {
        case "\r": keyDown(with: event)
        case "/" where held == .control:
            guard let under = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
                                               timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
                                               characters: "_", charactersIgnoringModifiers: "_",
                                               isARepeat: event.isARepeat, keyCode: event.keyCode) else { return false }
            keyDown(with: under)
        default: return false
        }
        return true
    }

    /// AppKit's key as the encoder's, without its text. `flags`: the modifiers the layout was asked for the text with.
    static func key(_ event: NSEvent, action: VTKeyEvent.Action, typedWith flags: NSEvent.ModifierFlags? = nil) -> VTKeyEvent {
        // macOS does not say which modifiers made the text. Control and Command never do; the others are taken to
        // have, which is Ghostty's rule.
        var key = VTKeyEvent(keyCode: event.keyCode, action: action, mods: mods(event.modifierFlags),
                             consumed: mods((flags ?? event.modifierFlags).subtracting([.control, .command])))
        // A change of modifiers has no characters, and AppKit throws at one asked for them.
        if event.type != .flagsChanged {
            key.unshifted = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        }
        return key
    }

    static func mods(_ flags: NSEvent.ModifierFlags) -> VTMods {
        let both: [(NSEvent.ModifierFlags, VTMods)] = [(.shift, .shift), (.control, .control), (.option, .alt),
                                                       (.command, .command), (.capsLock, .capsLock)]
        return both.reduce(into: []) { if flags.contains($1.0) { $0.insert($1.1) } }
    }

    /// What a key typed, as the encoder is to have it.
    static func text(_ event: NSEvent) -> String {
        var typed = event.characters ?? ""
        // Control's own character (U+0003 for Control-C) is the encoder's to make: it is given the letter.
        if isControl(typed) { typed = event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control)) ?? "" }
        return plain(typed)
    }

    /// Text the encoder takes as text: not a control character (Return, Tab, Escape, Delete) nor AppKit's private
    /// character for a function key. The encoder knows such a key by its code.
    static func plain(_ text: String) -> String {
        guard let first = text.unicodeScalars.first?.value, first >= 0x20, first != 0x7F else { return "" }
        return text.unicodeScalars.count == 1 && (0xF700 ... 0xF8FF).contains(first) ? "" : text
    }

    /// One control character and no more: while an input method composes, a key that is its own.
    static func isControl(_ text: String?) -> Bool {
        guard let scalars = text?.unicodeScalars, scalars.count == 1 else { return false }
        return scalars.first!.value < 0x20
    }

    /// Whether Option is the terminal's Alt or the layout's key for more characters. The shipped engine's rule,
    /// Ghostty's with `macos-option-as-alt` left unset: Alt on the two US layouts, where Option types nothing a
    /// shell is given, and the layout's on every other, which have | or @ behind it.
    static var optionIsAlt: Bool {
        guard let layout = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let id = TISGetInputSourceProperty(layout, kTISPropertyInputSourceID) else { return false }
        let name = Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
        return name == "com.apple.keylayout.US" || name == "com.apple.keylayout.USInternational"
    }

    /// A key to the program, as its modes now have it encoded. `typing`: a key that went down, and no modifier.
    /// Such a key is seen where it lands, so the view comes back down from the scrollback, and one with text ends
    /// the selection: the shipped engine's two defaults (`scroll-to-bottom`, `selection-clear-on-typing`).
    private func send(_ key: VTKeyEvent, typing: Bool = true) {
        guard let encoder = keys.encoder else { return }
        let alt = key.mods.contains(.alt) && Self.optionIsAlt
        let bytes = withTerminal { terminal in
            let bytes = encoder.encode(key, for: terminal, optionAsAlt: alt)
            if typing, !bytes.isEmpty {
                terminal.scrollToBottom()
                if !key.text.isEmpty { terminal.clearSelection() }
            }
            return bytes
        }
        guard !bytes.isEmpty else { return }
        if typing {
            attend()
            owe()
        }
        onInput?(bytes)
    }
}

// MARK: Paste and focus

extension TerminalSurface {
    /// Asked before a paste that could run commands at once: text with a line end, for a program that has not asked
    /// for bracketed paste. Calling what it is handed sends the paste. With none set, such a paste is not sent.
    public var onUnsafePaste: ((_ text: String, _ paste: @escaping () -> Void) -> Void)? {
        get { keys.onUnsafePaste }
        set { keys.onUnsafePaste = newValue }
    }

    /// Edit › Paste: the clipboard's text.
    @objc public func paste(_: Any?) {
        if let text = Self.text(of: .general) { paste(text: text) }
    }

    /// Text as a paste: between the marks of one for a program that asked for them. `allowed`: the user said so.
    func paste(text: String, allowed: Bool = false) {
        // Judged and put together in one hold of the terminal: a program that left bracketed paste between the two
        // would get as typed what was judged as pasted.
        let pasted: Data? = withTerminal {
            guard allowed || $0.pasteIsSafe(text) else { return nil }
            $0.scrollToBottom() // what is pasted is seen where it lands, as what is typed
            return $0.paste(text)
        }
        guard let bytes = pasted else {
            onUnsafePaste?(text) { [weak self] in self?.paste(text: text, allowed: true) }
            return
        }
        attend()
        owe()
        if !bytes.isEmpty { onInput?(bytes) }
    }

    override public func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        focus(window?.isKeyWindow == true) // in a window without the keys it waits for the window to get them
        return true
    }

    override public func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        focus(false)
        return true
    }

    /// Tells a program that asked (mode 1004) that the keys came to it or left it. Called through `focus(_:)`, which
    /// knows of the window's coming and going too and tells each change once.
    func report(focus: Bool) {
        if let bytes = withTerminal({ $0.focusReport(focus) }) { onInput?(bytes) }
    }
}

// MARK: Drops

extension TerminalSurface {
    /// What is dropped on a terminal is pasted into it: files as their paths, a path's odd characters escaped for a
    /// shell, and text as it is. As a paste, so lines that would run are asked about.
    override public func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self, NSString.self]) ? .copy : []
    }

    override public func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        // The keys stay where they are: which pane has them is the app's to say, and it is not told of a drop.
        guard let text = Self.text(of: sender.draggingPasteboard) else { return false }
        paste(text: text)
        return true
    }

    /// What a pasteboard has for a terminal: files as their paths, each one word to a shell (a file copied in Finder
    /// has its name alone as text), else its text.
    static func text(of board: NSPasteboard) -> String? {
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let text = files.isEmpty ? board.string(forType: .string) : files.map { escaped($0.path) }.joined(separator: " ")
        return text?.isEmpty == false ? text : nil
    }

    /// A path as a shell reads one word: each character a shell would take for its own behind a backslash.
    static func escaped(_ path: String) -> String {
        // By the scalar: a sign with an accent after it is one character, and still a sign to a shell.
        var word = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            if " \\()[]{}<>\"'`!#$&;|*?\t\n".unicodeScalars.contains(scalar) { word.append("\\") }
            word.append(scalar)
        }
        return String(word)
    }
}

// MARK: Input methods

/// Dead keys, input methods, the character palette and dictation all type through this: what they are still putting
/// together is `keys.marked`, and what they commit is text for the program.
extension TerminalSurface: @preconcurrency NSTextInputClient {
    public func hasMarkedText() -> Bool { !keys.marked.isEmpty }

    public func markedRange() -> NSRange {
        NSRange(location: hasMarkedText() ? 0 : NSNotFound, length: keys.marked.utf16.count)
    }

    public func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }

    public func setMarkedText(_ string: Any, selectedRange _: NSRange, replacementRange _: NSRange) {
        mark((string as? NSAttributedString)?.string ?? string as? String ?? "")
    }

    public func unmarkText() { mark("") }

    private func mark(_ text: String) {
        guard text != keys.marked else { return }
        keys.marked = text
        attend()
        owe()
    }

    public func insertText(_ string: Any, replacementRange _: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        unmarkText() // committing ends what was being put together
        if keys.committed != nil {
            keys.committed?.append(text)
        } else if !text.isEmpty {
            send(VTKeyEvent(keyCode: nil, text: text)) // outside a key: the character palette, dictation
        }
    }

    /// What a key means in a text field (`moveUp:`, `insertNewline:`): nothing here, where `keyDown` sends the key
    /// itself. AppKit's own answer to one nobody takes is a beep.
    override public func doCommand(by _: Selector) {}

    public func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    public func attributedSubstring(forProposedRange _: NSRange, actualRange _: NSRangePointer?) -> NSAttributedString? { nil }

    public func characterIndex(for _: NSPoint) -> Int { 0 }

    /// The cursor's cell, on the screen: an input method puts its candidates under it.
    public func firstRect(forCharacterRange _: NSRange, actualRange _: NSRangePointer?) -> NSRect {
        var rect = bounds
        if let cell = renderer?.cell, scale > 0 {
            let at = withTerminal { $0.cursorCell }
            let (wide, high) = (cell.width / scale, cell.height / scale)
            let top = CGFloat(at.row) * high
            rect = NSRect(x: CGFloat(at.column) * wide, y: isFlipped ? top : bounds.height - top - high, width: wide, height: high)
        }
        return window?.convertToScreen(convert(rect, to: nil)) ?? rect
    }
}
