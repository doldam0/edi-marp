import SwiftUI
import Combine
import EdiCore

/// The deck being edited and previewed in a window: the parsed deck, the
/// render, the active slide, and the markdown editor. Backed by a file on disk
/// (autosaved). Every mutation goes through `apply`, which turns a pure
/// transform into one undoable text edit.
@MainActor
final class DeckSession: ObservableObject {
    enum Layout: String, CaseIterable, Identifiable {
        case editor, split, preview
        var id: String { rawValue }
        var title: String {
            switch self { case .editor: String(localized: "Editor"); case .split: String(localized: "Split"); case .preview: String(localized: "Preview") }
        }
        var symbol: String {
            switch self {
            case .editor: "rectangle.lefthalf.inset.filled"
            case .split: "rectangle.split.2x1"
            case .preview: "rectangle.righthalf.inset.filled"
            }
        }
    }

    enum PreviewMode: String { case focus, grid }
    enum Caret { case start, end }

    @Published var fileURL: URL
    let editor: EditorController

    /// Workspace theme CSS passed to the engine; compiled together with the current source.
    var extraThemes: [String] { didSet { if extraThemes != oldValue { invalidatePreview() } } }

    /// `/* @theme name */` names declared by the workspace theme CSS, for the
    /// theme pickers so a deck using a workspace theme shows a matching option.
    var workspaceThemeNames: [String] {
        extraThemes.compactMap { Workspace.themeName(in: $0) }
    }
    /// Folder used to resolve relative image paths in the preview.
    var assetRoot: URL?

    @Published private(set) var deck: Deck
    @Published private(set) var render: RenderResult?
    @Published private(set) var renderError: String?
    @Published private(set) var isRendering = false
    @Published private(set) var needsCompile = true
    @Published private(set) var previewIndex = 0
    @Published private(set) var wordCount: Int
    @Published private(set) var activeSlide = 0
    @Published private(set) var cursorLine = 0
    @Published private(set) var isDirty = false

    @Published var layout: Layout {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: Pref.layout) }
    }
    @Published var previewMode: PreviewMode {
        didSet { UserDefaults.standard.set(previewMode.rawValue, forKey: Pref.previewMode) }
    }
    @Published var inspectorShown: Bool {
        didSet { UserDefaults.standard.set(inspectorShown, forKey: Pref.inspector) }
    }

    private var revision = 0
    private var renderTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var reloadObserver: NSObjectProtocol?

    init(fileURL: URL, text: String, extraThemes: [String]) {
        self.fileURL = fileURL
        self.extraThemes = extraThemes
        let defaults = UserDefaults.standard
        let initial = Deck(parsing: text)
        deck = initial
        wordCount = initial.wordCount
        editor = EditorController(text: text, language: .markdown)
        layout = Layout(rawValue: defaults.string(forKey: Pref.layout) ?? "") ?? .split
        previewMode = PreviewMode(rawValue: defaults.string(forKey: Pref.previewMode) ?? "") ?? .focus
        inspectorShown = defaults.bool(forKey: Pref.inspector)

        editor.deck = deck
        editor.themeNames = { [weak self] in ThemeCatalog.all.map(\.name) + (self?.workspaceThemeNames ?? []) }
        editor.onTextChange = { [weak self] text in self?.textChanged(text) }
        editor.onSelectionChange = { [weak self] offset in self?.caretChanged(to: offset) }

        reloadObserver = NotificationCenter.default.addObserver(
            forName: MarpEngine.didReloadNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.invalidatePreview() }
        }

        compile()
    }

    deinit {
        if let reloadObserver { NotificationCenter.default.removeObserver(reloadObserver) }
    }

    // MARK: Derived

    var slideCount: Int { deck.slideCount }
    var activeSlideModel: Slide? { deck.slides[safe: activeSlide] }
    var aspect: Double { render?.aspect ?? 16 / 9 }
    var title: String { fileURL.deletingPathExtension().lastPathComponent }

    func svg(for index: Int) -> String? { render?.slides[safe: index] }
    func notes(for index: Int) -> [String] { render?.notes[safe: index] ?? [] }

    /// The slide grid instead of one slide, as a toggle.
    var showsGrid: Bool {
        get { previewMode == .grid }
        set { previewMode = newValue ? .grid : .focus }
    }

    /// Whether the active slide has class `name`, as a toggle.
    func classToggle(_ name: String) -> Binding<Bool> {
        Binding(
            get: { self.activeSlideModel?.classes.contains(name) ?? false },
            set: { _ in self.toggleClass(name) }
        )
    }

    // MARK: Text flow

    private func textChanged(_ text: String) {
        invalidatePreview()
        deck = Deck(parsing: text)
        editor.deck = deck
        caretMoved(to: editor.caretOffset)
        scheduleSave(text)
    }

    private var caretCoalescePending = false
    private var latestCaretOffset = 0

    /// Coalesces a burst of selection notifications (TextKit 2 can emit many
    /// during one layout pass) into a single state update per run-loop tick.
    private func caretChanged(to offset: Int) {
        latestCaretOffset = offset
        guard !caretCoalescePending else { return }
        caretCoalescePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.caretCoalescePending = false
            self.caretMoved(to: self.latestCaretOffset)
        }
    }

    private func caretMoved(to offset: Int) {
        let line = deck.lineIndex(atOffset: offset)
        let slide = deck.slideIndex(atLine: line)
        if line != cursorLine { cursorLine = line }
        if slide != activeSlide {
            activeSlide = slide
            editor.activeSlide = slide
            if !needsCompile { previewIndex = min(slide, max(0, previewCount - 1)) }
        }
    }

    // MARK: Manual preview

    var previewCount: Int { render?.slides.count ?? 0 }

    // After an edit even the slide numbers and source line mappings may be stale.
    func selectPreviewSlide(_ index: Int) {
        guard (0..<previewCount).contains(index) else { return }
        previewIndex = index
        if !needsCompile { selectSlide(index) }
    }

    private func invalidatePreview() {
        revision += 1
        if !needsCompile { needsCompile = true }
    }

    /// Keep the last successful snapshot visible while compiling. Edits during
    /// compilation belong to the next request, even if autosave already ran.
    func compile() {
        renderTask?.cancel()
        let source = deck.source
        let themes = extraThemes
        let requested = revision
        let index = activeSlide
        isRendering = true
        renderError = nil
        renderTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let result = try await MarpEngine.shared.render(source, extraThemes: themes)
                guard !Task.isCancelled, let self else { return }
                self.render = result
                self.needsCompile = requested != self.revision
                let target = self.needsCompile ? index : self.activeSlide
                self.previewIndex = min(target, max(0, result.slides.count - 1))
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.renderError = error.localizedDescription
                Diag.log("render failed: \(error)")
            }
            self?.isRendering = false
        }
    }

    func preparePresentation() async -> Bool {
        if needsCompile && !isRendering { compile() }
        await renderTask?.value
        return !needsCompile && !isRendering && previewCount > 0
    }

    // MARK: Saving

    private func scheduleSave(_ text: String) {
        if !isDirty { isDirty = true }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            self.saveNow(text)
            // Count once after the typing burst, away from the UI thread.
            let snapshot = self.deck
            let count = await Task.detached(priority: .utility) { snapshot.wordCount }.value
            if !Task.isCancelled && count != self.wordCount { self.wordCount = count }
        }
    }

    func saveNow(_ text: String? = nil) {
        let text = text ?? editor.text
        do {
            try fileURL.writeText(text)
            isDirty = false
        } catch {
            Diag.log("save failed: \(error)")
        }
    }

    // MARK: Navigation

    func selectSlide(_ index: Int, focusEditor: Bool = false, caret: Caret = .start) {
        guard deck.slides.indices.contains(index) else { return }
        if index == activeSlide, !focusEditor, deck.slideIndex(atOffset: editor.caretOffset) == index {
            return
        }
        let slide = deck.slides[index]
        let offset = caret == .start ? slide.trimmedRange.location : NSMaxRange(slide.trimmedRange)
        activeSlide = index
        editor.activeSlide = index
        if !needsCompile && index < previewCount { previewIndex = index }
        editor.moveCaret(to: offset, focus: focusEditor)
    }

    func goToLine(_ line: Int) {
        editor.moveCaret(to: deck.offset(ofLine: line), focus: true)
    }

    func nextSlide() { selectSlide(activeSlide + 1) }
    func previousSlide() { selectSlide(activeSlide - 1) }

    // MARK: Mutations

    /// Runs a pure transform against the current deck and applies the edits
    /// as one undo step named `name`.
    @discardableResult
    func apply(_ name: String, _ transform: (Deck) -> [Edit]) -> Bool {
        let edits = transform(deck)
        guard !edits.isEmpty else { return false }
        editor.apply(edits, actionName: name)
        return true
    }

    func insertSlide() {
        let index = activeSlide + 1
        apply(String(localized: "New Slide")) { Transforms.insertSlide($0, at: index) }
        selectSlide(min(index, slideCount - 1), focusEditor: true, caret: .end)
    }

    func duplicateSlide() {
        let index = activeSlide
        apply(String(localized: "Duplicate Slide")) { Transforms.duplicateSlide($0, index) }
        selectSlide(index + 1)
    }

    func deleteSlide(_ index: Int? = nil) {
        let index = index ?? activeSlide
        apply(String(localized: "Delete Slide")) { Transforms.deleteSlide($0, index) }
        selectSlide(min(index, slideCount - 1))
    }

    func moveSlide(by delta: Int) {
        moveSlide(from: activeSlide, to: activeSlide + delta)
    }

    func moveSlide(from: Int, to: Int) {
        guard deck.slides.indices.contains(to), from != to else { return }
        apply(String(localized: "Move Slide")) { Transforms.moveSlide($0, from: from, to: to) }
        selectSlide(to)
    }

    func toggleClass(_ name: String) {
        let index = activeSlide
        apply(String(localized: "Toggle \(name)")) { Transforms.toggleClass($0, slide: index, name: name) }
    }

    func setSlideDirective(_ key: String, _ value: String?) {
        let index = activeSlide
        apply(value == nil ? String(localized: "Remove \(key)") : String(localized: "Set \(key)")) { Transforms.setSlideDirective($0, slide: index, key: key, value: value) }
    }

    func setGlobalDirective(_ key: String, _ value: String?) {
        apply(String(localized: "Set \(key)")) { Transforms.setGlobalDirective($0, key: key, value: value) }
    }

    func insertSnippet(_ snippet: Snippet) {
        editor.insertAtCaret(snippet.text, actionName: String(localized: "Insert \(snippet.title)"))
    }

    /// Toggles a Marp `<!-- … -->` comment on the selection, or the current line
    /// when there is no selection (VSCode's ⌘/). Marp shows such comments as
    /// presenter notes.
    func toggleComment() {
        editor.toggleComment()
    }

    /// Bold / italic the selection or the word at the caret (⌘B / ⌘I).
    func toggleBold() { editor.toggleInlineWrap("**", actionName: String(localized: "Bold")) }
    func toggleItalic() { editor.toggleInlineWrap("*", actionName: String(localized: "Italic")) }
}

extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
