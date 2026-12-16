import AppKit

struct EditorChoice {
    let label: String
    let text: String
    let caret: Int
    let suggestImage: Bool

    init(_ label: String, insert: String? = nil, caret: Int? = nil, suggestImage: Bool = false) {
        self.label = label
        self.text = insert ?? label
        self.caret = caret ?? self.text.utf16.count
        self.suggestImage = suggestImage
    }
}

struct EditorVocabulary: Decodable {
    let tags: [String: String]
    let directives: [String: [String]]
    let local: [String]
    let aliases: [String: String]
    let keywords: [String: String]

    static let shared: EditorVocabulary = {
        guard let url = Bundle.main.url(forResource: "EditorVocabulary", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let vocabulary = try? JSONDecoder().decode(EditorVocabulary.self, from: data)
        else { preconditionFailure("Missing editor vocabulary") }
        return vocabulary
    }()

    func language(_ name: String) -> String { aliases[name.lowercased()] ?? name.lowercased() }

    private static let path = try! NSRegularExpression(
        pattern: #"(?:!\[[^\]]*\]\(\s*|<img\b[^>]*?\bsrc\s*=\s*["'])([^"')<>]*)$"#,
        options: .caseInsensitive)
    private static let tag = try! NSRegularExpression(pattern: #"<(/?[a-zA-Z0-9]*)$"#)

    func suggestions(line: String, code: String?, frontmatter: Bool, themes: () -> [String],
                     images: () -> [String], manual: Bool, next: String) -> (String, [EditorChoice])? {
        let ns = line as NSString
        let range = NSRange(location: 0, length: ns.length)
        if code == nil, !frontmatter, line.contains("<") || line.contains("![") {
            if let match = Self.path.firstMatch(in: line, range: range) {
                let prefix = ns.substring(with: match.range(at: 1))
                let query = (prefix.removingPercentEncoding ?? prefix).lowercased()
                let close = ns.character(at: match.range.location) == 33 && !next.hasPrefix(")") ? ")" : ""
                let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "()%#?'"))
                let search = query.hasPrefix("./") ? String(query.dropFirst(2)) : query
                let choices = images().compactMap { path -> EditorChoice? in
                    guard search.isEmpty || path.lowercased().contains(search) else { return nil }
                    let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
                    return EditorChoice(path, insert: encoded + close)
                }
                return choices.isEmpty ? nil : (prefix, choices)
            }
            if let match = Self.tag.firstMatch(in: line, range: range) {
                let prefix = ns.substring(with: match.range(at: 1))
                let closing = prefix.hasPrefix("/")
                let choices = tags.keys.sorted().compactMap { name -> EditorChoice? in
                    let key = closing ? "/" + name : name
                    guard key.hasPrefix(prefix.lowercased()), let template = tags[name] else { return nil }
                    if next.hasPrefix(">") { return EditorChoice(key) }
                    if closing { return template.contains("</") ? EditorChoice(key + ">") : nil }
                    let parts = template.components(separatedBy: "$0")
                    return EditorChoice("<" + name + ">", insert: parts.joined(),
                                        caret: parts[0].utf16.count, suggestImage: name == "img")
                }
                return choices.isEmpty ? nil : (prefix, choices)
            }
        }
        let text = line.trimmingCharacters(in: .whitespaces)
        let prefix: String
        let options: [String]
        if let code {
            guard let words = keywords[code] else { return nil }
            prefix = String(line.reversed().prefix { $0.isLetter || $0.isNumber || $0 == "_" || (code == "css" && $0 == "-") }.reversed())
            guard manual || prefix.count >= 2 else { return nil }
            options = words.components(separatedBy: " ")
            if !manual && options.contains(prefix) { return nil }
        } else if text.hasPrefix("```") || text.hasPrefix("~~~") {
            // A bare fence is also a closing fence. Return must still insert a newline.
            prefix = String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            guard manual || !prefix.isEmpty else { return nil }
            options = keywords.keys.sorted()
        } else {
            let comment = text.hasPrefix("<!--")
            guard frontmatter || comment else { return nil }
            let body = String(text.dropFirst(comment ? 4 : 0)).trimmingCharacters(in: .whitespaces)
            if let colon = body.firstIndex(of: ":") {
                let key = body[..<colon].trimmingCharacters(in: CharacterSet(charactersIn: " _"))
                prefix = body[body.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                options = key == "theme" ? themes() : directives[key] ?? []
            } else {
                prefix = body
                guard manual || !prefix.isEmpty || comment else { return nil }
                let keys = comment ? local + local.map { "_" + $0 } + directives.keys.sorted().filter { !local.contains($0) } : directives.keys.sorted()
                options = keys.map { $0 + ": " }
            }
        }
        let matches = options.filter { $0 != prefix && $0.lowercased().hasPrefix(prefix.lowercased()) }
        return matches.isEmpty ? nil : (prefix, matches.map {
            EditorChoice(next.hasPrefix(":") && $0.hasSuffix(": ") ? String($0.dropLast(2)) : $0)
        })
    }
}

/// A non-focusable list inside the text view keeps key events and undo in AppKit.
@MainActor
final class EditorSuggestions {
    private let list = NSStackView()
    private var choices: [EditorChoice] = []
    private var index = 0
    private var replacement = NSRange()
    var commit: ((NSRange, EditorChoice) -> Void)?
    private weak var view: NSTextView?

    func hide() {
        list.removeFromSuperview()
        choices = []
    }

    func show(in view: NSTextView, prefix: String, choices: [EditorChoice]) {
        guard let window = view.window else { return }
        self.view = view
        self.choices = choices
        index = 0
        let caret = view.selectedRange()
        let n = prefix.utf16.count
        replacement = NSRange(location: caret.location - n, length: n)
        let screen = view.firstRect(forCharacterRange: caret, actualRange: nil)
        let rect = view.convert(window.convertFromScreen(screen), from: nil)
        let area = view.visibleRect
        let height = CGFloat(min(6, choices.count)) * 25 + 8
        let width = min(320, area.width)
        guard area.intersects(rect.insetBy(dx: -1, dy: 0)) else { hide(); return }
        let y = rect.maxY + height <= area.maxY ? rect.maxY : max(area.minY, rect.minY - height)
        list.orientation = .vertical
        list.spacing = 0
        list.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        list.wantsLayer = true
        list.layer?.cornerRadius = 7
        list.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        list.layer?.borderColor = NSColor.separatorColor.cgColor
        list.layer?.borderWidth = 1
        list.frame = NSRect(x: min(area.maxX - width, max(area.minX, rect.minX)), y: y, width: width, height: height)
        view.addSubview(list)
        refresh()
    }

    private func refresh() {
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let start = max(0, index - 5)
        for i in start..<min(start + 6, choices.count) {
            let button = NSButton(title: "  " + choices[i].label, target: self, action: #selector(choose(_:)))
            button.toolTip = choices[i].label
            button.cell?.lineBreakMode = .byTruncatingMiddle
            button.tag = i
            button.isBordered = false
            button.alignment = .left
            button.focusRingType = .none
            button.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            button.contentTintColor = i == index ? .selectedMenuItemTextColor : .labelColor
            button.wantsLayer = true
            button.layer?.backgroundColor = i == index ? NSColor.selectedContentBackgroundColor.cgColor : nil
            button.layer?.cornerRadius = 4
            list.addArrangedSubview(button)
            button.widthAnchor.constraint(equalToConstant: list.frame.width - 8).isActive = true
            button.heightAnchor.constraint(equalToConstant: 25).isActive = true
        }
    }

    @objc private func choose(_ sender: NSButton) { accept(sender.tag) }

    private func accept(_ i: Int) {
        guard let view, choices.indices.contains(i), view.selectedRange().location == NSMaxRange(replacement) else { hide(); return }
        let value = choices[i]
        hide()
        commit?(replacement, value)
    }

    func handle(_ event: NSEvent) -> Bool {
        guard !choices.isEmpty else { return false }
        if !event.modifierFlags.intersection([.control, .command, .option, .shift]).isEmpty {
            hide()
            return false
        }
        defer { if !choices.isEmpty { refresh() } }
        switch event.keyCode {
        case 125: index = (index + 1) % choices.count
        case 126: index = (index + choices.count - 1) % choices.count
        case 36, 48, 76: accept(index)
        case 53: hide()
        default: hide(); return false
        }
        return true
    }
}
