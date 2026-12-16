import AppKit
import EdiCore

/// Owns the NSTextView for one document. The text view is the only thing
/// that writes to the text, so typing and GUI transforms share one undo stack.
@MainActor
final class EditorController: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
    let scrollView: NSScrollView
    let textView: EditorTextView
    let gutter: GutterView

    enum Language { case markdown, css, plain }

    var onTextChange: ((String) -> Void)?
    var onSelectionChange: ((Int) -> Void)?
    /// `:w` in Vim mode.
    var onSave: (() -> Void)?
    /// A private undo stack per editor, so each open file undoes on its own.
    let ownUndoManager = UndoManager()
    let language: Language

    var deck: Deck? {
        didSet { gutter.deck = deck }
    }

    var activeSlide: Int = 0 {
        didSet { gutter.activeSlide = activeSlide }
    }

    var fontSize: CGFloat {
        didSet { applyFont() }
    }

    /// Empty means the system monospaced font; otherwise a PostScript/family name.
    var fontName: String {
        didSet { if fontName != oldValue { applyFont() } }
    }

    var showGutter: Bool {
        didSet { scrollView.rulersVisible = showGutter }
    }

    var spellCheck: Bool {
        didSet { textView.isContinuousSpellCheckingEnabled = spellCheck }
    }

    /// Vim mode: keys go through `vim` first; the text stays the only state.
    var vimEnabled: Bool {
        didSet { if vimEnabled != oldValue { vimToggled() } }
    }

    let vim = VimEngine()
    let vimStatus = VimStatus()
    private let blockCursor = BlockCursorView()
    private var applyingVim = false
    private var frameObserver: NSObjectProtocol?

    private let suggestions = EditorSuggestions()
    var imagePaths: () -> [String] = { [] }
    var themeNames: () -> [String] = { ThemeCatalog.all.map(\.name) }
    private let highlighter: SyntaxHighlighter
    private var highlighting = false
    private var boundsObserver: NSObjectProtocol?

    init(text: String, language: Language = .markdown) {
        self.language = language
        let defaults = UserDefaults.standard
        fontSize = CGFloat(defaults.double(forKey: Pref.editorFontSize)).clamped(10, 28)
        fontName = defaults.string(forKey: Pref.editorFontName) ?? ""
        showGutter = defaults.bool(forKey: Pref.showGutter)
        spellCheck = defaults.bool(forKey: Pref.spellCheck)
        vimEnabled = defaults.bool(forKey: Pref.vimMode)
        let font = Self.font(name: fontName, size: fontSize)
        switch language {
        case .markdown: highlighter = MarkdownHighlighter(font: font)
        case .css: highlighter = CSSHighlighter(font: font)
        case .plain: highlighter = SyntaxHighlighter(font: font)
        }

        scrollView = EditorTextView.scrollableTextView()
        textView = scrollView.documentView as! EditorTextView
        gutter = GutterView(textView: textView, scrollView: scrollView)
        super.init()
        gutter.marpMode = (language == .markdown)

        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.hasVerticalRuler = true
        scrollView.verticalRulerView = gutter
        scrollView.rulersVisible = showGutter
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        textView.delegate = self
        textView.textStorage?.delegate = self
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = spellCheck
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.textContainerInset = NSSize(width: 18, height: 16)
        textView.textContainer?.lineFragmentPadding = 0
        textView.font = font
        textView.textColor = .textColor
        textView.insertionPointColor = .controlAccentColor
        textView.selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor]

        textView.string = text
        applyFont()

        // Let the surrounding SwiftUI view handle image drops (copy into the
        // workspace + insert markdown) instead of the text view inserting a
        // file path or attachment.
        textView.unregisterDraggedTypes()

        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.gutter.needsDisplay = true }
        }

        setUpVim()
    }

    deinit {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
    }

    // MARK: State

    var text: String { textView.string }
    var caretOffset: Int { textView.selectedRange().location }

    /// The editor font for the settings: `name`, or the system monospaced font
    /// when it is empty or not installed.
    static func font(name: String, size: CGFloat) -> NSFont {
        if !name.isEmpty, let font = NSFont(name: name, size: size) { return font }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private var font: NSFont { textView.font ?? Self.font(name: fontName, size: fontSize) }

    private func applyFont() {
        let font = Self.font(name: fontName, size: fontSize)
        highlighter.update(font: font)
        textView.font = font
        textView.typingAttributes = highlighter.baseAttributes
        rehighlight()
        updateBlockCursor()
    }

    private func rehighlight() {
        guard let storage = textView.textStorage else { return }
        highlighting = true
        storage.beginEditing()
        highlighter.highlight(storage)
        storage.endEditing()
        highlighting = false
        gutter.needsDisplay = true
    }

    /// The range to re-color after an edit. For markdown it is the Marp slide
    /// (the lines between `---` separators) containing the edit, so multi-line
    /// constructs within a slide stay correct while the rest of the document is
    /// left untouched; other files use the edited paragraph.
    private func highlightScope(for edited: NSRange, in ns: NSString) -> NSRange {
        guard language == .markdown else { return ns.paragraphRange(for: edited) }

        func isSeparator(_ lineRange: NSRange) -> Bool {
            let s = ns.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
            return s == "---" || s == "***" || s == "___"
        }

        if let deck, deck.lineOffsets.last == ns.length {
            let first = deck.lineIndex(atOffset: edited.location)
            let last = deck.lineIndex(atOffset: NSMaxRange(edited))
            let left = deck.slides[deck.slideIndex(atLine: first)]
            let right = deck.slides[deck.slideIndex(atLine: last)]
            let start = min(first, left.lineRange.lowerBound)
            let end = max(last + 1, right.lineRange.upperBound)
            if let header = deck.frontmatter, header.contains(first) {
                let limit = header.contains(last) ? header.upperBound : end
                return NSRange(location: 0, length: deck.lineOffsets[limit])
            }
            return NSRange(location: deck.lineOffsets[start], length: deck.lineOffsets[end] - deck.lineOffsets[start])
        }
        var start = 0
        var scan = edited.location
        while scan > 0 {
            let line = ns.lineRange(for: NSRange(location: scan - 1, length: 0))
            if isSeparator(line) { start = NSMaxRange(line); break }
            if line.location == 0 { break }
            scan = line.location
        }

        var end = ns.length
        scan = min(NSMaxRange(edited), ns.length)
        while scan < ns.length {
            let line = ns.lineRange(for: NSRange(location: scan, length: 0))
            if isSeparator(line) { end = line.location; break }
            if NSMaxRange(line) >= ns.length { break }
            scan = NSMaxRange(line)
        }

        return NSRange(location: start, length: max(0, end - start))
    }

    // MARK: Mutations

    /// Replaces the whole text without touching the undo stack (external reloads).
    func replaceAll(with text: String) {
        let caret = textView.selectedRange()
        textView.string = text
        rehighlight()
        let location = min(caret.location, (text as NSString).length)
        textView.setSelectedRange(NSRange(location: location, length: 0))
    }

    /// Applies edits as one undoable, named action via `insertText`, the same
    /// high-level path as typing: it registers undo, fires the change
    /// delegates, and reverts cleanly. Coalescing is broken on both sides so
    /// each GUI transform is a discrete, independently reversible undo step.
    /// Edits are applied back-to-front so earlier offsets stay valid.
    func apply(_ edits: [Edit], actionName: String) {
        guard !edits.isEmpty else { return }
        let sorted = edits.sorted { $0.range.location > $1.range.location }
        let ranges = sorted.map { NSValue(range: $0.range) }
        let strings = sorted.map(\.insert)
        textView.breakUndoCoalescing()
        guard textView.shouldChangeText(inRanges: ranges, replacementStrings: strings),
              let storage = textView.textStorage else { return }
        storage.beginEditing()
        for edit in sorted {
            storage.replaceCharacters(in: edit.range, with: edit.insert)
        }
        storage.endEditing()
        textView.didChangeText()
        textView.breakUndoCoalescing()
        textView.undoManager?.setActionName(actionName)
    }

    func insertAtCaret(_ text: String, actionName: String) {
        apply([Edit(range: textView.selectedRange(), insert: text)], actionName: actionName)
        focus()
    }

    /// VSCode-style comment toggle for Marp's `<!-- -->` comments. With a
    /// selection, wraps it (or unwraps if already wrapped); with none, toggles
    /// the current line. An empty target becomes an empty comment with the
    /// caret placed inside, ready to type.
    func toggleComment() {
        let ns = textView.string as NSString
        let selection = textView.selectedRange()
        let hasSelection = selection.length > 0
        let range: NSRange
        if hasSelection {
            range = selection
        } else {
            range = Self.lineContent(at: selection.location, in: ns)
        }

        let text = ns.substring(with: range)
        let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstContent = text.firstIndex { !$0.isWhitespace }
        let leading = String(text[text.startIndex..<(firstContent ?? text.endIndex)])
        let afterLast = (text.lastIndex { !$0.isWhitespace }).map { text.index(after: $0) } ?? text.endIndex
        let trailing = firstContent == nil ? "" : String(text[afterLast...])

        let replacement: String
        let actionName: String
        var caretInsideEmpty = false
        if core.hasPrefix("<!--"), core.hasSuffix("-->"), core.count >= 7 {
            var inner = String(core.dropFirst(4).dropLast(3))
            if inner.hasPrefix(" ") { inner.removeFirst() }
            if inner.hasSuffix(" ") { inner.removeLast() }
            replacement = leading + inner + trailing
            actionName = String(localized: "Uncomment")
        } else {
            replacement = leading + "<!-- " + core + " -->" + trailing
            actionName = String(localized: "Comment")
            caretInsideEmpty = core.isEmpty && !hasSelection
        }

        apply([Edit(range: range, insert: replacement)], actionName: actionName)

        let length = (replacement as NSString).length
        if hasSelection {
            textView.setSelectedRange(NSRange(location: range.location, length: length))
        } else if caretInsideEmpty {
            let offset = range.location + (leading as NSString).length + ("<!-- " as NSString).length
            textView.setSelectedRange(NSRange(location: offset, length: 0))
        } else {
            textView.setSelectedRange(NSRange(location: range.location + length, length: 0))
        }
        textView.scrollRangeToVisible(textView.selectedRange())
        focus()
    }

    /// A line's leading structural marker: indentation then a list bullet
    /// (`-`/`*`/`+`), an ordered marker (`1.`/`1)`), or a heading (`#`..`######`).
    /// Bold/italic should wrap the line's text, not its marker.
    private static let listPrefix = try! NSRegularExpression(pattern: #"^[ \t]*(?:#{1,6}|[-*+]|\d+[.)])[ \t]+"#)
    private static let indentPrefix = try! NSRegularExpression(pattern: #"^[ \t]*"#)

    /// Wraps the selection, or the current line's text, in `marker` for
    /// bold/italic, toggling it off when already wrapped. On a line with no
    /// selection it skips the leading list marker (`- `, `1. `, …) and
    /// indentation and leaves trailing whitespace alone; an empty line gets the
    /// markers with the caret between them.
    func toggleInlineWrap(_ marker: String, actionName: String) {
        let ns = textView.string as NSString
        let selection = textView.selectedRange()
        let hadSelection = selection.length > 0
        let range: NSRange
        if hadSelection {
            range = selection
        } else {
            let line = Self.lineContent(at: selection.location, in: ns)
            let lineText = ns.substring(with: line)
            let full = NSRange(location: 0, length: (lineText as NSString).length)
            let prefix = Self.listPrefix.firstMatch(in: lineText, range: full)
                ?? Self.indentPrefix.firstMatch(in: lineText, range: full)
            let prefixLength = prefix?.range.length ?? 0
            var contentEnd = line.length
            while contentEnd > prefixLength, isWhitespace(ns.character(at: line.location + contentEnd - 1)) { contentEnd -= 1 }
            range = NSRange(location: line.location + prefixLength, length: max(0, contentEnd - prefixLength))
        }

        let text = ns.substring(with: range)
        let m = marker
        let wrapped = text.hasPrefix(m) && text.hasSuffix(m) && text.count >= 2 * m.count
        let replacement = wrapped ? String(text.dropFirst(m.count).dropLast(m.count)) : m + text + m
        apply([Edit(range: range, insert: replacement)], actionName: actionName)

        let mLen = (m as NSString).length
        let repLen = (replacement as NSString).length
        if !wrapped, text.isEmpty {
            textView.setSelectedRange(NSRange(location: range.location + mLen, length: 0))
        } else {
            textView.setSelectedRange(NSRange(location: range.location, length: repLen))
        }
        focus()
    }

    private func isWhitespace(_ c: unichar) -> Bool { c == 32 || c == 9 }

    /// The line holding `location`, without its newline.
    private static func lineContent(at location: Int, in ns: NSString) -> NSRange {
        var line = ns.lineRange(for: NSRange(location: location, length: 0))
        if line.length > 0, ns.character(at: NSMaxRange(line) - 1) == 10 { line.length -= 1 }
        return line
    }

    func moveCaret(to offset: Int, focus: Bool) {
        select(NSRange(location: offset, length: 0))
        if focus { self.focus() }
    }

    /// Selects `range`, clamped to the text, and scrolls it into view.
    private func select(_ range: NSRange) {
        let length = (textView.string as NSString).length
        let location = max(0, min(range.location, length))
        let clamped = NSRange(location: location, length: min(range.length, length - location))
        textView.setSelectedRange(clamped)
        textView.scrollRangeToVisible(clamped)
    }

    /// The undo manager that actually receives this editor's edits.
    var effectiveUndoManager: UndoManager? { ownUndoManager }

    func focus() {
        textView.window?.makeFirstResponder(textView)
    }

    // MARK: NSTextViewDelegate

    func textViewDidChangeSelection(_ notification: Notification) {
        suggestions.hide()
        onSelectionChange?(caretOffset)
        guard vimEnabled else { return }
        if !applyingVim {
            vim.selectionChanged(to: textView.selectedRange(), in: textView.string)
            refreshVim()
        } else {
            updateBlockCursor()
        }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { ownUndoManager }

    // MARK: NSTextStorageDelegate

    /// The single source of truth for "the text changed". Unlike the
    /// `textDidChange` delegate, this fires for typing, programmatic edits, and
    /// undo/redo alike, so the parsed deck and the document never drift out of
    /// sync with what the text view actually holds.
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters), !highlighting else { return }
        suggestions.hide()
        onTextChange?(textStorage.string)
        highlighting = true
        // Re-color only the edited block, not the whole document: a full pass
        // re-lays-out everything and makes a scrolled editor jump.
        highlighter.highlight(textStorage, in: highlightScope(for: editedRange, in: textStorage.string as NSString))
        highlighting = false
        gutter.needsDisplay = true
        if vimEnabled {
            // After layout catches up with the edit.
            DispatchQueue.main.async { [weak self] in self?.updateBlockCursor() }
        }
    }

    private func suggest(manual: Bool) {
        suggestions.hide()
        guard language != .plain, !textView.hasMarkedText(), textView.selectedRange().length == 0,
              !vimEnabled || vim.mode == .insert, let storage = textView.textStorage else { return }
        let pos = caretOffset
        let ns = storage.string as NSString
        let start = ns.lineRange(for: textView.selectedRange()).location
        let line = ns.substring(with: NSRange(location: start, length: pos - start))
        let probe = pos > start ? pos - 1 : pos
        let embedded = probe < storage.length ? storage.attribute(.codeLanguage, at: probe, effectiveRange: nil) as? String : nil
        let code = language == .css ? "css" : embedded
        let next = pos < ns.length ? ns.substring(with: ns.rangeOfComposedCharacterSequence(at: pos)) : ""
        if code != nil, pos > start, let color = storage.attribute(.foregroundColor, at: pos - 1, effectiveRange: nil) as? NSColor,
           color == .secondaryLabelColor || color == .systemRed { return }
        let header = deck.map { $0.frontmatter?.contains($0.lineIndex(atOffset: pos)) == true } ?? false
        guard let (prefix, matches) = EditorVocabulary.shared.suggestions(
            line: line, code: code, frontmatter: header, themes: themeNames, images: imagePaths, manual: manual, next: next) else { return }
        suggestions.show(in: textView, prefix: prefix, choices: matches)
    }

    // MARK: Vim

    private func setUpVim() {
        suggestions.commit = { [weak self] range, value in
            guard let self else { return }
            apply([Edit(range: range, insert: value.text)], actionName: "Autocomplete")
            moveCaret(to: range.location + value.caret, focus: true)
            if value.suggestImage { suggest(manual: true) }
        }
        textView.dismissSuggestions = { [weak self] in self?.suggestions.hide() }
        textView.afterTyping = { [weak self] in self?.suggest(manual: false) }
        textView.keyHandler = { [weak self] event in
            guard let self else { return false }
            if !textView.hasMarkedText(), !vimEnabled || vim.mode == .insert {
                if (event.keyCode == 49 && event.modifierFlags.contains(.control)) || (event.keyCode == 53 && event.modifierFlags.contains(.option)) {
                    suggest(manual: true)
                    return true
                }
                if suggestions.handle(event) { return true }
            }
            return handleVimKey(event)
        }
        textView.onWindowChange = { [weak self] in
            DispatchQueue.main.async { self?.updateBlockCursor() }
        }
        vim.readRegister = { VimClipboard.read() }
        vim.writeRegister = { VimClipboard.write($0) }
        vim.pageLines = { [weak self] in
            MainActor.assumeIsolated { self?.visibleLineCount() ?? 40 }
        }
        textView.addSubview(blockCursor)
        textView.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: textView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateBlockCursor() }
        }
        refreshVim()
    }

    private func vimToggled() {
        vim.reset(to: .normal)
        if vimEnabled, textView.selectedRange().length > 0 {
            vim.selectionChanged(to: textView.selectedRange(), in: textView.string)
        }
        refreshVim()
    }

    private func handleVimKey(_ event: NSEvent) -> Bool {
        guard vimEnabled, let key = VimKey(event: event) else { return false }
        if vim.mode == .insert {
            guard key.isEscape else { return false }
            // Commit an unfinished Hangul syllable before leaving insert mode.
            if textView.hasMarkedText() { textView.unmarkText() }
        }
        let result = vim.handle(key, text: textView.string, selection: textView.selectedRange())
        guard result.handled else { return false }
        perform(result)
        return true
    }

    private func perform(_ result: VimResult) {
        applyingVim = true
        defer {
            applyingVim = false
            refreshVim()
        }
        if !result.edits.isEmpty {
            apply(result.edits, actionName: Bundle.main.localizedString(forKey: result.actionName, value: nil, table: nil))
        }
        if let selection = result.selection { select(selection) }
        var undid = false
        for effect in result.effects {
            switch effect {
            case .undo, .redo:
                textView.breakUndoCoalescing()
                let manager = ownUndoManager
                let can = effect == .undo ? manager.canUndo : manager.canRedo
                guard can else { NSSound.beep(); break }
                if effect == .undo { manager.undo() } else { manager.redo() }
                undid = true
            case .save:
                onSave?()
            case .beep:
                NSSound.beep()
            }
        }
        if undid {
            // Undo restores a selection; normal mode wants a caret at its start.
            select(NSRange(location: vim.normalCursor(for: caretOffset, in: textView.string), length: 0))
        }
    }

    private func refreshVim() {
        let mode = vimEnabled ? vim.mode : .insert
        if vimStatus.enabled != vimEnabled { vimStatus.enabled = vimEnabled }
        if vimStatus.mode != mode { vimStatus.mode = mode }
        if vimStatus.pending != vim.pending { vimStatus.pending = vim.pending }
        textView.insertionPointColor = vimEnabled && mode == .normal ? .clear : .controlAccentColor
        updateBlockCursor()
    }

    /// Puts the block cursor over the character under the caret.
    private func updateBlockCursor() {
        guard vimEnabled, vim.mode == .normal, textView.selectedRange().length == 0,
              let window = textView.window else {
            blockCursor.isHidden = true
            return
        }
        let text = textView.string as NSString
        let offset = vim.normalCursor(for: textView.selectedRange().location, in: textView.string)
        let range = offset < text.length && text.character(at: offset) != 10
            ? text.rangeOfComposedCharacterSequence(at: offset)
            : NSRange(location: offset, length: 0)
        let screen = textView.firstRect(forCharacterRange: range, actualRange: nil)
        guard screen != .zero else { blockCursor.isHidden = true; return }
        var rect = textView.convert(window.convertFromScreen(screen), from: nil)
        if rect.width < 2 {
            rect.size.width = (" " as NSString).size(withAttributes: [.font: font]).width
        }
        blockCursor.frame = rect.integral
        blockCursor.isHidden = false
    }

    private func visibleLineCount() -> Int {
        let lineHeight = max(1, font.ascender - font.descender + font.leading)
        return max(1, Int(scrollView.contentView.bounds.height / lineHeight))
    }
}

extension CGFloat {
    func clamped(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { Swift.max(lo, Swift.min(hi, self)) }
}
