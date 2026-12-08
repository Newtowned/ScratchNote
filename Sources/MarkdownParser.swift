import Foundation

enum MDStyle: Equatable {
    case hidden          // syntax marker on an inactive line: not drawn
    case marker          // syntax marker on the active line: dimmed
    case heading(Int)
    case bold, italic, strike, code, codeBlock, link, quote, listMarker, done
}

struct MDSpan: Equatable {
    let style: MDStyle
    let range: NSRange
}

/// Line-based Markdown scanner. Lines touching `active` keep their markers visible.
enum MarkdownParser {
    private static func re(_ p: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: p, options: [.anchorsMatchLines])
    }

    private static let fence = re(#"^[ \t]*```"#)
    private static let heading = re(#"^(#{1,6})[ \t]+"#)
    private static let hr = re(#"^[ \t]*([-*_])([ \t]*\1){2,}[ \t]*$"#)
    private static let quote = re(#"^>[ \t]?"#)
    private static let task = re(#"^[ \t]*([-*+])[ \t]+(\[[ xX]\])[ \t]"#)
    private static let list = re(#"^[ \t]*([-*+]|\d+[.)])[ \t]+"#)
    private static let code = re(#"`([^`\n]+)`"#)
    private static let bold = re(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    private static let strike = re(#"~~(?=\S)(.+?)(?<=\S)~~"#)
    private static let italicStar = re(#"(?<![*\w])\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?!\*)"#)
    private static let italicUnder = re(#"(?<![_\w])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![_\w])"#)
    private static let link = re(#"\[([^\]\n]+)\]\(([^)\s]+)\)"#)

    static func parse(_ text: NSString, active: NSRange) -> [MDSpan] {
        var spans: [MDSpan] = []
        var inFence = false
        var pos = 0
        let n = text.length

        while pos < n {
            let lr = text.lineRange(for: NSRange(location: pos, length: 0))
            pos = NSMaxRange(lr)
            var len = lr.length
            while len > 0 {
                let c = text.character(at: lr.location + len - 1)
                if c == 10 || c == 13 { len -= 1 } else { break }
            }
            let line = NSRange(location: lr.location, length: len)
            let isActive = active.location <= NSMaxRange(line) && NSMaxRange(active) >= line.location
            let mk: MDStyle = isActive ? .marker : .hidden

            func first(_ r: NSRegularExpression) -> NSTextCheckingResult? {
                r.firstMatch(in: text as String, range: line)
            }

            if first(fence) != nil {
                spans.append(MDSpan(style: .marker, range: line))
                inFence.toggle()
                continue
            }
            if inFence {
                spans.append(MDSpan(style: .codeBlock, range: line))
                continue
            }
            if first(hr) != nil {
                spans.append(MDSpan(style: .marker, range: line))
                continue
            }

            var rest = line
            if let m = first(heading) {
                spans.append(MDSpan(style: .heading(m.range(at: 1).length), range: line))
                spans.append(MDSpan(style: mk, range: m.range))
                rest = NSRange(location: NSMaxRange(m.range), length: NSMaxRange(line) - NSMaxRange(m.range))
            } else if let m = first(quote) {
                spans.append(MDSpan(style: .marker, range: m.range))
                rest = NSRange(location: NSMaxRange(m.range), length: NSMaxRange(line) - NSMaxRange(m.range))
                spans.append(MDSpan(style: .quote, range: rest))
            } else if let m = first(task) {
                spans.append(MDSpan(style: .listMarker, range: m.range(at: 1)))
                let box = m.range(at: 2)
                spans.append(MDSpan(style: .marker, range: box))
                rest = NSRange(location: NSMaxRange(m.range), length: NSMaxRange(line) - NSMaxRange(m.range))
                let checked = text.substring(with: box).lowercased() == "[x]"
                if checked { spans.append(MDSpan(style: .done, range: rest)) }
            } else if let m = first(list) {
                spans.append(MDSpan(style: .listMarker, range: m.range(at: 1)))
                rest = NSRange(location: NSMaxRange(m.range), length: NSMaxRange(line) - NSMaxRange(m.range))
            }

            inline(text, rest, mk, &spans)
        }
        return spans
    }

    private static func inline(_ text: NSString, _ r: NSRange, _ mk: MDStyle, _ spans: inout [MDSpan]) {
        guard r.length > 0 else { return }
        let str = text as String
        var protected: [NSRange] = []

        func free(_ range: NSRange) -> Bool {
            !protected.contains { NSIntersectionRange($0, range).length > 0 }
        }

        for m in code.matches(in: str, range: r) {
            let inner = m.range(at: 1)
            spans.append(MDSpan(style: mk, range: NSRange(location: m.range.location, length: 1)))
            spans.append(MDSpan(style: .code, range: inner))
            spans.append(MDSpan(style: mk, range: NSRange(location: NSMaxRange(inner), length: 1)))
            protected.append(m.range)
        }

        for m in link.matches(in: str, range: r) where free(m.range) {
            let label = m.range(at: 1)
            spans.append(MDSpan(style: mk, range: NSRange(location: m.range.location, length: 1)))
            spans.append(MDSpan(style: .link, range: label))
            spans.append(MDSpan(style: mk, range: NSRange(location: NSMaxRange(label), length: NSMaxRange(m.range) - NSMaxRange(label))))
        }

        func delimited(_ regex: NSRegularExpression, _ style: MDStyle, group: Int) {
            for m in regex.matches(in: str, range: r) where free(m.range) {
                let inner = m.range(at: group)
                spans.append(MDSpan(style: mk, range: NSRange(location: m.range.location, length: inner.location - m.range.location)))
                spans.append(MDSpan(style: style, range: inner))
                spans.append(MDSpan(style: mk, range: NSRange(location: NSMaxRange(inner), length: NSMaxRange(m.range) - NSMaxRange(inner))))
            }
        }
        delimited(bold, .bold, group: 2)
        delimited(strike, .strike, group: 1)
        delimited(italicStar, .italic, group: 1)
        delimited(italicUnder, .italic, group: 1)
    }
}
