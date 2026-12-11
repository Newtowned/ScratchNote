import AppKit

// Offscreen renderer: drives the real VimEngine + MarkdownStyler + VimTextView and writes PNG frames.
// Usage: render <outdir> <mode>   mode = video | stills

let W: CGFloat = 640, H: CGFloat = 400
let accent = NSColor(calibratedRed: 0x8F/255, green: 0xB8/255, blue: 0xFF/255, alpha: 1)
let fog = NSColor(calibratedRed: 0xE3/255, green: 0xE7/255, blue: 0xEB/255, alpha: 1)
let ink = NSColor(calibratedRed: 0x1C/255, green: 0x22/255, blue: 0x30/255, alpha: 1)
let fps = 30.0

@MainActor
final class Harness: NSObject, NSTextViewDelegate {
    var now: TimeInterval = 0
    let window: NSWindow
    let panelView: NSView
    let tv: VimTextView
    let styler: MarkdownStyler
    let ts = NSTextStorage()
    let lm = NSLayoutManager()
    var activeLines = NSRange(location: NSNotFound, length: 0)
    var internalClip = ""
    var rendering = false

    override init() {
        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = 1.35
        let font = NSFont.monospacedSystemFont(ofSize: 15, weight: .regular)
        styler = MarkdownStyler(font: font, paragraph: para)
        styler.accent = accent
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H), styleMask: [.borderless],
                          backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        panelView = NSView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        window.contentView = panelView

        let inset = NSEdgeInsets(top: 26, left: 28, bottom: 44, right: 28)
        let sf = NSRect(x: inset.left, y: inset.bottom, width: W - inset.left - inset.right,
                        height: H - inset.top - inset.bottom)
        let scroll = NSScrollView(frame: sf)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        ts.addLayoutManager(lm)
        let container = NSTextContainer(size: NSSize(width: sf.width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        lm.addTextContainer(container)
        lm.delegate = styler
        tv = VimTextView(frame: NSRect(origin: .zero, size: sf.size), textContainer: container)
        tv.minSize = NSSize(width: 0, height: sf.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.drawsBackground = false
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.textContainerInset = .zero
        tv.font = font
        tv.defaultParagraphStyle = para
        tv.typingAttributes = styler.baseAttributes
        tv.accent = accent
        tv.placeholderAttributedString = NSAttributedString(string: "Note…", attributes: [
            .font: font, .foregroundColor: NSColor(white: 1, alpha: 0.25), .paragraphStyle: para,
        ])
        super.init()
        tv.setupVim()
        tv.vim.clipboardWrite = { [weak self] in self?.internalClip = $0 }
        tv.vim.clipboardRead = { [weak self] in self?.internalClip }
        tv.vim.insertEscape = "kj"
        tv.vim.insertEscapeTimeout = 0.3
        tv.vim.clock = { [weak self] in self?.now ?? 0 }
        tv.delegate = self
        scroll.documentView = tv
        panelView.addSubview(scroll)
        window.makeFirstResponder(tv)
        tv.undoManager?.groupsByEvent = false
    }

    func setText(_ s: String, cursor: Int) {
        ts.setAttributedString(NSAttributedString(string: s, attributes: styler.baseAttributes))
        tv.setSelectedRange(NSRange(location: cursor, length: 0))
        restyle()
    }

    func restyle() {
        activeLines = ts.mutableString.lineRange(for: tv.selectedRange())
        styler.restyle(ts, active: tv.selectedRange())
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if rendering { return }
        let lines = ts.mutableString.lineRange(for: tv.selectedRange())
        if lines != activeLines { restyle() }
    }

    func textDidChange(_ notification: Notification) { restyle() }

    func textView(_ textView: NSTextView, shouldChangeTypingAttributes old: [String: Any] = [:],
                  toAttributes new: [NSAttributedString.Key: Any] = [:]) -> [NSAttributedString.Key: Any] {
        styler.baseAttributes
    }

    /// Feeds one key the way VimTextView.keyDown would.
    func key(_ k: String) {
        let um = tv.undoManager!
        let group = !(tv.vim.mode == .normal && k == "u")
        if group { um.beginUndoGrouping() }
        defer { if group { um.endUndoGrouping() } }
        if tv.vim.handle(k) { return }
        if k == "\n" { tv.insertNewline(nil) } else { tv.insertText(k, replacementRange: tv.selectedRange()) }
    }

    // MARK: drawing

    /// Panel image (transparent outside the rounded rect).
    func panelImage(caretOn: Bool) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * 2), pixelsHigh: Int(H * 2),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: W, height: H)
        // Selection/cursor as temporary attributes (the window is offscreen, so never key).
        let sel = tv.selectedRange()
        let mode = tv.vim.mode
        rendering = true
        tv.setSelectedRange(NSRange(location: sel.location, length: 0))
        if sel.length > 0 {
            if mode == .normal {
                ts.addAttributes([.backgroundColor: accent.withAlphaComponent(0.85),
                                  .foregroundColor: NSColor.black], range: sel)
            } else {
                ts.addAttributes([.backgroundColor: accent.withAlphaComponent(0.32)], range: sel)
            }
        }
        defer {
            tv.setSelectedRange(sel)
            rendering = false
            restyle()
        }
        NSGraphicsContext.saveGraphicsState()
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = ctx
        let bounds = NSRect(x: 0, y: 0, width: W, height: H)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 18, yRadius: 18)
        NSGradient(colors: [NSColor(calibratedWhite: 0.118, alpha: 0.98), NSColor(calibratedWhite: 0.085, alpha: 0.98)])!
            .draw(in: shape, angle: -90)
        NSColor(white: 1, alpha: 0.09).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        ctx.restoreGraphicsState()
        NSGraphicsContext.restoreGraphicsState()

        tv.needsDisplay = true
        panelView.cacheDisplay(in: bounds, to: rep)

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!
        // Insert caret
        if mode == .insert && caretOn {
            let r = caretRect(sel.location)
            let origin = tv.convert(r.origin, to: panelView)
            let flipped = NSRect(x: origin.x, y: origin.y, width: 2, height: r.height)
            accent.setFill()
            NSBezierPath(rect: flipped).fill()
        }
        // Mode label
        let label = NSAttributedString(string: mode.rawValue.uppercased(), attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: mode == .normal ? NSColor(white: 1, alpha: 0.35) : accent,
            .kern: 1.6,
        ])
        let lw = label.size().width
        label.draw(at: NSPoint(x: W - 28 - lw, y: 16))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// Caret rect in text view coordinates (flipped), from the layout manager.
    func caretRect(_ p: Int) -> NSRect {
        let s = ts.mutableString
        let n = s.length
        lm.ensureLayout(for: tv.textContainer!)
        if n == 0 {
            let f = lm.extraLineFragmentRect
            let h = styler.baseFont.ascender - styler.baseFont.descender
            return NSRect(x: 0, y: (f.height > 0 ? f.minY : 0) + h + 2, width: 2, height: h + 2)
        }
        func lineHeight(_ frag: NSRect) -> (CGFloat, CGFloat) {
            let h = styler.baseFont.ascender - styler.baseFont.descender + 3
            return (frag.minY + (frag.height - h) / 2 + h + 1, h)
        }
        if p < n && s.character(at: p) != 10 {
            let g = lm.glyphIndexForCharacter(at: p)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let loc = lm.location(forGlyphAt: g)
            let (bottom, h) = lineHeight(frag)
            return NSRect(x: frag.minX + loc.x, y: bottom, width: 2, height: h)
        }
        if p > 0 && s.character(at: p - 1) != 10 {
            let g = lm.glyphIndexForCharacter(at: p - 1)
            let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
            let b = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tv.textContainer!)
            let (bottom, h) = lineHeight(frag)
            return NSRect(x: b.maxX, y: bottom, width: 2, height: h)
        }
        if p == n {
            let f = lm.extraLineFragmentRect
            let (bottom, h) = lineHeight(f)
            return NSRect(x: 0, y: bottom, width: 2, height: h)
        }
        let g = lm.glyphIndexForCharacter(at: p)
        let frag = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let (bottom, h) = lineHeight(frag)
        return NSRect(x: 0, y: bottom, width: 2, height: h)
    }
}

// MARK: - Scene (video)

let SW: CGFloat = 840, SH: CGFloat = 560
let panelOrigin = NSPoint(x: (SW - W) / 2, y: 104)

func keycap(_ text: String, at x: CGFloat, y: CGFloat, alpha: CGFloat) -> CGFloat {
    let a = NSAttributedString(string: text, attributes: [
        .font: NSFont.systemFont(ofSize: 15, weight: .medium),
        .foregroundColor: ink.withAlphaComponent(alpha),
    ])
    let sz = a.size()
    let w = max(30, sz.width + 18), h: CGFloat = 30
    let r = NSRect(x: x, y: y, width: w, height: h)
    NSColor(calibratedRed: 0.72, green: 0.76, blue: 0.81, alpha: alpha).setFill()
    NSBezierPath(roundedRect: r.offsetBy(dx: 0, dy: -2), xRadius: 7, yRadius: 7).fill()
    NSColor(calibratedWhite: 1, alpha: alpha).setFill()
    NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
    a.draw(at: NSPoint(x: x + (w - sz.width) / 2, y: y + (h - sz.height) / 2))
    return w
}

func scene(_ panel: NSBitmapImageRep?, alpha: CGFloat, scale: CGFloat, keys: [String], keysAlpha: CGFloat,
           caption: String?) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(SW * 2), pixelsHigh: Int(SH * 2),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: SW, height: SH)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current!.imageInterpolation = .high
    fog.setFill()
    NSRect(x: 0, y: 0, width: SW, height: SH).fill()
    if let panel, alpha > 0 {
        let w = W * scale, h = H * scale
        let r = NSRect(x: panelOrigin.x + (W - w) / 2, y: panelOrigin.y + (H - h) / 2, width: w, height: h)
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow()
        sh.shadowColor = NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.18, alpha: 0.32 * alpha)
        sh.shadowBlurRadius = 46
        sh.shadowOffset = NSSize(width: 0, height: -20)
        sh.set()
        NSColor(calibratedWhite: 0.15, alpha: alpha).setFill()
        NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 18 * scale, yRadius: 18 * scale).fill()
        NSGraphicsContext.restoreGraphicsState()
        panel.draw(in: r, from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
    }
    // Keystroke strip
    if !keys.isEmpty && keysAlpha > 0 {
        var total: CGFloat = 0
        for k in keys {
            let a = NSAttributedString(string: k, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium)])
            total += max(30, a.size().width + 18) + 6
        }
        if let caption {
            let c = NSAttributedString(string: caption, attributes: [.font: NSFont.systemFont(ofSize: 14)])
            total += c.size().width + 10
        }
        var x = (SW - total) / 2
        for k in keys { x += keycap(k, at: x, y: 36, alpha: keysAlpha) + 6 }
        if let caption {
            let c = NSAttributedString(string: caption, attributes: [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: ink.withAlphaComponent(0.6 * keysAlpha),
            ])
            c.draw(at: NSPoint(x: x + 6, y: 42))
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func save(_ rep: NSBitmapImageRep, _ path: String) {
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

// MARK: - Script

enum Step {
    case wait(Double)
    case show, hide
    case type(String)             // insert-mode typing
    case keys(String, String?)    // normal-mode keys (shown as keycaps) + caption
    case hotkey                   // shows ⌥N keycaps
}

@MainActor
func runVideo(_ out: String) {
    let h = Harness()
    h.setText("", cursor: 0)
    var frame = 0
    var alpha: CGFloat = 0
    var scale: CGFloat = 0.97
    var keys: [String] = []
    var keysAlpha: CGFloat = 0
    var caption: String?
    var lastKeyTime: Double = -10
    var lastTypeTime: Double = -10
    var rng = SystemRandomNumberGenerator()
    var visible = false

    func emit(_ n: Int = 1) {
        for _ in 0..<n {
            h.now = Double(frame) / fps
            let sinceType = h.now - lastTypeTime
            let caretOn = sinceType < 0.5 || Int(h.now / 0.53) % 2 == 0
            if h.now - lastKeyTime > 1.4 { keysAlpha = max(0, keysAlpha - 0.12) }
            let panel = alpha > 0 ? h.panelImage(caretOn: caretOn) : nil
            let rep = scene(panel, alpha: alpha, scale: scale, keys: keys, keysAlpha: keysAlpha, caption: caption)
            save(rep, String(format: "%@/f%05d.png", out, frame))
            frame += 1
        }
    }
    func pushKeys(_ ks: [String], _ cap: String?, reset: Bool) {
        if reset || keysAlpha <= 0.01 { keys = [] }
        keys += ks
        if keys.count > 9 { keys.removeFirst(keys.count - 9) }
        caption = cap
        keysAlpha = 1
        lastKeyTime = Double(frame) / fps
    }

    let script: [Step] = [
        .wait(0.6),
        .hotkey, .show, .wait(0.7),
        .type("# Thursday\n"),
        .type("- [ ] call the plumber before noon\n"),
        .type("- [ ] ship **v1.0.1** to the tap\n"),
        .type("- [ ] reply to Maya about `config.toml`\n"),
        .type("\n> write it down before it's gone"),
        .wait(0.5),
        .type("kj"),
        .wait(0.6),
        .keys("gg", "top of the note"), .wait(0.5),
        .keys("j", nil), .wait(0.35),
        .keys("fp", "find “p”"), .wait(0.5),
        .keys("ciw", "change inner word"), .wait(0.3),
        .type("electrician"),
        .type("kj"), .wait(0.6),
        .keys("0", nil), .wait(0.3),
        .keys("f]", "find “]”"), .wait(0.3),
        .keys("h", nil), .wait(0.25),
        .keys("rx", "replace with x"), .wait(0.5),
        .keys("j", nil), .wait(0.6),
        .keys("G", nil), .wait(0.4),
        .keys("dd", "delete the line"), .wait(0.6),
        .keys("u", "undo"), .wait(1.6),
        .hotkey, .hide, .wait(0.8),
    ]

    for step in script {
        switch step {
        case .wait(let s): emit(Int(s * fps))
        case .show:
            visible = true
            for i in 1...5 { alpha = CGFloat(i) / 5; scale = 0.97 + 0.03 * CGFloat(i) / 5; emit() }
        case .hide:
            visible = false
            for i in (0..<4).reversed() { alpha = CGFloat(i) / 4; scale = 0.985 + 0.015 * CGFloat(i) / 4; emit() }
        case .hotkey:
            pushKeys(["⌥", "N"], visible ? "hide" : "show the note", reset: true)
            emit(Int(0.35 * fps))
        case .type(let s):
            if s == "kj" { pushKeys(["k", "j"], "back to normal mode", reset: true) }
            for ch in s {
                h.key(String(ch))
                lastTypeTime = Double(frame) / fps
                if s == "kj" { emit(2); continue }
                // human-ish rhythm: 2–4 frames per key, longer after spaces and newlines
                var n = Int.random(in: 1...3, using: &rng)
                if ch == " " { n += 1 }
                if ch == "\n" { n += 6 }
                emit(n)
            }
        case .keys(let ks, let cap):
            let display = ks.map { $0 == " " ? "space" : String($0) }
            pushKeys(display, cap, reset: true)
            for ch in ks {
                h.key(String(ch))
                emit(5)
            }
        }
    }
    print("frames: \(frame)")
}

@MainActor
func runStills(_ out: String) {
    let note = """
    # Thursday

    - [x] call the electrician before noon
    - [ ] ship **v1.0.1** to the tap
    - [ ] reply to Maya about `config.toml`
    - [ ] read [the vim chapter](https://vimhelp.org) again

    > write it down before it's gone

    ```
    brew upgrade --cask scratchnote
    ```
    """
    let h = Harness()
    // Still 1: insert mode, cursor on the second task (its markers raw, the rest rendered)
    let s = note as NSString
    let r1 = s.range(of: "v1.0.1")
    h.setText(note, cursor: r1.location + 6)
    save(h.panelImage(caretOn: true), "\(out)/still-insert.png")
    // Still 2: normal mode block cursor on the link line
    h.tv.vim.enterNormalMode()
    let r2 = s.range(of: "vim chapter")
    h.tv.vim.handle("0")
    h.tv.setSelectedRange(NSRange(location: r2.location, length: 1))
    h.tv.vim.syncAfterMouse()
    h.restyle()
    save(h.panelImage(caretOn: true), "\(out)/still-normal.png")
    // Still 3: visual line selection over two tasks
    let r3 = s.range(of: "- [ ] ship")
    h.tv.setSelectedRange(NSRange(location: r3.location, length: 1))
    h.tv.vim.syncAfterMouse()
    h.tv.vim.handle("V"); h.tv.vim.handle("j")
    h.restyle()
    save(h.panelImage(caretOn: true), "\(out)/still-visual.png")
    // Still 4: everything rendered (cursor on the empty line before the quote)
    h.tv.vim.handle(VimEngine.esc)
    h.tv.vim.enterInsertMode()
    let blank = s.range(of: "\n\n> ").location + 1
    h.tv.setSelectedRange(NSRange(location: blank, length: 0))
    h.restyle()
    save(h.panelImage(caretOn: false), "\(out)/still-rendered.png")
    // Still 5: empty note
    h.setText("", cursor: 0)
    save(h.panelImage(caretOn: true), "\(out)/still-empty.png")
}

MainActor.assumeIsolated {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let args = CommandLine.arguments
    let out = args[1]
    try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
    if args[2] == "video" { runVideo(out) } else { runStills(out) }
}
