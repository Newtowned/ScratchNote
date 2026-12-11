import AppKit

/// NSTextView driven by VimEngine. Normal mode shows a block cursor (a 1-char selection).
final class VimTextView: NSTextView, VimBuffer {
    let vim = VimEngine()
    var onHideRequest: (() -> Void)?
    var onSaveRequest: (() -> Void)?
    var onNewRequest: (() -> Void)?
    var onListRequest: (() -> Void)?
    var accent = NSColor.controlAccentColor

    // Shown when the note is empty (private NSTextView hook, widely used).
    @objc var placeholderAttributedString: NSAttributedString?

    func setupVim() {
        vim.buffer = self
        vim.clipboardWrite = { text in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
        }
        vim.clipboardRead = { NSPasteboard.general.string(forType: .string) }
        applyModeStyle(vim.mode)
    }

    func applyModeStyle(_ mode: VimMode) {
        switch mode {
        case .normal:
            selectedTextAttributes = [
                .backgroundColor: accent.withAlphaComponent(0.85),
                .foregroundColor: NSColor.black,
            ]
        default:
            selectedTextAttributes = [.backgroundColor: accent.withAlphaComponent(0.32)]
        }
        needsDisplay = true
    }

    // MARK: VimBuffer

    var vimText: NSString { textStorage?.mutableString ?? NSString() }

    var vimSelection: NSRange {
        get { selectedRange() }
        set {
            setSelectedRange(newValue)
            scrollRangeToVisible(newValue)
        }
    }

    func vimReplace(_ range: NSRange, with text: String) {
        guard let ts = textStorage else { return }
        if shouldChangeText(in: range, replacementString: text) {
            ts.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: typingAttributes))
            didChangeText()
        }
        setSelectedRange(NSRange(location: range.location + (text as NSString).length, length: 0))
    }

    func vimUndo() { undoManager?.undo() }
    func vimRedo() { undoManager?.redo() }
    func vimBreakUndo() { breakUndoCoalescing() }

    // MARK: Events

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() { super.keyDown(with: event); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags.contains(.command) { super.keyDown(with: event); return }
        let ctrl = flags.contains(.control)
        var key = ctrl ? (event.charactersIgnoringModifiers ?? "") : (event.characters ?? "")
        // Dead keys (^ ¨ ` on French layouts) produce no characters: use the bare key in normal mode.
        if key.isEmpty && vim.mode != .insert { key = event.charactersIgnoringModifiers ?? "" }
        if event.keyCode == 53 { key = VimEngine.esc }
        if vim.handle(key, ctrl: ctrl) { return }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() ?? "" {
        case "a": selectAll(nil); vim.syncAfterMouse(); return true
        case "c": copy(nil); return true
        case "x": cut(nil); return true
        case "v": pasteAsPlainText(nil); return true
        case "z":
            if flags.contains(.shift) { undoManager?.redo() } else { undoManager?.undo() }
            return true
        case "w": onHideRequest?(); return true
        case "s": onSaveRequest?(); return true
        case "n": onNewRequest?(); return true
        case "l": onListRequest?(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)  // runs the drag loop until mouse up
        vim.syncAfterMouse()
    }
}
