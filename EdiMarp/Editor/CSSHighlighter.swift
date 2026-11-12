import AppKit

/// Paints a text storage. The base class is plain text (the base font and
/// color only); Markdown and CSS add regex rules, so the editor can host any
/// file the workspace holds.
class SyntaxHighlighter {
    private(set) var font: NSFont
    private(set) var boldFont: NSFont
    private(set) var italicFont: NSFont

    init(font: NSFont) {
        self.font = font
        boldFont = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        italicFont = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    }

    func update(font: NSFont) {
        self.font = font
        boldFont = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        italicFont = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
    }

    var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: NSColor.textColor]
    }

    /// Re-colors only `range`. Re-coloring the whole document on every keystroke
    /// re-applies bold/italic/heading fonts across it, which invalidates all
    /// layout and makes a scrolled-down editor jump; limiting the range to the
    /// edited block keeps the layout (and the viewport) stable.
    func highlight(_ storage: NSTextStorage, in range: NSRange) {
        storage.setAttributes(baseAttributes, range: range)
    }

    /// Whole-document pass, for loading a file or changing the font.
    final func highlight(_ storage: NSTextStorage) {
        highlight(storage, in: NSRange(location: 0, length: storage.length))
    }

    static func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    /// Adds `attributes` to each match of `regex` (or its `group`) in `range`.
    final func paint(_ storage: NSTextStorage, _ regex: NSRegularExpression, group: Int = 0,
                     in range: NSRange, _ attributes: [NSAttributedString.Key: Any]) {
        regex.enumerateMatches(in: storage.string, options: [], range: range) { m, _, _ in
            guard let m, m.range(at: group).location != NSNotFound else { return }
            storage.addAttributes(attributes, range: m.range(at: group))
        }
    }
}

/// Lightweight regex highlighting for CSS / Marp theme files: comments,
/// at-rules, selectors, properties, values, strings, numbers, and colors.
final class CSSHighlighter: SyntaxHighlighter {
    // Order matters: later rules paint over earlier ones.
    private static let property = regex(#"([-A-Za-z]+)(\s*):"#, [.anchorsMatchLines])
    private static let atRule = regex(#"@[-A-Za-z]+"#)
    private static let themeTag = regex(#"/\*\s*@theme\b.*?\*/"#, [.dotMatchesLineSeparators])
    private static let string = regex(#"("[^"\n]*"|'[^'\n]*')"#)
    private static let number = regex(#"(?<![\w-])-?\d*\.?\d+(px|em|rem|%|vh|vw|pt|deg|s|ms|fr)?\b"#)
    private static let hexColor = regex(#"#[0-9A-Fa-f]{3,8}\b"#)
    private static let important = regex(#"!important\b"#)
    private static let comment = regex(#"/\*[\s\S]*?\*/"#)

    override func highlight(_ storage: NSTextStorage, in range: NSRange) {
        super.highlight(storage, in: range)
        func apply(_ regex: NSRegularExpression, group: Int = 0, _ attrs: [NSAttributedString.Key: Any]) {
            paint(storage, regex, group: group, in: range, attrs)
        }

        let accent = NSColor.controlAccentColor
        let keyword = NSColor.systemPurple
        let literal = NSColor.systemIndigo
        let numberColor = NSColor.systemTeal
        let secondary = NSColor.secondaryLabelColor

        apply(Self.property, group: 1, [.foregroundColor: accent])
        apply(Self.atRule, [.foregroundColor: keyword, .font: boldFont])
        apply(Self.number, [.foregroundColor: numberColor])
        apply(Self.hexColor, [.foregroundColor: numberColor])
        apply(Self.string, [.foregroundColor: literal])
        apply(Self.important, [.foregroundColor: keyword])
        apply(Self.themeTag, [.foregroundColor: accent, .font: boldFont])
        apply(Self.comment, [.foregroundColor: secondary])
    }
}
