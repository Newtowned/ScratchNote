import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// Borderless panel that takes keyboard focus without activating the app (Spotlight-style).
final class NotePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Reads and writes one note file.
final class NoteStore {
    let url: URL

    init(url: URL) {
        self.url = url
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    func load() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
    @discardableResult
    func save(_ text: String) -> Bool {
        // A new note gets its file with its first character, not before.
        if text.isEmpty && !FileManager.default.fileExists(atPath: url.path) { return true }
        return (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil
    }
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
    private var scrollView: NSScrollView!
    private var listView: NoteListView!
    private var modeLabel: NSTextField!
    private var problemLabel: NSTextField!
    private var messageLabel: NSTextField!
    private var messageWork: DispatchWorkItem?
    private var openItem: NSMenuItem!
    private var statusItem: NSStatusItem!
    private var hotKey: HotKey?
    private var saveWork: DispatchWorkItem?
    private var isHiding = false
    private var styler: MarkdownStyler!
    private var activeLines = NSRange(location: NSNotFound, length: 0)
    private static let currentNoteKey = "currentNote"

    func applicationDidFinishLaunching(_ notification: Notification) {
        let (loaded, problems) = Config.load()
        config = loaded
        configDate = Config.modificationDate()
        store = NoteStore(url: initialNoteURL())
        UserDefaults.standard.set(store.url.lastPathComponent, forKey: Self.currentNoteKey)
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

        // Notes folder
        if let previous, previous.notesURL.standardizedFileURL != config.notesURL.standardizedFileURL {
            openNote(initialNoteURL())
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
        listView.accent = accent
        listView.font = NSFont(descriptor: font.fontDescriptor, size: min(font.pointSize, 15)) ?? font
        listView.needsDisplay = true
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
        modeLabel.isHidden = !config.vim && listView.isHidden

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
        scrollView = scroll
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
        tv.onSaveRequest = { [weak self] in self?.saveAndConfirm() }
        tv.onNewRequest = { [weak self] in self?.newNote() }
        tv.onListRequest = { [weak self] in self?.showList() }
        tv.vim.onExCommand = { [weak self] in self?.runEx($0) }
        tv.vim.onCommandLineChange = { [weak self] in self?.commandLineChanged($0) }
        textView = tv
        tv.vim.onModeChange = { [weak self] mode in self?.modeChanged(mode) }
        tv.delegate = self

        scroll.documentView = tv
        bg.addSubview(scroll)

        let list = NoteListView(frame: scrollFrame.insetBy(dx: -NoteListView.bleed, dy: 0))
        list.autoresizingMask = [.width, .height]
        list.isHidden = true
        list.onOpen = { [weak self] in self?.openNote($0) }
        list.onClose = { [weak self] in self?.closeList() }
        list.onNew = { [weak self] in self?.newNote() }
        list.onHide = { [weak self] in self?.hide() }
        listView = list
        bg.addSubview(list)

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

        // Same spot as problemLabel: the `:` command line and short messages ("Saved").
        messageLabel = NSTextField(labelWithString: "")
        messageLabel.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.frame = NSRect(x: 28, y: 15, width: size.width - 28 - 160, height: 16)
        messageLabel.autoresizingMask = [.width, .maxYMargin]
        bg.addSubview(messageLabel)
    }

    private func modeChanged(_ mode: VimMode) {
        guard textView != nil, modeLabel != nil else { return }
        textView.applyModeStyle(mode)
        guard listView?.isHidden ?? true else { return }
        let color: NSColor = mode == .normal ? NSColor(white: 1, alpha: 0.35) : textView.accent
        setModeLabel(mode.rawValue.uppercased(), color: color)
    }

    private func setModeLabel(_ text: String, color: NSColor) {
        modeLabel.attributedStringValue = NSAttributedString(string: text, attributes: [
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
        textView.vim.cancelCommandLine()
        closeList()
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
        textView.vim.cancelCommandLine()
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

    @discardableResult
    private func saveNow() -> Bool {
        saveWork?.cancel()
        return store.save(textView.string)
    }

    // MARK: Explicit save (⌘S, :w) and the command line

    private func saveAndConfirm() {
        if saveNow() {
            showMessage("Saved", color: NSColor(white: 1, alpha: 0.5))
        } else {
            showMessage("Couldn’t save to \(store.url.path)", color: NSColor.systemOrange.withAlphaComponent(0.85), seconds: 4)
        }
    }

    private func runEx(_ command: ExCommand) {
        switch command {
        case .write: saveAndConfirm()
        case .quit: hide()
        case .writeQuit: if saveNow() { hide() } else { saveAndConfirm() }
        case .new: newNote()
        case .list: showList()
        case .unknown(let cmd):
            showMessage("Not a command: \(cmd)  (try :w, :q, :wq)", color: NSColor.systemOrange.withAlphaComponent(0.85), seconds: 3)
        }
    }

    private func commandLineChanged(_ line: String?) {
        messageWork?.cancel()
        if let line {
            setMessage(":" + line + "▏", color: NSColor(white: 1, alpha: 0.85))
        } else {
            setMessage("", color: .clear)
        }
    }

    /// Shows a short message bottom left, then restores the config problems (if any).
    private func showMessage(_ text: String, color: NSColor, seconds: Double = 1.6) {
        setMessage(text, color: color)
        messageWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.setMessage("", color: .clear) }
        messageWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func setMessage(_ text: String, color: NSColor) {
        messageLabel.stringValue = text
        messageLabel.textColor = color
        problemLabel.isHidden = !text.isEmpty
    }

    // MARK: Notes (⌘N, ⌘L, :new, :list)

    /// The note to open: the last one used, else the most recent one, else a first note.
    private func initialNoteURL() -> URL {
        let dir = config.notesURL
        if let name = UserDefaults.standard.string(forKey: Self.currentNoteKey) {
            let url = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        if let latest = NoteLibrary.list(in: dir).first { return latest.url }
        return config.notesDir.isEmpty ? config.noteURL : dir.appendingPathComponent("note.md")
    }

    private var noteIsEmpty: Bool { textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Saves the note being left. A note left empty leaves no file behind.
    private func leaveCurrentNote() {
        if noteIsEmpty {
            saveWork?.cancel()
            try? FileManager.default.removeItem(at: store.url)
        } else {
            saveNow()
        }
    }

    private func openNote(_ url: URL) {
        if url.standardizedFileURL != store.url.standardizedFileURL {
            leaveCurrentNote()
            store = NoteStore(url: url)
            textStorage.setAttributedString(NSAttributedString(string: store.load(), attributes: styler.baseAttributes))
            textView.undoManager?.removeAllActions()
            textView.setSelectedRange(NSRange(location: textStorage.length, length: 0))
            restyle()
            UserDefaults.standard.set(url.lastPathComponent, forKey: Self.currentNoteKey)
        }
        closeList()
        if config.vim && config.startMode == "normal" { textView.vim.enterNormalMode() } else { textView.vim.enterInsertMode() }
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    private func newNote() {
        // Already on a blank note that has no file yet: nothing to start.
        if !(noteIsEmpty && !FileManager.default.fileExists(atPath: store.url.path)) {
            let dir = config.notesURL
            let existing = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            openNote(dir.appendingPathComponent(NoteLibrary.newFileName(date: Date(), existing: existing)))
        } else {
            closeList()
        }
        textView.vim.enterInsertMode()
        showMessage("New note", color: NSColor(white: 1, alpha: 0.5))
    }

    private func showList() {
        if !panel.isVisible { show() }
        textView.vim.cancelCommandLine()
        saveNow()
        var notes = NoteLibrary.list(in: config.notesURL)
        // The open note, even before it has a file.
        if !notes.contains(where: { $0.url.standardizedFileURL == store.url.standardizedFileURL }) {
            notes.insert(NoteInfo(url: store.url, title: NoteLibrary.title(of: textView.string), modified: Date()), at: 0)
        }
        listView.show(notes, current: store.url)
        scrollView.isHidden = true
        listView.isHidden = false
        panel.makeFirstResponder(listView)
        modeLabel.isHidden = false
        setModeLabel("NOTES  \(notes.count)", color: textView.accent)
        messageWork?.cancel()
        setMessage("Enter opens, Esc goes back, ⌘N starts a new one", color: NSColor(white: 1, alpha: 0.35))
    }

    private func closeList() {
        guard listView != nil, !listView.isHidden else { return }
        listView.isHidden = true
        scrollView.isHidden = false
        panel.makeFirstResponder(textView)
        setMessage("", color: .clear)
        modeLabel.isHidden = !config.vim
        modeChanged(textView.vim.mode)
    }

    @objc private func menuNewNote() {
        show()
        newNote()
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

        let newItem = NSMenuItem(title: "New Note", action: #selector(menuNewNote), keyEquivalent: "")
        newItem.target = self
        menu.addItem(newItem)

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
