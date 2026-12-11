import Foundation

/// The text surface the vim engine drives. Implemented by the NSTextView (app) and a mock (tests).
@MainActor
protocol VimBuffer: AnyObject {
    var vimText: NSString { get }
    var vimSelection: NSRange { get set }
    func vimReplace(_ range: NSRange, with text: String)
    func vimUndo()
    func vimRedo()
    func vimBreakUndo()
}

enum VimMode: String {
    case insert = "insert"
    case normal = "normal"
    case visual = "visual"
    case visualLine = "v-line"

    var isVisual: Bool { self == .visual || self == .visualLine }
}

/// A command typed on the `:` command line.
enum ExCommand: Equatable {
    case write          // :w
    case quit           // :q
    case writeQuit      // :wq, :x
    case new            // :new, :enew
    case list           // :list, :ls
    case unknown(String)
}

@MainActor
final class VimEngine {
    weak var buffer: VimBuffer?
    var onModeChange: ((VimMode) -> Void)?
    var clipboardWrite: ((String) -> Void)?
    var clipboardRead: (() -> String?)?
    /// Called when a `:` command is entered with Return.
    var onExCommand: ((ExCommand) -> Void)?
    /// Called when the command line opens, changes or closes (nil = closed).
    var onCommandLineChange: ((String?) -> Void)?

    /// Text typed after `:` while the command line is open, nil otherwise.
    private(set) var commandLine: String? {
        didSet { if oldValue != commandLine { onCommandLineChange?(commandLine) } }
    }

    /// When false the engine ignores every key (plain text editor).
    var isEnabled = true
    /// Typed in insert mode, leaves insert mode (e.g. "kj"). Empty = only Escape.
    var insertEscape = ""
    /// Max delay between the keys of `insertEscape`, in seconds.
    var insertEscapeTimeout: TimeInterval = 0.3
    var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    private var recentKeys: [(key: String, time: TimeInterval)] = []

    private(set) var mode: VimMode = .insert {
        didSet { if oldValue != mode { onModeChange?(mode) } }
    }

    private enum Motion {
        case left, right, up, down
        case wordForward(big: Bool), wordBackward(big: Bool), wordEnd(big: Bool)
        case lineStart, firstNonBlank, lineEnd
        case firstLine, lastLine
        case find(kind: String, char: String)
        case paragraphForward, paragraphBackward
    }

    private struct Target {
        var pos: Int
        var linewise = false
        var inclusive = false
    }

    static let esc = "\u{1b}"
    private let NL: unichar = 10

    private var register = ""
    private var registerLinewise = false
    private var lastClipboardWrite: String?

    private var countStr = ""
    private var op: String?
    private var opCount = 1
    private var opHasCount = false
    private var pendingArg: String?
    private var desiredCol: Int?
    private var lastFind: (kind: String, char: String)?
    private var anchor = 0
    private var vcursor = 0

    init(buffer: VimBuffer? = nil) { self.buffer = buffer }

    // MARK: - Public API

    /// Returns true when the key was consumed by vim; false lets the text view handle it (insert mode typing).
    func handle(_ key: String, ctrl: Bool = false) -> Bool {
        guard isEnabled, buffer != nil, !key.isEmpty else { return false }
        if commandLine != nil { commandLineKey(key, ctrl: ctrl); return true }
        if mode == .insert {
            if key == Self.esc || (ctrl && key == "[") { recentKeys = []; exitInsert(); return true }
            if ctrl { recentKeys = []; return false }
            return insertEscapeTyped(key)
        }
        b.vimBreakUndo()
        if ctrl {
            switch key {
            case "[", "c": escape()
            case "r":
                if mode == .normal {
                    let c = takeCount().count
                    for _ in 0..<c { b.vimRedo() }
                    setCursor(b.vimSelection.location)
                }
            default: break
            }
            return true
        }
        let k = Self.keyMap[key] ?? key
        if let u = k.unicodeScalars.first, (0xF700...0xF8FF).contains(u.value) { return false }
        process(k)
        return true
    }

    /// Insert mode: the escape sequence's first keys are typed normally; when its last key arrives
    /// in time, they are erased and insert mode ends. Returns true when the key was consumed.
    private func insertEscapeTyped(_ key: String) -> Bool {
        let seq = insertEscape.map(String.init)
        guard !seq.isEmpty, key.count == 1 else { recentKeys = []; return false }
        let now = clock()
        recentKeys.append((key, now))
        if recentKeys.count > seq.count { recentKeys.removeFirst(recentKeys.count - seq.count) }
        guard recentKeys.count == seq.count, recentKeys.map(\.key) == seq else { return false }
        for i in 1..<max(recentKeys.count, 1) where recentKeys[i].time - recentKeys[i - 1].time > insertEscapeTimeout {
            return false
        }
        let typed = seq.dropLast().joined() as NSString
        let sel = b.vimSelection
        guard sel.length == 0, sel.location >= typed.length,
              s.substring(with: NSRange(location: sel.location - typed.length, length: typed.length)) == typed as String
        else { return false }
        recentKeys = []
        if typed.length > 0 { b.vimReplace(NSRange(location: sel.location - typed.length, length: typed.length), with: "") }
        exitInsert()
        return true
    }

    func enterInsertMode() {
        guard mode != .insert, buffer != nil else { return }
        resetPending()
        let p = cursor
        mode = .insert
        b.vimSelection = NSRange(location: p, length: 0)
    }

    /// Switch to normal mode keeping the cursor where it is.
    func enterNormalMode() {
        guard buffer != nil else { return }
        let p = cursor
        resetPending()
        mode = .normal
        setCursor(p)
    }

    /// Call after the mouse changed the selection.
    func syncAfterMouse() {
        commandLine = nil
        guard buffer != nil, mode != .insert else { return }
        resetPending()
        let sel = b.vimSelection
        if sel.length > 1 {
            anchor = sel.location
            vcursor = prevPos(NSMaxRange(sel))
            mode = .visual
            updateVisual()
        } else {
            mode = .normal
            setCursor(sel.location)
        }
    }

    // MARK: - Text helpers

    private var b: VimBuffer { buffer! }
    private var s: NSString { b.vimText }
    private var n: Int { s.length }
    private func ch(_ i: Int) -> unichar { s.character(at: i) }
    private func isBlank(_ c: unichar) -> Bool { c == 32 || c == 9 }

    private func cls(_ i: Int, _ big: Bool) -> Int {
        let c = ch(i)
        if c == 32 || c == 9 || c == 10 || c == 13 { return 0 }
        if big { return 1 }
        if c == 95 || (c >= 0xD800 && c <= 0xDFFF) { return 1 }
        if let u = UnicodeScalar(c), CharacterSet.alphanumerics.contains(u) { return 1 }
        return 2
    }

    private func lineStart(_ i: Int) -> Int {
        var j = min(max(i, 0), n)
        while j > 0 && ch(j - 1) != NL { j -= 1 }
        return j
    }

    private func lineEnd(_ i: Int) -> Int {
        var j = min(max(i, 0), n)
        while j < n && ch(j) != NL { j += 1 }
        return j
    }

    private func firstNonBlank(_ ls: Int) -> Int {
        var j = ls
        while j < n && isBlank(ch(j)) { j += 1 }
        return j
    }

    private func lineStartOf(index: Int) -> Int {
        var ls = 0
        var k = 0
        while k < index {
            let le = lineEnd(ls)
            if le >= n { break }
            ls = le + 1
            k += 1
        }
        return ls
    }

    private func nextPos(_ i: Int) -> Int {
        i < n ? NSMaxRange(s.rangeOfComposedCharacterSequence(at: i)) : n
    }

    private func prevPos(_ i: Int) -> Int {
        i > 0 ? s.rangeOfComposedCharacterSequence(at: i - 1).location : 0
    }

    private func isEmptyLine(at j: Int) -> Bool {
        if j == n { return n > 0 && ch(n - 1) == NL }
        return ch(j) == NL && (j == 0 || ch(j - 1) == NL)
    }

    /// Normal-mode cursor position: on a character, never past the end of the line.
    private func clampN(_ i: Int) -> Int {
        if n == 0 { return 0 }
        let p = min(max(i, 0), n)
        let ls = lineStart(p), le = lineEnd(p)
        if le > ls { return s.rangeOfComposedCharacterSequence(at: min(p, le - 1)).location }
        return ls
    }

    private var cursor: Int { mode.isVisual ? vcursor : b.vimSelection.location }

    private func setCursor(_ i: Int) {
        let p = clampN(i)
        let len = (p < n && ch(p) != NL) ? s.rangeOfComposedCharacterSequence(at: p).length : 0
        b.vimSelection = NSRange(location: p, length: len)
    }

    private func updateVisual() {
        let lo = min(anchor, vcursor), hi = max(anchor, vcursor)
        if mode == .visual {
            let end = hi < n ? nextPos(hi) : n
            b.vimSelection = NSRange(location: lo, length: end - lo)
        } else {
            let ls = lineStart(lo), le = lineEnd(hi)
            b.vimSelection = NSRange(location: ls, length: min(le + 1, n) - ls)
        }
    }

    // MARK: - State

    private func takeCount() -> (count: Int, has: Bool) {
        let has = !countStr.isEmpty
        let v = Int(countStr) ?? 1
        countStr = ""
        return (max(1, min(v, 10_000)), has)
    }

    private func resetPending() {
        countStr = ""
        op = nil
        opCount = 1
        opHasCount = false
        pendingArg = nil
    }

    private func enterInsert(at p: Int) {
        resetPending()
        b.vimBreakUndo()
        mode = .insert
        b.vimSelection = NSRange(location: min(max(p, 0), n), length: 0)
    }

    private func exitInsert() {
        b.vimBreakUndo()
        let p = b.vimSelection.location
        mode = .normal
        setCursor(p > lineStart(p) ? prevPos(p) : p)
    }

    private func escape() {
        let wasVisual = mode.isVisual
        let p = cursor
        resetPending()
        if wasVisual { mode = .normal }
        setCursor(p)
    }

    private func setRegister(_ text: String, linewise: Bool) {
        register = text
        registerLinewise = linewise
        let clip = linewise ? text + "\n" : text
        lastClipboardWrite = clip
        clipboardWrite?(clip)
    }

    // MARK: - Command line

    /// Closes the `:` command line without running it.
    func cancelCommandLine() { commandLine = nil }

    private func commandLineKey(_ key: String, ctrl: Bool) {
        guard let line = commandLine else { return }
        if key == Self.esc || (ctrl && (key == "[" || key == "c")) { commandLine = nil; return }
        if ctrl { return }
        switch key {
        case "\r", "\n":
            commandLine = nil
            runEx(line)
        case "\u{7f}", "\u{8}":
            if line.isEmpty { commandLine = nil } else { commandLine = String(line.dropLast()) }
        default:
            if let u = key.unicodeScalars.first, (0xF700...0xF8FF).contains(u.value) { return }
            commandLine = line + key
        }
    }

    private func runEx(_ line: String) {
        let cmd = line.trimmingCharacters(in: .whitespaces)
        switch cmd {
        case "": return
        case "w", "w!", "write", "up", "update": onExCommand?(.write)
        case "q", "q!", "quit", "clo", "close", "hid", "hide": onExCommand?(.quit)
        case "wq", "wq!", "x", "x!", "xit", "exi", "exit": onExCommand?(.writeQuit)
        case "new", "enew", "ene", "vnew", "tabnew": onExCommand?(.new)
        case "list", "li", "ls", "buffers", "files", "notes": onExCommand?(.list)
        default: onExCommand?(.unknown(cmd))
        }
    }

    // MARK: - Dispatch

    private static let keyMap: [String: String] = [
        "\u{F700}": "k", "\u{F701}": "j", "\u{F702}": "h", "\u{F703}": "l",
        "\u{7f}": "h", " ": "l", "\r": "j",
    ]

    private func motion(for k: String) -> Motion? {
        switch k {
        case "h": return .left
        case "l": return .right
        case "j": return .down
        case "k": return .up
        case "w": return .wordForward(big: false)
        case "W": return .wordForward(big: true)
        case "b": return .wordBackward(big: false)
        case "B": return .wordBackward(big: true)
        case "e": return .wordEnd(big: false)
        case "E": return .wordEnd(big: true)
        case "0": return .lineStart
        case "^": return .firstNonBlank
        case "$": return .lineEnd
        case "G": return .lastLine
        case "}": return .paragraphForward
        case "{": return .paragraphBackward
        case ";":
            guard let f = lastFind else { return nil }
            return .find(kind: f.kind, char: f.char)
        case ",":
            guard let f = lastFind else { return nil }
            let rev = ["f": "F", "F": "f", "t": "T", "T": "t"][f.kind] ?? f.kind
            return .find(kind: rev, char: f.char)
        default: return nil
        }
    }

    private func process(_ k: String) {
        if let p = pendingArg {
            pendingArg = nil
            handleArg(p, k)
            return
        }
        if k == Self.esc { escape(); return }
        if k.count == 1, let d = k.first, d.isASCII, d.isNumber, d != "0" || !countStr.isEmpty {
            countStr.append(d)
            return
        }
        if let m = motion(for: k) { doMotion(m); return }
        if k == ":" && op == nil && mode == .normal {
            resetPending()
            commandLine = ""
            return
        }
        switch k {
        case "f", "F", "t", "T", "g":
            pendingArg = k
            return
        case "r" where op == nil && mode == .normal:
            pendingArg = k
            return
        case "i" where op != nil || mode.isVisual, "a" where op != nil || mode.isVisual:
            pendingArg = k
            return
        default: break
        }
        if let o = op {
            if o == k { linewiseOp() } else { resetPending() }
            return
        }
        if mode.isVisual { visualCommand(k) } else { normalCommand(k) }
    }

    private func handleArg(_ p: String, _ k: String) {
        if k == Self.esc { resetPending(); return }
        switch p {
        case "r": replaceChar(with: k)
        case "f", "F", "t", "T":
            lastFind = (p, k)
            doMotion(.find(kind: p, char: k))
        case "g":
            if k == "g" { doMotion(.firstLine) } else { resetPending() }
        case "i", "a": textObject(inner: p == "i", k)
        default: resetPending()
        }
    }

    // MARK: - Motions

    private func doMotion(_ m: Motion) {
        let (c1, h1) = takeCount()
        let count = c1 * (op != nil ? opCount : 1)
        let hasCount = h1 || (op != nil && opHasCount)
        let p = cursor
        var vertical = false
        switch m {
        case .up, .down: vertical = true
        default: break
        }
        if vertical && desiredCol == nil { desiredCol = p - lineStart(p) }

        // `cw` on a word behaves like `ce`.
        if op == "c", case .wordForward(let big) = m, p < n, cls(p, big) != 0 {
            var e = p
            let c0 = cls(p, big)
            while e + 1 < n && cls(e + 1, big) == c0 { e += 1 }
            if count > 1, let t = compute(.wordEnd(big: big), from: e, count: count - 1, hasCount: false, forOp: true) {
                e = t.pos
            }
            op = nil
            applyOp("c", from: p, target: Target(pos: e, inclusive: true))
            return
        }

        guard let t = compute(m, from: p, count: count, hasCount: hasCount, forOp: op != nil) else {
            resetPending()
            return
        }
        if let o = op {
            op = nil
            desiredCol = nil
            applyOp(o, from: p, target: t)
            return
        }
        if mode.isVisual {
            vcursor = clampN(t.pos)
            updateVisual()
        } else {
            setCursor(t.pos)
        }
        if !vertical { desiredCol = nil }
        if case .lineEnd = m { desiredCol = Int.max }
    }

    private func compute(_ m: Motion, from p: Int, count c: Int, hasCount: Bool, forOp: Bool) -> Target? {
        switch m {
        case .left:
            let ls = lineStart(p)
            var q = p
            for _ in 0..<c where q > ls { q = prevPos(q) }
            return Target(pos: q)

        case .right:
            let ls = lineStart(p), le = lineEnd(p)
            let limit = forOp ? le : max(ls, le - 1)
            var q = p
            for _ in 0..<c where q < limit { q = nextPos(q) }
            return Target(pos: min(q, max(limit, p)))

        case .up, .down:
            let down: Bool
            if case .down = m { down = true } else { down = false }
            var ls = lineStart(p)
            var moved = false
            for _ in 0..<c {
                if down {
                    let le = lineEnd(ls)
                    if le >= n { break }
                    ls = le + 1
                } else {
                    if ls == 0 { break }
                    ls = lineStart(ls - 1)
                }
                moved = true
            }
            guard moved else { return nil }
            let le = lineEnd(ls)
            let col = min(desiredCol ?? (p - lineStart(p)), max(0, le - ls - 1))
            return Target(pos: ls + col, linewise: true)

        case .wordForward(let big):
            var q = p
            for _ in 0..<c { q = nextWordStart(q, big) }
            // A word motion that lands at the start of a following line stops at the end of the previous one.
            if forOp && q > p && q > 0 && ch(q - 1) == NL && q - 1 >= p { q -= 1 }
            return Target(pos: q)

        case .wordBackward(let big):
            var j = p
            for _ in 0..<c {
                if j == 0 { break }
                j -= 1
                while j > 0 && cls(j, big) == 0 {
                    if ch(j) == NL && ch(j - 1) == NL { break }
                    j -= 1
                }
                let c0 = cls(j, big)
                if c0 != 0 { while j > 0 && cls(j - 1, big) == c0 { j -= 1 } }
            }
            return Target(pos: j)

        case .wordEnd(let big):
            var j = p
            for _ in 0..<c {
                if j >= n - 1 { break }
                j += 1
                while j < n - 1 && cls(j, big) == 0 { j += 1 }
                let c0 = cls(j, big)
                if c0 != 0 { while j + 1 < n && cls(j + 1, big) == c0 { j += 1 } }
            }
            return Target(pos: j, inclusive: true)

        case .lineStart:
            return Target(pos: lineStart(p))

        case .firstNonBlank:
            return Target(pos: firstNonBlank(lineStart(p)))

        case .lineEnd:
            var ls = lineStart(p)
            for _ in 1..<max(c, 1) {
                let le = lineEnd(ls)
                if le >= n { break }
                ls = le + 1
            }
            let le = lineEnd(ls)
            return forOp ? Target(pos: le) : Target(pos: max(ls, le - 1))

        case .firstLine:
            return Target(pos: firstNonBlank(lineStartOf(index: hasCount ? c - 1 : 0)), linewise: true)

        case .lastLine:
            let ls = hasCount ? lineStartOf(index: c - 1) : lineStart(n)
            return Target(pos: firstNonBlank(ls), linewise: true)

        case .find(let kind, let char):
            let cs = char as NSString
            guard cs.length > 0 else { return nil }
            let t = cs.character(at: 0)
            let ls = lineStart(p), le = lineEnd(p)
            var hits = 0
            if kind == "f" || kind == "t" {
                var q = p + 1
                while q < le {
                    if ch(q) == t {
                        hits += 1
                        if hits == c { return Target(pos: kind == "f" ? q : q - 1, inclusive: true) }
                    }
                    q += 1
                }
            } else {
                var q = p - 1
                while q >= ls {
                    if ch(q) == t {
                        hits += 1
                        if hits == c { return Target(pos: kind == "F" ? q : q + 1) }
                    }
                    q -= 1
                }
            }
            return nil

        case .paragraphForward:
            var j = p
            for _ in 0..<c {
                while j < n && isEmptyLine(at: j) { j += 1 }
                while j < n && !isEmptyLine(at: j) { j += 1 }
            }
            return Target(pos: j)

        case .paragraphBackward:
            var j = p
            for _ in 0..<c {
                while j > 0 && isEmptyLine(at: j) { j -= 1 }
                while j > 0 && !isEmptyLine(at: j) { j -= 1 }
            }
            return Target(pos: j)
        }
    }

    private func nextWordStart(_ q: Int, _ big: Bool) -> Int {
        if q >= n { return n }
        var j = q
        let c0 = cls(j, big)
        if c0 != 0 { while j < n && cls(j, big) == c0 { j += 1 } }
        while j < n && cls(j, big) == 0 {
            if ch(j) == NL && j + 1 < n && ch(j + 1) == NL { return j + 1 }
            j += 1
        }
        return j
    }

    // MARK: - Operators

    private func applyOp(_ o: String, from p: Int, target t: Target) {
        let lo = min(p, t.pos)
        var hi = max(p, t.pos)
        if t.linewise { opLines(o, lo, hi); return }
        if t.inclusive { hi = hi < n ? nextPos(hi) : n }
        opRange(o, NSRange(location: lo, length: hi - lo))
    }

    private func linewiseOp() {
        let total = takeCount().count * opCount
        let p = cursor
        var e = p
        if total > 1 {
            desiredCol = nil
            if let t = compute(.down, from: p, count: total - 1, hasCount: false, forOp: true) { e = t.pos }
        }
        let o = op ?? "d"
        op = nil
        opLines(o, p, e)
    }

    private func toggled(_ text: String) -> String {
        text.map { $0.isUppercase ? $0.lowercased() : $0.uppercased() }.joined()
    }

    private func caseChanged(_ o: String, _ text: String) -> String {
        switch o {
        case "u": return text.lowercased()
        case "U": return text.uppercased()
        default: return toggled(text)
        }
    }

    private func opRange(_ o: String, _ r: NSRange) {
        let text = s.substring(with: r)
        switch o {
        case "y":
            setRegister(text, linewise: false)
            setCursor(r.location)
        case "d":
            setRegister(text, linewise: false)
            b.vimReplace(r, with: "")
            setCursor(r.location)
        case "c":
            setRegister(text, linewise: false)
            b.vimReplace(r, with: "")
            enterInsert(at: r.location)
        case "~", "u", "U":
            b.vimReplace(r, with: caseChanged(o, text))
            setCursor(r.location)
        default:
            break
        }
    }

    private func opLines(_ o: String, _ a: Int, _ z: Int) {
        let ls = lineStart(a), le = lineEnd(z)
        let content = s.substring(with: NSRange(location: ls, length: le - ls))
        switch o {
        case "y":
            setRegister(content, linewise: true)
            setCursor(min(a, z))
        case "d":
            setRegister(content, linewise: true)
            let r: NSRange
            if le < n {
                r = NSRange(location: ls, length: le + 1 - ls)
            } else if ls > 0 {
                r = NSRange(location: ls - 1, length: le - ls + 1)
            } else {
                r = NSRange(location: ls, length: le - ls)
            }
            b.vimReplace(r, with: "")
            setCursor(firstNonBlank(lineStart(min(r.location, n))))
        case "c":
            setRegister(content, linewise: true)
            let indentEnd = firstNonBlank(ls)
            let indent = s.substring(with: NSRange(location: ls, length: min(indentEnd, le) - ls))
            b.vimReplace(NSRange(location: ls, length: le - ls), with: indent)
            enterInsert(at: ls + (indent as NSString).length)
        case "~", "u", "U":
            b.vimReplace(NSRange(location: ls, length: le - ls), with: caseChanged(o, content))
            setCursor(ls)
        default:
            break
        }
    }

    // MARK: - Text objects

    private func textObject(inner: Bool, _ k: String) {
        _ = takeCount()
        guard let r = textObjectRange(inner: inner, k, at: cursor) else { resetPending(); return }
        if let o = op {
            op = nil
            opRange(o, r)
        } else if mode.isVisual {
            if r.length == 0 { return }
            if mode == .visualLine { mode = .visual }
            anchor = r.location
            vcursor = prevPos(NSMaxRange(r))
            updateVisual()
        }
    }

    private func textObjectRange(inner: Bool, _ k: String, at p: Int) -> NSRange? {
        guard n > 0, p < n else { return nil }
        switch k {
        case "w", "W":
            let big = k == "W"
            let ls = lineStart(p), le = lineEnd(p)
            guard le > ls else { return nil }
            let c0 = cls(p, big)
            var lo = p, hi = nextPos(p)
            while lo > ls && cls(lo - 1, big) == c0 { lo -= 1 }
            while hi < le && cls(hi, big) == c0 { hi += 1 }
            if !inner {
                var h2 = hi
                while h2 < le && isBlank(ch(h2)) { h2 += 1 }
                if h2 > hi {
                    hi = h2
                } else {
                    while lo > ls && isBlank(ch(lo - 1)) { lo -= 1 }
                }
            }
            return NSRange(location: lo, length: hi - lo)

        case "\"", "'", "`":
            let q = (k as NSString).character(at: 0)
            let ls = lineStart(p), le = lineEnd(p)
            var quotes: [Int] = []
            var j = ls
            while j < le {
                if ch(j) == q && (j == ls || ch(j - 1) != 92) { quotes.append(j) }
                j += 1
            }
            var pairs: [(Int, Int)] = []
            var i = 0
            while i + 1 < quotes.count { pairs.append((quotes[i], quotes[i + 1])); i += 2 }
            guard let (a, z) = pairs.first(where: { $0.0 <= p && p <= $0.1 }) ?? pairs.first(where: { $0.0 > p }) else {
                return nil
            }
            return inner ? NSRange(location: a + 1, length: z - a - 1) : NSRange(location: a, length: z - a + 1)

        default:
            let pairs: [String: (unichar, unichar)] = [
                "(": (40, 41), ")": (40, 41), "b": (40, 41),
                "[": (91, 93), "]": (91, 93),
                "{": (123, 125), "}": (123, 125), "B": (123, 125),
                "<": (60, 62), ">": (60, 62),
            ]
            guard let (open, close) = pairs[k] else { return nil }
            var a = -1
            if ch(p) == open {
                a = p
            } else {
                var depth = 0
                var j = ch(p) == close ? p - 1 : p
                while j >= 0 {
                    let c = ch(j)
                    if c == close { depth += 1 }
                    else if c == open {
                        if depth == 0 { a = j; break }
                        depth -= 1
                    }
                    j -= 1
                }
            }
            guard a >= 0 else { return nil }
            var depth = 0
            var z = -1
            var j = a + 1
            while j < n {
                let c = ch(j)
                if c == open { depth += 1 }
                else if c == close {
                    if depth == 0 { z = j; break }
                    depth -= 1
                }
                j += 1
            }
            guard z >= 0 else { return nil }
            return inner ? NSRange(location: a + 1, length: z - a - 1) : NSRange(location: a, length: z - a + 1)
        }
    }

    // MARK: - Commands

    private func visualCommand(_ k: String) {
        let lo = min(anchor, vcursor), hi = max(anchor, vcursor)
        let linewise = mode == .visualLine
        func run(_ o: String, forceLines: Bool = false) {
            mode = .normal
            if linewise || forceLines {
                opLines(o, lo, hi)
            } else {
                let end = hi < n ? nextPos(hi) : n
                opRange(o, NSRange(location: lo, length: end - lo))
            }
        }
        switch k {
        case "d", "x": run("d")
        case "y": run("y")
        case "c", "s": run("c")
        case "~", "u", "U": run(k)
        case "D", "X": run("d", forceLines: true)
        case "Y": run("y", forceLines: true)
        case "C", "S", "R": run("c", forceLines: true)
        case "o", "O":
            swap(&anchor, &vcursor)
            updateVisual()
        case "v":
            if mode == .visual { escape() } else { mode = .visual; updateVisual() }
        case "V":
            if mode == .visualLine { escape() } else { mode = .visualLine; updateVisual() }
        case "p", "P":
            let (text, lw) = pasteSource()
            mode = .normal
            let r: NSRange
            if linewise {
                let ls = lineStart(lo), le = lineEnd(hi)
                r = NSRange(location: ls, length: le - ls)
            } else {
                let end = hi < n ? nextPos(hi) : n
                r = NSRange(location: lo, length: end - lo)
            }
            b.vimReplace(r, with: text)
            if lw && !linewise { setCursor(r.location) } else { setCursor(r.location + max(0, (text as NSString).length - 1)) }
        default:
            break
        }
    }

    private func normalCommand(_ k: String) {
        let (c, has) = takeCount()
        let p = cursor
        switch k {
        case "i": enterInsert(at: p)
        case "a": enterInsert(at: lineEnd(p) > p ? nextPos(p) : p)
        case "I": enterInsert(at: firstNonBlank(lineStart(p)))
        case "A": enterInsert(at: lineEnd(p))
        case "o":
            let le = lineEnd(p)
            b.vimReplace(NSRange(location: le, length: 0), with: "\n")
            enterInsert(at: le + 1)
        case "O":
            let ls = lineStart(p)
            b.vimReplace(NSRange(location: ls, length: 0), with: "\n")
            enterInsert(at: ls)
        case "x", "s":
            let le = lineEnd(p)
            var e = p
            for _ in 0..<c where e < le { e = nextPos(e) }
            if e > p { opRange(k == "x" ? "d" : "c", NSRange(location: p, length: e - p)) }
            else if k == "s" { enterInsert(at: p) }
        case "X":
            let ls = lineStart(p)
            var lo = p
            for _ in 0..<c where lo > ls { lo = prevPos(lo) }
            if lo < p { opRange("d", NSRange(location: lo, length: p - lo)) }
        case "D", "C":
            opRange(k == "D" ? "d" : "c", NSRange(location: p, length: lineEnd(p) - p))
        case "S", "Y":
            op = k == "S" ? "c" : "y"
            opCount = 1
            countStr = has ? String(c) : ""
            linewiseOp()
        case "d", "c", "y":
            op = k
            opCount = c
            opHasCount = has
        case "p": paste(after: true, count: c)
        case "P": paste(after: false, count: c)
        case "u":
            for _ in 0..<c { b.vimUndo() }
            setCursor(b.vimSelection.location)
        case "J": join(count: c)
        case "~":
            let le = lineEnd(p)
            var e = p
            for _ in 0..<c where e < le { e = nextPos(e) }
            guard e > p else { return }
            let r = NSRange(location: p, length: e - p)
            let t = toggled(s.substring(with: r))
            b.vimReplace(r, with: t)
            setCursor(p + (t as NSString).length)
        case "v":
            anchor = p; vcursor = p
            mode = .visual
            updateVisual()
        case "V":
            anchor = p; vcursor = p
            mode = .visualLine
            updateVisual()
        default:
            break
        }
    }

    private func replaceChar(with k: String) {
        let c = takeCount().count
        let p = cursor
        let le = lineEnd(p)
        var e = p
        var units = 0
        while units < c && e < le { e = nextPos(e); units += 1 }
        guard units == c else { return }
        let t = String(repeating: k, count: c)
        b.vimReplace(NSRange(location: p, length: e - p), with: t)
        setCursor(p + (t as NSString).length - (k as NSString).length)
    }

    private func join(count c: Int) {
        var p = cursor
        for _ in 0..<max(1, c - 1) {
            let le = lineEnd(p)
            if le >= n { break }
            var j = le + 1
            while j < n && isBlank(ch(j)) { j += 1 }
            let nextEmpty = j >= n || ch(j) == NL
            let ls = lineStart(le)
            let endsBlank = le > ls && isBlank(ch(le - 1))
            let sep = (nextEmpty || endsBlank || le == ls) ? "" : " "
            b.vimReplace(NSRange(location: le, length: j - le), with: sep)
            p = le
        }
        setCursor(p)
    }

    private func pasteSource() -> (String, Bool) {
        if let clip = clipboardRead?(), !clip.isEmpty, clip != lastClipboardWrite {
            let lw = clip.hasSuffix("\n")
            return (lw ? String(clip.dropLast()) : clip, lw)
        }
        return (register, registerLinewise)
    }

    private func paste(after: Bool, count: Int) {
        let (text, lw) = pasteSource()
        let p = cursor
        if lw {
            let block = Array(repeating: text, count: count).joined(separator: "\n")
            if after {
                let le = lineEnd(p)
                b.vimReplace(NSRange(location: le, length: 0), with: "\n" + block)
                setCursor(firstNonBlank(le + 1))
            } else {
                let ls = lineStart(p)
                b.vimReplace(NSRange(location: ls, length: 0), with: block + "\n")
                setCursor(firstNonBlank(ls))
            }
        } else {
            guard !text.isEmpty else { return }
            let block = String(repeating: text, count: count)
            let at = (after && lineEnd(p) > p) ? nextPos(p) : p
            b.vimReplace(NSRange(location: at, length: 0), with: block)
            setCursor(at + (block as NSString).length - 1)
        }
    }
}
