import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// Borderless panel that takes keyboard focus without activating the app (Spotlight-style).
final class NotePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Reads and writes the note file (path comes from the config).
final class NoteStore {
    let url: URL

    init(url: URL) {
        self.url = url
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    func load() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    func save(_ text: String) { try? text.write(to: url, atomically: true, encoding: .utf8) }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextViewDelegate {
    private var config = Config()
    private var configDate: Date?
    private var store: NoteStore!
    private var panel: NotePanel!
    private var textStorage: NSTextStorage!
    private var layoutManager: NSLayoutManager!
    private var textView: VimTextView!
    private var modeLabel: NSTextField!
    private var problemLabel: NSTextField!
    private var openItem: NSMenuItem!
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private var saveWork: DispatchWorkItem?
    private var isHiding = false
    private var styler: MarkdownStyler!
    private var activeLines = NSRange(location: NSNotFound, length: 0)

    func applicationDidFinishLaunching(_ notification: Notification) {
        let (loaded, problems) = Config.load()
        config = loaded
        configDate = Config.modificationDate()
        store = NoteStore(url: config.noteURL)
        buildPanel()
        buildStatusItem()
        applyConfig(problems: problems, previous: nil)
        textStorage.setAttributedString(NSAttributedString(string: store.load(), attributes: styler.baseAttributes))
        textView.setSelectedRange(NSRange(location: textStorage.length, length: 0))
        restyle()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.save(textView.string)
    }

    // MARK: Config

    /// Re-reads the config file if it changed since last time.
    private func reloadConfigIfNeeded() {
        let date = Config.modificationDate()
        guard date != configDate || date == nil else { return }
        configDate = date
        let previous = config
        let (loaded, problems) = Config.load()
        config = loaded
        configDate = Config.modificationDate()
        applyConfig(problems: problems, previous: previous)
    }

    private func applyConfig(problems: [String], previous: Config?) {
        // Hotkey
        var problems = problems
        if previous?.hotkey != config.hotkey || hotKey == nil {
            var fresh: HotKey?
            if let hk = Config.parseHotkey(config.hotkey) {
                fresh = HotKey(keyCode: hk.keyCode, modifiers: hk.modifiers) { [weak self] in self?.toggle() }
            }
            if let fresh {
                hotKey = fresh
                openItem.title = "Open Note (\(config.hotkey))"
            } else if hotKey != nil, let previous {
                problems.append("hotkey \"\(config.hotkey)\" unavailable, keeping \"\(previous.hotkey)\"")
                config.hotkey = previous.hotkey
            }
        }
        if hotKey == nil {
            problems.append("hotkey \"\(config.hotkey)\" unavailable")
            if previous == nil {
                let alert = NSAlert()
                alert.messageText = "The hotkey \"\(config.hotkey)\" is unavailable."
                alert.informativeText = "Change \"hotkey\" in \(Config.url.path)"
                alert.runModal()
            }
        }

        // Note file
        if let previous, previous.notePath != config.notePath {
            store.save(textView.string)
            store = NoteStore(url: config.noteURL)
            textStorage.setAttributedString(NSAttributedString(string: store.load(), attributes: styler.baseAttributes))
            textView.setSelectedRange(NSRange(location: textStorage.length, length: 0))
        }

        // Appearance
        let para = NSMutableParagraphStyle()
        para.lineHeightMultiple = CGFloat(config.lineSpacing)
        let font = config.nsFont
        let accent = config.accentColor
        styler = MarkdownStyler(font: font, paragraph: para)
        styler.accent = accent
        styler.enabled = config.markdown
        layoutManager.delegate = styler

        textView.accent = accent
        textView.insertionPointColor = accent
        textView.font = font
        textView.defaultParagraphStyle = para
        textView.typingAttributes = styler.baseAttributes
        textView.placeholderAttributedString = NSAttributedString(string: "Note…", attributes: [
            .font: font,
            .foregroundColor: NSColor(white: 1, alpha: 0.25),
            .paragraphStyle: para,
        ])

        // Vim
        let vim = textView.vim
        vim.isEnabled = config.vim
        vim.insertEscape = config.insertEscape
        vim.insertEscapeTimeout = TimeInterval(config.insertEscapeTimeout) / 1000
        if !config.vim { vim.enterInsertMode() }
        modeLabel.isHidden = !config.vim

        problemLabel.stringValue = problems.isEmpty ? "" : "config : " + problems.joined(separator: " · ")
        problemLabel.toolTip = problems.joined(separator: "\n")

        if previous != nil { restyle() }
        modeChanged(vim.mode)
    }

    // MARK: Panel

    private var panelSize: NSSize { NSSize(width: config.width, height: config.height) }

    private func buildPanel() {
        let size = panelSize
        panel = NotePanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.delegate = self

        let bg = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 18
        bg.layer?.cornerCurve = .continuous
        bg.layer?.masksToBounds = true
        bg.layer?.borderWidth = 1
        bg.layer?.borderColor = NSColor(white: 1, alpha: 0.08).cgColor
        bg.autoresizingMask = [.width, .height]
        panel.contentView = bg

        // Text view (TextKit 1 stack, plain text).
        let inset = NSEdgeInsets(top: 26, left: 28, bottom: 44, right: 28)
        let scrollFrame = NSRect(
            x: inset.left, y: inset.bottom,
            width: size.width - inset.left - inset.right,
            height: size.height - inset.top - inset.bottom
        )
        let scroll = NSScrollView(frame: scrollFrame)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.autoresizingMask = [.width, .height]

        textStorage = NSTextStorage()
        layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: scrollFrame.width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)

        let tv = VimTextView(frame: NSRect(origin: .zero, size: scrollFrame.size), textContainer: container)
        tv.minSize = NSSize(width: 0, height: scrollFrame.height)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.drawsBackground = false
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.textContainerInset = .zero
        tv.setupVim()
        tv.onHideRequest = { [weak self] in self?.hide() }
        textView = tv
        tv.vim.onModeChange = { [weak self] mode in self?.modeChanged(mode) }
        tv.delegate = self

        scroll.documentView = tv
        bg.addSubview(scroll)

        modeLabel = NSTextField(labelWithString: "")
        modeLabel.alignment = .right
        modeLabel.frame = NSRect(x: size.width - 28 - 120, y: 16, width: 120, height: 14)
        modeLabel.autoresizingMask = [.minXMargin, .maxYMargin]
        bg.addSubview(modeLabel)

        problemLabel = NSTextField(labelWithString: "")
        problemLabel.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        problemLabel.textColor = NSColor.systemOrange.withAlphaComponent(0.85)
        problemLabel.lineBreakMode = .byTruncatingTail
        problemLabel.frame = NSRect(x: 28, y: 16, width: size.width - 28 - 160, height: 14)
        problemLabel.autoresizingMask = [.width, .maxYMargin]
        bg.addSubview(problemLabel)
    }

    private func modeChanged(_ mode: VimMode) {
        guard textView != nil, modeLabel != nil else { return }
        textView.applyModeStyle(mode)
        let color: NSColor = mode == .normal ? NSColor(white: 1, alpha: 0.35) : textView.accent
        modeLabel.attributedStringValue = NSAttributedString(string: mode.rawValue.uppercased(), attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: color,
            .kern: 1.6,
        ])
    }

    private func positionPanel() {
        let size = panelSize
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let vf = screen?.visibleFrame else { return }
        let origin = NSPoint(x: vf.midX - size.width / 2, y: vf.minY + vf.height * 0.6 - size.height / 2)
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
    }

    func toggle() {
        if panel.isVisible && !isHiding { hide() } else { show() }
    }

    private func show() {
        isHiding = false
        reloadConfigIfNeeded()
        positionPanel()
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(textView)
        if config.vim && config.startMode == "normal" {
            textView.vim.enterNormalMode()
        } else {
            textView.vim.enterInsertMode()
        }
        textView.scrollRangeToVisible(textView.selectedRange())
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    private func hide() {
        guard panel.isVisible, !isHiding else { return }
        isHiding = true
        saveNow()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.isHiding else { return }
            self.panel.orderOut(nil)
            self.isHiding = false
        })
    }

    // Click outside closes the note, like Spotlight (configurable).
    func windowDidResignKey(_ notification: Notification) {
        if config.closeOnClickOutside { hide() }
    }

    // MARK: Markdown + saving

    /// Re-renders Markdown. The lines holding the cursor/selection keep their raw syntax.
    private func restyle() {
        guard textView != nil, styler != nil else { return }
        activeLines = textStorage.mutableString.lineRange(for: textView.selectedRange())
        styler.restyle(textStorage, active: textView.selectedRange())
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard textView != nil, styler != nil else { return }
        let lines = textStorage.mutableString.lineRange(for: textView.selectedRange())
        if lines != activeLines { restyle() }
    }

    // New text is always typed with plain attributes; styling comes from restyle().
    func textView(
        _ textView: NSTextView,
        shouldChangeTypingAttributes oldTypingAttributes: [String: Any] = [:],
        toAttributes newTypingAttributes: [NSAttributedString.Key: Any] = [:]
    ) -> [NSAttributedString.Key: Any] {
        styler?.baseAttributes ?? newTypingAttributes
    }

    func textDidChange(_ notification: Notification) {
        guard textView != nil, styler != nil else { return }
        restyle()
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func saveNow() {
        saveWork?.cancel()
        store.save(textView.string)
    }

    // MARK: Menu bar

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "ScratchNote")
        image?.isTemplate = true
        statusItem.button?.image = image

        let menu = NSMenu()
        openItem = NSMenuItem(title: "Open Note", action: #selector(menuToggle), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        let reveal = NSMenuItem(title: "Show Note in Finder", action: #selector(revealFile), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)

        let config = NSMenuItem(title: "Edit Config…", action: #selector(openConfig), keyEquivalent: ",")
        config.target = self
        menu.addItem(config)

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin(_:)), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit ScratchNote", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        statusItem.menu = menu
    }

    @objc private func menuToggle() { show() }

    @objc private func revealFile() {
        saveNow()
        NSWorkspace.shared.activateFileViewerSelecting([store.url])
    }

    @objc private func openConfig() {
        _ = Config.load()  // creates the default file if missing
        let url = Config.url
        if NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
        } else {
            let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
            NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    @objc private func toggleLogin(_ item: NSMenuItem) {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            NSSound.beep()
        }
        item.state = service.status == .enabled ? .on : .off
    }
}
