import AppKit

extension NSAttributedString.Key {
    /// Characters carrying this attribute are laid out as null glyphs (invisible, zero width).
    static let mdHidden = NSAttributedString.Key("ScratchNoteMarkdownHidden")
}

/// Applies MarkdownParser spans to the text storage and hides syntax markers on inactive lines.
final class MarkdownStyler: NSObject, NSLayoutManagerDelegate {
    let baseFont: NSFont
    let baseAttributes: [NSAttributedString.Key: Any]
    var accent = NSColor.controlAccentColor
    var enabled = true

    private let textColor = NSColor(white: 0.94, alpha: 1)
    private let dimColor = NSColor(white: 1, alpha: 0.28)
    private let codeColor = NSColor(calibratedRed: 0.98, green: 0.72, blue: 0.55, alpha: 1)

    init(font: NSFont, paragraph: NSParagraphStyle) {
        baseFont = font
        baseAttributes = [
            .font: font,
            .foregroundColor: NSColor(white: 0.94, alpha: 1),
            .paragraphStyle: paragraph,
        ]
    }

    func restyle(_ ts: NSTextStorage, active: NSRange) {
        let full = NSRange(location: 0, length: ts.length)
        ts.beginEditing()
        ts.setAttributes(baseAttributes, range: full)
        let spans = enabled ? MarkdownParser.parse(ts.mutableString, active: active) : []
        for span in spans where span.range.length > 0 {
            let r = span.range
            switch span.style {
            case .hidden:
                ts.addAttribute(.mdHidden, value: true, range: r)
            case .marker:
                ts.addAttribute(.foregroundColor, value: dimColor, range: r)
            case .heading(let level):
                let sizes: [CGFloat] = [24, 19, 16, 15, 14, 14]
                let size = sizes[min(max(level, 1), 6) - 1]
                ts.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: size, weight: .bold), range: r)
            case .bold:
                addTrait(.bold, ts, r)
            case .italic:
                addTrait(.italic, ts, r)
            case .strike:
                ts.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                  .foregroundColor: NSColor(white: 1, alpha: 0.5)], range: r)
            case .code:
                ts.addAttributes([.foregroundColor: codeColor,
                                  .backgroundColor: NSColor(white: 1, alpha: 0.07)], range: r)
            case .codeBlock:
                ts.addAttribute(.foregroundColor, value: codeColor, range: r)
            case .link:
                ts.addAttributes([.foregroundColor: accent,
                                  .underlineStyle: NSUnderlineStyle.single.rawValue,
                                  .underlineColor: accent.withAlphaComponent(0.5)], range: r)
            case .quote:
                ts.addAttribute(.foregroundColor, value: NSColor(white: 1, alpha: 0.6), range: r)
                addTrait(.italic, ts, r)
            case .listMarker:
                ts.addAttribute(.foregroundColor, value: accent, range: r)
            case .done:
                ts.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                  .foregroundColor: NSColor(white: 1, alpha: 0.4)], range: r)
            }
        }
        ts.endEditing()
    }

    private func addTrait(_ trait: NSFontDescriptor.SymbolicTraits, _ ts: NSTextStorage, _ r: NSRange) {
        ts.enumerateAttribute(.font, in: r) { value, sub, _ in
            let f = (value as? NSFont) ?? baseFont
            let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(trait))
            ts.addAttribute(.font, value: NSFont(descriptor: d, size: f.pointSize) ?? f, range: sub)
        }
    }

    // MARK: NSLayoutManagerDelegate — hide marker glyphs

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes charIndexes: UnsafePointer<Int>,
        font aFont: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        guard let ts = layoutManager.textStorage else { return 0 }
        let count = glyphRange.length
        var newProps = [NSLayoutManager.GlyphProperty](repeating: [], count: count)
        var changed = false
        for i in 0..<count {
            var p = props[i]
            let ci = charIndexes[i]
            if ci < ts.length, ts.attribute(.mdHidden, at: ci, effectiveRange: nil) != nil {
                p = .null
                changed = true
            }
            newProps[i] = p
        }
        guard changed else { return 0 }
        newProps.withUnsafeBufferPointer { buf in
            layoutManager.setGlyphs(glyphs, properties: buf.baseAddress!, characterIndexes: charIndexes,
                                    font: aFont, forGlyphRange: glyphRange)
        }
        return count
    }
}
