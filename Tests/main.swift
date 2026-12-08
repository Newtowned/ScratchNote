import Foundation

// Tiny test harness for VimEngine. Run with ./test.sh
// Notation: "|" marks the cursor. In key strings, "⎋" = Escape, "®" = Ctrl-R.

@MainActor
final class MockBuffer: VimBuffer {
    let storage = NSMutableString()
    var vimText: NSString { storage }
    var vimSelection = NSRange(location: 0, length: 0)
    private var undoStack: [(String, NSRange)] = []
    private var redoStack: [(String, NSRange)] = []
    private var groupOpen = false

    func vimReplace(_ range: NSRange, with text: String) {
        if !groupOpen {
            undoStack.append((storage as String, vimSelection))
            redoStack.removeAll()
            groupOpen = true
        }
        storage.replaceCharacters(in: range, with: text)
        vimSelection = NSRange(location: range.location + (text as NSString).length, length: 0)
    }
    func vimUndo() {
        guard let (str, sel) = undoStack.popLast() else { return }
        redoStack.append((storage as String, vimSelection))
        storage.setString(str)
        vimSelection = NSRange(location: min(sel.location, storage.length), length: 0)
        groupOpen = false
    }
    func vimRedo() {
        guard let (str, sel) = redoStack.popLast() else { return }
        undoStack.append((storage as String, vimSelection))
        storage.setString(str)
        vimSelection = NSRange(location: min(sel.location, storage.length), length: 0)
        groupOpen = false
    }
    func vimBreakUndo() { groupOpen = false }
}

var failures = 0
var passes = 0

@MainActor
func check(_ start: String, _ keys: String, _ expected: String, escape: String = "", clock: (() -> TimeInterval)? = nil, line: Int = #line) {
    let buf = MockBuffer()
    let cur = (start as NSString).range(of: "|").location
    buf.storage.setString(start.replacingOccurrences(of: "|", with: ""))
    buf.vimSelection = NSRange(location: cur, length: 0)
    let vim = VimEngine(buffer: buf)
    vim.insertEscape = escape
    if let clock { vim.clock = clock }
    vim.enterNormalMode()
    for c in keys {
        var k = String(c)
        var ctrl = false
        if c == "⎋" { k = VimEngine.esc }
        if c == "®" { k = "r"; ctrl = true }
        if !vim.handle(k, ctrl: ctrl) {
            buf.vimReplace(buf.vimSelection, with: k)
        }
    }
    let got = NSMutableString(string: buf.storage)
    got.insert("|", at: buf.vimSelection.location)
    if (got as String) == expected {
        passes += 1
    } else {
        failures += 1
        print("FAIL line \(line): \(start.debugDescription) + \(keys.debugDescription)\n  expected \(expected.debugDescription)\n  got      \((got as String).debugDescription)")
    }
}

@MainActor
func runAll() {
    // basic edits
    check("hel|lo world", "x", "hel|o world")
    check("|hello world", "dw", "|world")
    check("hello |world\nfoo", "dw", "hello| \nfoo")
    check("|a b c d", "2dw", "|c d")
    check("|a b c d", "d2w", "|c d")
    check("a\n|b\nc", "dd", "a\n|c")
    check("a\nb\n|c", "dd", "a\n|b")
    check("a\n|b", "dk", "|")
    check("|a\nb\nc", "Vjd", "|c")
    check("|one two", "ved", "| two")
    check("hel|lo", "D", "he|l")
    check("|abc", "~~", "AB|c")

    // insert / change
    check("|hello", "ihey ⎋", "hey| hello")
    check("|foo bar", "cwbaz⎋", "ba|z bar")
    check("|abc def", "ciwzz⎋", "z|z def")
    check("foo (b|ar baz) x", "di(", "foo (|) x")
    check("say \"he|llo\" ok", "ci\"yo⎋", "say \"y|o\" ok")
    check("|x", "oy⎋", "x\n|y")
    check("|x", "Oy⎋", "|y\nx")
    check("  |foo", "ccbar⎋", "  ba|r")

    // yank / put
    check("|a\nb", "yyp", "a\n|a\nb")
    check("|abc", "yiwP", "ab|cabc")
    check("|ab cd", "ywwP", "ab ab| cd")

    // motions
    check("ab|c", "0", "|abc")
    check("|abc", "$", "ab|c")
    check("|line1\nline2\nline3", "jjk", "line1\n|line2\nline3")
    check("|hello world", "fo;x", "hello w|rld")
    check("|hello world", "tw", "hello| world")
    check("|one\n\ntwo", "}", "one\n|\ntwo")
    check("|a\nb\nc", "G", "a\nb\n|c")
    check("a\nb\n|c", "gg", "|a\nb\nc")
    check("foo bar| baz", "b", "foo |bar baz")
    check("|foo bar", "e", "fo|o bar")
    check("|long line\nab", "$j", "long line\na|b")

    // join, replace, undo
    check("|a\nb", "J", "a| b")
    check("|abc", "rx", "|xbc")
    check("|abc", "xu", "|abc")
    check("|abc", "xu®", "|bc")
    check("|abc", "Adef⎋u", "ab|c")

    // insert escape sequence "kj"
    check("|abc", "Axkj", "abc|x", escape: "kj")
    check("|abc", "Axkjx", "ab|c", escape: "kj")          // back in normal: x deletes
    check("|abc", "Akx⎋", "abck|x", escape: "kj")         // k alone stays typed
    check("|abc", "Ajk⎋", "abcj|k", escape: "kj")         // wrong order is just text
    check("|abc", "Akj", "abckj|", escape: "")            // disabled
    var t: TimeInterval = 0
    check("|abc", "Akj⎋", "abck|j", escape: "kj", clock: { t += 1; return t })  // too slow: typed
}

let off = NSRange(location: NSNotFound, length: 0)

func visible(_ text: String, _ active: NSRange) -> String {
    let ns = NSMutableString(string: text)
    let hidden = MarkdownParser.parse(text as NSString, active: active).filter { $0.style == .hidden }
    for r in hidden.map(\.range).sorted(by: { $0.location > $1.location }) { ns.deleteCharacters(in: r) }
    return ns as String
}

func styled(_ text: String, _ style: MDStyle) -> [String] {
    MarkdownParser.parse(text as NSString, active: off).filter { $0.style == style }.map { (text as NSString).substring(with: $0.range) }
}

func expect<T: Equatable>(_ got: T, _ want: T, line: Int = #line) {
    if got == want { passes += 1 } else { failures += 1; print("FAIL line \(line): got \(got), want \(want)") }
}

func runMarkdown() {
    expect(visible("**gras** et *it*", off), "gras et it")
    expect(visible("**gras** et *it*", NSRange(location: 0, length: 0)), "**gras** et *it*")
    expect(styled("**gras** et *it*", .bold), ["gras"])
    expect(styled("**gras** et *it*", .italic), ["it"])
    expect(visible("# Titre", off), "Titre")
    expect(styled("## Sous", .heading(2)), ["## Sous"])
    expect(visible("`a*b*`", off), "a*b*")
    expect(styled("`a*b*`", .italic), [])
    expect(visible("voir [lien](http://x.y) ok", off), "voir lien ok")
    expect(styled("- [x] fait", .done), ["fait"])
    expect(visible("- [x] fait", off), "- [x] fait")
    expect(styled("```\n**x**\n```", .codeBlock), ["**x**"])
    expect(styled("```\n**x**\n```", .bold), [])
    expect(styled("snake_case_name", .italic), [])
    expect(styled("2 * 3 * 4", .italic), [])
    expect(styled("~~non~~", .strike), ["non"])
    // second line inactive while cursor is on the first
    expect(visible("**a**\n**b**", NSRange(location: 0, length: 0)), "**a**\nb")
}

func runConfig() {
    let (c, problems) = Config.parse(Config.defaultText)
    expect(problems, [])
    expect(c.insertEscape, "kj")
    expect(c.hotkey, "option+n")
    let (c2, p2) = Config.parse("font_size = 18 # gros\nfoo = 1\naccent = \"#ff0000\"\nvim = peut-etre")
    expect(c2.fontSize, 18)
    expect(c2.accent, "#ff0000")
    expect(c2.vim, true)
    expect(p2.count, 2)
    expect(Config.parseHotkey("option+n") != nil, true)
    expect(Config.parseHotkey("cmd+shift+space") != nil, true)
    expect(Config.parseHotkey("n") == nil, true)
    expect(Config.parseHotkey("hyper+n") == nil, true)
}

MainActor.assumeIsolated { runAll() }
runConfig()
runMarkdown()
print("\(passes) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
