import AppKit

/// The notes list shown inside the panel (⌘L, :list).
/// Keyboard first: j/k or the arrows move, Enter opens, Esc goes back to the note.
final class NoteListView: NSView {
    private(set) var notes: [NoteInfo] = []
    private(set) var selected = 0
    private var currentURL: URL?
    private var top = 0           // first visible row
    private var pendingG = false

    var accent = NSColor.controlAccentColor
    var font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
    var onOpen: ((URL) -> Void)?
    var onClose: (() -> Void)?
    var onNew: (() -> Void)?
    var onHide: (() -> Void)?

    /// Horizontal room for the selection highlight around the text column.
    static let bleed: CGFloat = 10
    private var rowHeight: CGFloat { ceil(font.pointSize * 2.35) }
    private var visibleRows: Int { max(1, Int(bounds.height / rowHeight)) }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func show(_ notes: [NoteInfo], current: URL?) {
        self.notes = notes
        currentURL = current
        selected = notes.firstIndex { $0.url.standardizedFileURL == current?.standardizedFileURL } ?? 0
        top = 0
        pendingG = false
        keepSelectionVisible()
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let b = Self.bleed
        if notes.isEmpty {
            let s = NSAttributedString(string: "No notes yet. ⌘N starts one.", attributes: [
                .font: font, .foregroundColor: NSColor(white: 1, alpha: 0.35),
            ])
            s.draw(at: NSPoint(x: b, y: 6))
            return
        }
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let dateFont = NSFont.monospacedSystemFont(ofSize: max(10, font.pointSize - 3), weight: .regular)
        let end = min(notes.count, top + visibleRows)
        for i in top..<end {
            let note = notes[i]
            let y = CGFloat(i - top) * rowHeight
            let row = NSRect(x: 0, y: y, width: bounds.width, height: rowHeight)
            if i == selected {
                accent.withAlphaComponent(0.22).setFill()
                NSBezierPath(roundedRect: row.insetBy(dx: 0, dy: 2), xRadius: 8, yRadius: 8).fill()
            }
            let isCurrent = note.url.standardizedFileURL == currentURL?.standardizedFileURL
            let date = NSAttributedString(string: NoteLibrary.relativeDate(note.modified), attributes: [
                .font: dateFont, .foregroundColor: NSColor(white: 1, alpha: i == selected ? 0.55 : 0.32),
            ])
            let dw = date.size().width
            date.draw(at: NSPoint(x: bounds.width - b - dw, y: y + (rowHeight - date.size().height) / 2))

            let title = NSAttributedString(string: note.title, attributes: [
                .font: font,
                .foregroundColor: isCurrent ? accent : NSColor(white: 0.94, alpha: note.title == "Empty note" ? 0.4 : 1),
                .paragraphStyle: para,
            ])
            let th = title.size().height
            title.draw(with: NSRect(x: b, y: y + (rowHeight - th) / 2, width: bounds.width - 2 * b - dw - 16, height: th),
                       options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
        // More rows below or above: a thin bar on the right edge.
        if notes.count > visibleRows {
            let h = bounds.height * CGFloat(visibleRows) / CGFloat(notes.count)
            let yy = bounds.height * CGFloat(top) / CGFloat(notes.count)
            NSColor(white: 1, alpha: 0.18).setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.width - 3, y: yy, width: 3, height: h), xRadius: 1.5, yRadius: 1.5).fill()
        }
    }

    // MARK: Selection

    private func select(_ i: Int) {
        guard !notes.isEmpty else { return }
        selected = min(max(i, 0), notes.count - 1)
        keepSelectionVisible()
        needsDisplay = true
    }

    private func keepSelectionVisible() {
        if selected < top { top = selected }
        if selected >= top + visibleRows { top = selected - visibleRows + 1 }
        top = max(0, min(top, max(0, notes.count - visibleRows)))
    }

    private func openSelected() {
        guard notes.indices.contains(selected) else { return }
        onOpen?(notes[selected].url)
    }

    // MARK: Events

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let ctrl = flags.contains(.control)
        let key = event.charactersIgnoringModifiers ?? ""
        let wasG = pendingG
        pendingG = false
        switch event.keyCode {
        case 125: select(selected + 1); return                 // down
        case 126: select(selected - 1); return                 // up
        case 36, 76: openSelected(); return                    // return, enter
        case 53: onClose?(); return                            // escape
        default: break
        }
        if ctrl {
            switch key {
            case "n", "j": select(selected + 1)
            case "p", "k": select(selected - 1)
            case "[", "c": onClose?()
            case "d": select(selected + visibleRows / 2)
            case "u": select(selected - visibleRows / 2)
            default: super.keyDown(with: event)
            }
            return
        }
        switch key {
        case "j": select(selected + 1)
        case "k": select(selected - 1)
        case "g": if wasG { select(0) } else { pendingG = true }
        case "G": select(notes.count - 1)
        case "o", "l", " ": openSelected()
        case "q", "h": onClose?()
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command), window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() ?? "" {
        case "l": onClose?(); return true
        case "n": onNew?(); return true
        case "w": onHide?(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let i = top + Int(p.y / rowHeight)
        guard notes.indices.contains(i) else { return }
        select(i)
        openSelected()
    }

    override func scrollWheel(with event: NSEvent) {
        let dy = event.scrollingDeltaY
        guard abs(dy) > 0.5 else { return }
        let step = event.hasPreciseScrollingDeltas ? Int((-dy / rowHeight).rounded()) : (dy > 0 ? -1 : 1)
        if step != 0 { select(selected + step) }
    }
}
