import AppKit

/// Highlight the edited slide without changing the document text.
final class MarkdownHighlighter: SyntaxHighlighter {
    private static func re(_ p: String, _ opts: NSRegularExpression.Options = [.anchorsMatchLines]) -> NSRegularExpression {
        regex(p, opts)
    }

    private static let frontmatter = re(#"\A---\n[\s\S]*?\n(?:---|\.\.\.)(?=\n|\z)"#, [])
    private static let fence = re(#"^ {0,3}(`{3,}|~{3,})[ \t]*([\w+#-]*)[^\n]*\n([\s\S]*?)(?:^ {0,3}\1[ \t]*$|\z)"#)
    private static let heading = re(#"^ {0,3}#{1,6} .*$"#)
    private static let rule = re(#"^ {0,3}([-*_])(?: *\1){2,} *$"#)
    private static let comment = re(#"<!--[\s\S]*?-->"#, [])
    private static let directive = re(#"<!--\s*(_?[A-Za-z][A-Za-z0-9]*)\s*:"#, [])
    private static let inlineCode = re(#"`[^`\n]+`"#)
    private static let bold = re(#"\*\*[^*\n]+\*\*|__[^_\n]+__"#)
    private static let italic = re(#"(?<![*\w])\*[^*\n]+\*(?!\*)|(?<![_\w])_[^_\n]+_(?!\w)"#)
    private static let link = re(#"!?\[[^\]\n]*\]\([^)\n]*\)"#)
    private static let listMarker = re(#"^ {0,3}(?:[-*+]|\d+[.)]) "#)
    private static let quote = re(#"^ {0,3}> ?.*$"#)
    private static let math = re(#"^\$\$[\s\S]*?^\$\$"#)

    override func highlight(_ storage: NSTextStorage, in range: NSRange) {
        super.highlight(storage, in: range)
        func apply(_ regex: NSRegularExpression, group: Int = 0, _ attrs: [NSAttributedString.Key: Any]) {
            paint(storage, regex, group: group, in: range, attrs)
        }

        let secondary = NSColor.secondaryLabelColor
        let tertiary = NSColor.tertiaryLabelColor
        let accent = NSColor.controlAccentColor
        let literal = NSColor.systemIndigo

        apply(Self.quote, [.foregroundColor: secondary, .font: italicFont])
        apply(Self.listMarker, [.foregroundColor: accent])
        apply(Self.heading, [.font: boldFont])
        apply(Self.bold, [.font: boldFont])
        apply(Self.italic, [.font: italicFont])
        apply(Self.link, [.foregroundColor: NSColor.linkColor])
        highlightHTML(storage, in: range)
        apply(Self.inlineCode, [.foregroundColor: literal])
        apply(Self.math, [.foregroundColor: literal])
        apply(Self.comment, [.foregroundColor: tertiary, .font: font])
        apply(Self.directive, group: 1, [.foregroundColor: accent])
        apply(Self.rule, [.foregroundColor: accent, .font: boldFont])
        if range.location == 0, let header = Self.frontmatter.firstMatch(in: storage.string, range: range) {
            storage.addAttributes([.foregroundColor: secondary, .font: font], range: header.range)
            paint(storage, Self.yamlKey, in: header.range, [.foregroundColor: accent])
        }
        highlightCode(storage, in: range)
    }
}

extension NSAttributedString.Key {
    static let codeLanguage = NSAttributedString.Key("edi.codeLanguage")
}

private extension MarkdownHighlighter {
    // Keep quoted ">" characters inside the tag and ignore Markdown autolinks.
    static let htmlTag = re(#"(?<!\\)</?[A-Za-z][\w-]*(?=[\s/>])((?:"[^"]*"|'[^']*'|[^<>"'])*)>"#)
    static let htmlAttribute = re(#"([A-Za-z_:][\w:.-]*)(?:\s*=\s*("[^"]*"|'[^']*'|[^\s"'=<>`]+))?"#)

    func highlightHTML(_ storage: NSTextStorage, in range: NSRange) {
        Self.htmlTag.enumerateMatches(in: storage.string, range: range) { tag, _, _ in
            guard let tag else { return }
            storage.addAttribute(.foregroundColor, value: NSColor.systemPurple, range: tag.range)
            Self.htmlAttribute.enumerateMatches(in: storage.string, range: tag.range(at: 1)) { attr, _, _ in
                guard let attr else { return }
                storage.addAttribute(.foregroundColor, value: NSColor.systemBlue, range: attr.range(at: 1))
                let value = attr.range(at: 2)
                if value.location != NSNotFound {
                    storage.addAttribute(.foregroundColor, value: NSColor.systemRed, range: value)
                }
            }
        }
    }

    static let yamlKey = re(#"^([A-Za-z][A-Za-z0-9]*)(?=\s*:)"#)
    static let tokenizers = EditorVocabulary.shared.keywords.mapValues { words in
        // Strings and comments are consumed before keywords or numbers inside them.
        let keys = words.split(separator: " ").joined(separator: "|")
        return keys
    }
    static let lexers = Dictionary(uniqueKeysWithValues: tokenizers.map { language, keys in
        let comment: String
        switch language {
        case "python", "shell", "yaml": comment = "#[^\\n]*"
        case "sql": comment = #"--[^\n]*|/\*[\s\S]*?\*/"#
        case "json": comment = "(?!)"
        case "css": comment = #"/\*[\s\S]*?\*/"#
        default: comment = #"//[^\n]*|/\*[\s\S]*?\*/"#
        }
        let pattern = #"("# + comment + #")|("(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|`[^`\n]*`)|\b("# + keys + #")\b|\b(0x[\da-fA-F]+|\d+(?:\.\d+)?)\b|\b(\w+)(?=\s*\()"#
        return (language, re(pattern, language == "sql" ? [.caseInsensitive] : []))
    })

    func highlightCode(_ storage: NSTextStorage, in range: NSRange) {
        let source = storage.string as NSString
        let colors: [NSColor] = [.secondaryLabelColor, .systemRed, .systemPurple, .systemBlue, .systemTeal]
        Self.fence.enumerateMatches(in: storage.string, range: range) { match, _, _ in
            guard let match else { return }
            let code = match.range(at: 3)
            let lang = EditorVocabulary.shared.language(source.substring(with: match.range(at: 2)))
            storage.addAttributes([.foregroundColor: NSColor.systemIndigo, .font: self.font], range: match.range)
            storage.addAttributes([.codeLanguage: lang, .foregroundColor: NSColor.textColor], range: code)
            if lang == "html" || lang == "htm" {
                self.highlightHTML(storage, in: code)
                self.paint(storage, Self.comment, in: code, [.foregroundColor: NSColor.secondaryLabelColor])
                return
            }
            Self.lexers[lang]?.enumerateMatches(in: storage.string, range: code) { token, _, _ in
                guard let token else { return }
                for i in 1..<token.numberOfRanges where token.range(at: i).location != NSNotFound {
                    storage.addAttribute(.foregroundColor, value: colors[i - 1], range: token.range)
                }
            }
        }
    }
}
