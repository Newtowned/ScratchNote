import AppKit
import Carbon.HIToolbox

/// Settings read from ~/.config/scratchnote/config.toml (simple `key = value` lines, `#` comments).
struct Config: Equatable {
    var hotkey = "option+n"
    var vim = true
    var startMode = "insert"
    var insertEscape = ""
    var insertEscapeTimeout = 300
    var fontSize: Double = 14
    var font = ""
    var accent = "system"
    var width: Double = 640
    var height: Double = 400
    var lineSpacing: Double = 1.3
    var markdown = true
    var closeOnClickOutside = true
    var notePath = "~/Library/Application Support/ScratchNote/note.md"   // legacy: its folder is the notes folder
    var notesDir = ""

    static let url: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/scratchnote/config.toml")

    static let defaultText = """
    # ScratchNote configuration
    # Re-read every time the note opens. Delete this file to restore the defaults.

    # Global hotkey: modifiers (cmd, option, ctrl, shift) + key. Example: "cmd+shift+space"
    hotkey = "option+n"

    # --- Vim ---
    vim = true                    # false = plain text editor
    start_mode = "insert"         # mode when the note opens: "insert" or "normal"
    insert_escape = "kj"          # typed in insert mode, goes back to normal ("" = Escape only)
    insert_escape_timeout = 300   # max delay between the keys of insert_escape (ms)

    # --- Appearance ---
    font = ""                     # empty = SF Mono, otherwise the name of an installed font
    font_size = 14
    line_spacing = 1.3
    accent = "system"             # "system" or a hex color, e.g. "#7AA2F7"
    width = 640
    height = 400

    # --- Markdown ---
    markdown = true               # live rendering (the cursor line stays raw)

    # --- Behavior ---
    close_on_click_outside = true

    # --- Notes ---
    # Every .md file in this folder is a note. ⌘N or :new starts one, ⌘L or :list shows them all.
    notes_dir = "~/Library/Application Support/ScratchNote"

    """

    /// Loads the config, writing the default file first if none exists. Returns problems found, if any.
    static func load() -> (Config, [String]) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? defaultText.write(to: url, atomically: true, encoding: .utf8)
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return (Config(), []) }
        return parse(text)
    }

    static func modificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    static func parse(_ text: String) -> (Config, [String]) {
        var c = Config()
        var problems: [String] = []
        for (i, raw) in text.components(separatedBy: .newlines).enumerated() {
            let line = stripComment(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard let eq = line.firstIndex(of: "=") else {
                problems.append("line \(i + 1): missing \"=\"")
                continue
            }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            let bool = ["true": true, "false": false][value.lowercased()]
            let num = Double(value)
            func bad() { problems.append("line \(i + 1): invalid value for \(key)") }

            switch key {
            case "hotkey": if parseHotkey(value) != nil { c.hotkey = value } else { bad() }
            case "vim": if let bool { c.vim = bool } else { bad() }
            case "start_mode": if ["insert", "normal"].contains(value) { c.startMode = value } else { bad() }
            case "insert_escape": c.insertEscape = value
            case "insert_escape_timeout": if let num, num > 0 { c.insertEscapeTimeout = Int(num) } else { bad() }
            case "font": c.font = value
            case "font_size": if let num, num >= 8, num <= 48 { c.fontSize = num } else { bad() }
            case "line_spacing": if let num, num >= 0.8, num <= 3 { c.lineSpacing = num } else { bad() }
            case "accent": if value == "system" || color(hex: value) != nil { c.accent = value } else { bad() }
            case "width": if let num, num >= 240 { c.width = num } else { bad() }
            case "height": if let num, num >= 120 { c.height = num } else { bad() }
            case "markdown": if let bool { c.markdown = bool } else { bad() }
            case "close_on_click_outside": if let bool { c.closeOnClickOutside = bool } else { bad() }
            case "note_path": if !value.isEmpty { c.notePath = value } else { bad() }
            case "notes_dir": if !value.isEmpty { c.notesDir = value } else { bad() }
            default: problems.append("line \(i + 1): unknown key \"\(key)\"")
            }
        }
        return (c, problems)
    }

    private static func stripComment(_ line: String) -> String {
        var inQuote = false
        for (idx, ch) in zip(line.indices, line) {
            if ch == "\"" { inQuote.toggle() }
            if ch == "#" && !inQuote { return String(line[..<idx]) }
        }
        return line
    }

    // MARK: Derived values

    var noteURL: URL {
        URL(fileURLWithPath: (notePath as NSString).expandingTildeInPath)
    }

    /// Folder holding the notes: notes_dir, or the folder of the legacy note_path.
    var notesURL: URL {
        if !notesDir.isEmpty {
            return URL(fileURLWithPath: (notesDir as NSString).expandingTildeInPath, isDirectory: true)
        }
        return noteURL.deletingLastPathComponent()
    }

    var accentColor: NSColor {
        Config.color(hex: accent) ?? .controlAccentColor
    }

    var nsFont: NSFont {
        if !font.isEmpty, let f = NSFont(name: font, size: fontSize) { return f }
        return .monospacedSystemFont(ofSize: fontSize, weight: .regular)
    }

    static func color(hex: String) -> NSColor? {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255,
                       green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    // MARK: Hotkey

    /// "option+n" → (virtual key code, Carbon modifier mask). The key is looked up in the current keyboard layout.
    static func parseHotkey(_ s: String) -> (keyCode: UInt32, modifiers: UInt32)? {
        let parts = s.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyName = parts.last, !keyName.isEmpty else { return nil }
        var mods: UInt32 = 0
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command", "⌘": mods |= UInt32(cmdKey)
            case "option", "opt", "alt", "⌥": mods |= UInt32(optionKey)
            case "ctrl", "control", "⌃": mods |= UInt32(controlKey)
            case "shift", "⇧": mods |= UInt32(shiftKey)
            default: return nil
            }
        }
        guard mods != 0, let code = keyCode(for: keyName) else { return nil }
        return (code, mods)
    }

    private static let namedKeys: [String: Int] = [
        "space": kVK_Space, "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab,
        "escape": kVK_Escape, "esc": kVK_Escape, "delete": kVK_Delete,
        "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6,
        "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9, "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
    ]

    private static func keyCode(for name: String) -> UInt32? {
        if let k = namedKeys[name] { return UInt32(k) }
        guard name.count == 1 else { return nil }
        // Find the key producing this character in the current layout (handles AZERTY etc.).
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> UInt32? in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var len = 0
                let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0,
                                            UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                            &dead, 4, &len, &chars)
                if status == noErr, len > 0, String(utf16CodeUnits: chars, count: len).lowercased() == name {
                    return UInt32(code)
                }
            }
            return nil
        }
    }
}
