import SwiftUI
import UniformTypeIdentifiers
import EdiCore

/// A window's workspace: a folder holding deck markdown, theme CSS, and images.
/// Owns the active deck's `DeckSession`, the file tree, the workspace themes,
/// and the per-file editors behind the editor pane's "current file".
@MainActor
final class Workspace: ObservableObject {
    struct ThemeFile: Identifiable, Hashable {
        let name: String
        let url: URL
        var id: URL { url }
    }

    enum SidebarMode: String { case slides, files }

    let ref: WorkspaceRef
    let root: URL
    private let scoped: Bool

    @Published private(set) var deck: DeckSession
    @Published private(set) var deckURL: URL
    @Published private(set) var currentFileURL: URL
    @Published private(set) var themeFiles: [ThemeFile]
    @Published private(set) var decks: [URL]
    /// Pressed the brush with a built-in theme: show the create-theme prompt.
    @Published var showThemePrompt = false
    /// Starts in the mode last picked (saved by `showSidebar`).
    @Published var sidebarMode = SidebarMode(rawValue: UserDefaults.standard.string(forKey: Pref.sidebarMode) ?? "") ?? .slides
    /// Bumped to make the file explorer re-read the directory.
    @Published private(set) var treeVersion = 0

    @Published var expandedFolders: Set<URL> = []
    @Published var fileTransferError: String?

    // Updated with the file tree. Typing a path never enumerates the disk.
    private var imageURLs: [URL] = []
    private var editors: [URL: EditorController] = [:]
    private var saveTasks: [URL: Task<Void, Never>] = [:]
    private var terminateObserver: NSObjectProtocol?

    init?(ref: WorkspaceRef) {
        guard let root = ref.resolve() else { return nil }
        self.ref = ref
        self.root = root
        scoped = root.startAccessingSecurityScopedResource()

        let files = Workspace.allFiles(in: root)
        let decks = files.filter(\.isMarkdownFile)
        let deckURL: URL
        if let first = decks.first {
            deckURL = first
        } else {
            deckURL = root.appendingPathComponent("deck.md")
            try? deckURL.writeText(Templates.blank(theme: "default"))
        }
        let themes = Workspace.findThemes(in: root)
        self.decks = decks.isEmpty ? [deckURL] : decks
        imageURLs = files.filter { FileNode(url: $0, isDirectory: false).isImage }
        self.deckURL = deckURL
        self.currentFileURL = deckURL
        self.themeFiles = themes

        deck = Self.loadDeck(deckURL, themes: themes.map { $0.url.readText() }, root: root)
        adopt(deck.editor, for: deckURL)
        RecentWorkspaces.add(ref)
        // Flush pending autosaves on quit (and on relaunch for a language change).
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveAll() }
        }
    }

    deinit {
        if let terminateObserver { NotificationCenter.default.removeObserver(terminateObserver) }
        if scoped { root.stopAccessingSecurityScopedResource() }
    }

    // MARK: Files & editors

    var rootNode: FileNode { FileNode(url: root, isDirectory: true) }

    /// The editor shown in the editor pane for the current file.
    var currentEditor: EditorController? {
        currentFileURL == deckURL ? deck.editor : editors[currentFileURL]
    }

    var currentIsMarkdown: Bool { currentFileURL == deckURL }

    func open(_ url: URL) {
        showThemePrompt = false
        if url.isMarkdownFile {
            setActiveDeck(url)
        } else if FileNode(url: url).isTextEditable {
            ensureEditor(for: url)
            currentFileURL = url
        } else {
            // Non-text (e.g. an image): reveal it rather than opening in the editor.
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    private func ensureEditor(for url: URL) {
        guard editors[url] == nil else { return }
        let language: EditorController.Language = url.isCSSFile ? .css : (url.isMarkdownFile ? .markdown : .plain)
        let editor = EditorController(text: url.readText(), language: language)
        adopt(editor, for: url)
    }

    /// Tracks `editor` as the one for `url`, saving the workspace on `:w`.
    private func adopt(_ editor: EditorController, for url: URL) {
        if editor !== deck.editor {
            editor.onTextChange = { [weak self] text in self?.fileEdited(url, text, isCSS: url.isCSSFile) }
        }
        editor.imagePaths = { [weak self] in
            self?.imageURLs.map { Workspace.relativePath(from: url.deletingLastPathComponent(), to: $0) } ?? []
        }
        editors[url] = editor
        editor.onSave = { [weak self] in self?.saveAndCompile() }
    }

    private static func loadDeck(_ url: URL, themes: [String], root: URL) -> DeckSession {
        let session = DeckSession(fileURL: url, text: url.readText(), extraThemes: themes)
        session.assetRoot = root
        return session
    }

    private func setActiveDeck(_ url: URL) {
        if url == deckURL { currentFileURL = url; return }
        let newDeck = Self.loadDeck(url, themes: currentThemeCSS(), root: root)
        editors[deckURL] = nil
        deck = newDeck
        deckURL = url
        currentFileURL = url
        adopt(newDeck.editor, for: url)
    }

    private func fileEdited(_ url: URL, _ text: String, isCSS: Bool) {
        scheduleSave(url, text)
        if isCSS {
            // Keep unsaved CSS available for the next compile.
            deck.extraThemes = currentThemeCSS()
        }
    }

    private func scheduleSave(_ url: URL, _ text: String) {
        saveTasks[url]?.cancel()
        saveTasks[url] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            try? url.writeText(text)
            self?.saveTasks[url] = nil
        }
    }

    /// Only an explicit save (⌘S or Vim :w) refreshes the preview.
    func saveAndCompile() {
        saveAll()
        deck.compile()
    }

    /// Writes every open file immediately (⌘S, app termination).
    func saveAll() {
        deck.saveNow()
        for (url, editor) in editors where url != deckURL {
            try? url.writeText(editor.text)
        }
    }

    /// Switches the sidebar and remembers the choice.
    func showSidebar(_ mode: SidebarMode) {
        sidebarMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: Pref.sidebarMode)
    }

    // MARK: Editor-pane shortcuts (</> and brush)

    var isShowingDeck: Bool { !showThemePrompt && currentFileURL == deckURL }
    var isShowingTheme: Bool { !showThemePrompt && currentFileURL == activeThemeFile?.url }
    var activeThemeFile: ThemeFile? { themeFiles.first { $0.name == deck.deck.theme } }

    func showDeckFile() { open(deckURL) }

    func showThemeFile() {
        if let tf = activeThemeFile {
            open(tf.url)
        } else {
            showThemePrompt = true
        }
    }

    /// Creates `<theme>-custom.css` seeded from the deck's current built-in
    /// theme, points the deck at it, and opens it for editing.
    func createCustomTheme() {
        let builtin = deck.deck.theme
        let name = uniqueThemeName(baseName: builtin == "default" ? "custom" : "\(builtin)-custom")
        let url = root.appendingPathComponent("\(name).css")
        let css = """
        /* @theme \(name) */

        @import '\(builtin)';

        /* \(String(localized: "Write your \(name) custom styles here.")) */
        section {

        }
        """
        try? url.writeText(css)
        refreshThemes()
        deck.setGlobalDirective("theme", name)
        open(url)
    }

    func refreshThemes() {
        themeFiles = Workspace.findThemes(in: root)
        deck.extraThemes = currentThemeCSS()
        bumpTree()
    }

    private func currentThemeCSS() -> [String] {
        themeFiles.map { tf in
            editors[tf.url]?.text ?? tf.url.readText()
        }
    }

    private func uniqueThemeName(baseName: String) -> String {
        let existing = Set(themeFiles.map(\.name))
        func taken(_ name: String) -> Bool {
            existing.contains(name) || FileManager.default.fileExists(atPath: root.appendingPathComponent("\(name).css").path)
        }
        if !taken(baseName) { return baseName }
        var i = 2
        while taken("\(baseName)-\(i)") { i += 1 }
        return "\(baseName)-\(i)"
    }

    // MARK: Assets

    /// Images copied in by drag/paste/picker land here, beside the deck.
    static let assetsFolder = "assets"

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// Copies an external image into the workspace (or references one already
    /// inside it), then inserts an image tag at the deck's caret. The markdown
    /// stays the single source of truth; the preview serves the file by path.
    @discardableResult
    func insertImage(from sourceURL: URL) -> Bool {
        guard FileNode(url: sourceURL, isDirectory: false).isImage else { return false }
        let accessing = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }

        let target: URL
        if sourceURL.isInside(root) {
            target = sourceURL // already in the workspace: reference it in place
        } else {
            guard let dir = assetsDirectory() else { return false }
            let dest = uniqueFile(in: dir, base: sourceURL.deletingPathExtension().lastPathComponent,
                                  ext: sourceURL.pathExtension)
            guard (try? FileManager.default.copyItem(at: sourceURL, to: dest)) != nil else { return false }
            target = dest
        }
        insertImageTag(for: target)
        return true
    }

    /// Writes raw image data (a paste, or a drag from another app) into the
    /// assets folder and inserts an image tag at the deck's caret.
    @discardableResult
    func insertImage(data: Data, fileExtension ext: String) -> Bool {
        guard !data.isEmpty, let dir = assetsDirectory() else { return false }
        let stamp = Self.stampFormatter.string(from: Date())
        let dest = uniqueFile(in: dir, base: "image-\(stamp)", ext: ext.isEmpty ? "png" : ext)
        guard (try? data.write(to: dest)) != nil else { return false }
        insertImageTag(for: dest)
        return true
    }

    /// Opens a picker to choose one or more images to import.
    func importImagesViaPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose images to add to the deck")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { insertImage(from: url) }
    }

    private func assetsDirectory() -> URL? {
        let dir = root.appendingPathComponent(Self.assetsFolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue ? dir : nil
    }

    private func uniqueFile(in dir: URL, base: String, ext: String) -> URL {
        let fm = FileManager.default
        let safeBase = base.isEmpty ? "image" : base
        let suffix = ext.isEmpty ? "" : ".\(ext.lowercased())"
        var candidate = dir.appendingPathComponent(safeBase + suffix)
        var n = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(safeBase)-\(n)\(suffix)")
            n += 1
        }
        return candidate
    }

    /// Inserts `![](path)` at the deck's caret, showing the deck first so the
    /// edit is visible, and refreshes the tree for any newly copied file.
    private func insertImageTag(for assetURL: URL) {
        showDeckFile()
        let rel = Workspace.relativePath(from: deckURL.deletingLastPathComponent(), to: assetURL)
        deck.editor.insertAtCaret("![](\(rel))", actionName: String(localized: "Insert Image"))
        bumpTree()
    }

    /// A forward-slash path from `base` (a folder) to `target`, as markdown wants.
    static func relativePath(from base: URL, to target: URL) -> String {
        let baseComps = base.standardizedFileURL.pathComponents
        let targetComps = target.standardizedFileURL.pathComponents
        var i = 0
        while i < baseComps.count, i < targetComps.count, baseComps[i] == targetComps[i] { i += 1 }
        let ups = Array(repeating: "..", count: baseComps.count - i)
        return (ups + targetComps[i...]).joined(separator: "/")
    }

    // MARK: Tree

    struct Entry: Identifiable {
        let node: FileNode
        let depth: Int
        var id: URL { node.url }
    }

    var visibleFiles: [Entry] {
        var entries: [Entry] = []
        func visit(_ folder: FileNode, depth: Int) {
            for node in folder.children ?? [] {
                entries.append(Entry(node: node, depth: depth))
                if node.isDirectory && expandedFolders.contains(node.url) {
                    visit(node, depth: depth + 1)
                }
            }
        }
        visit(rootNode, depth: 0)
        return entries
    }

    func toggleFolder(_ folder: URL) {
        if !expandedFolders.insert(folder).inserted { expandedFolders.remove(folder) }
    }

    private func destination(for source: URL, in folder: URL) throws -> URL {
        let base = root.resolvingSymlinksInPath()
        let target = folder.resolvingSymlinksInPath()
        guard source.isFileURL, folder.isFileURL,
              target.path == base.path || target.isInside(base),
              try target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
        else { throw CocoaError(.fileWriteNoPermission) }
        return folder.appendingPathComponent(source.lastPathComponent, isDirectory: false)
    }

    /// Finder drops are copies, even when Finder points into this workspace.
    func copyFiles(_ sources: [URL], into folder: URL) async {
        var failures: [String] = []
        var copied = false
        for source in sources {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            do {
                let dest = try destination(for: source, in: folder)
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.copyItem(at: source, to: dest)
                }.value
                copied = true
            } catch {
                failures.append("\(source.lastPathComponent) — \(error.localizedDescription)")
            }
        }
        if copied { revealTransfer(in: folder) }
        if !failures.isEmpty { fileTransferError = failures.joined(separator: "\n") }
    }

    /// Keep the editor, caret and undo history. A pending deck save reads
    /// deck.fileURL at execution time, but other editors capture their URL.
    func moveFile(_ source: URL, into folder: URL) throws {
        guard source.isInside(root), source.resolvingSymlinksInPath().isInside(root.resolvingSymlinksInPath())
        else { throw CocoaError(.fileWriteNoPermission) }
        let dest = try destination(for: source, in: folder)
        guard source.standardizedFileURL != dest.standardizedFileURL else { return }
        try FileManager.default.moveItem(at: source, to: dest)
        if source == deckURL {
            deck.fileURL = dest
            deckURL = dest
        }
        if currentFileURL == source { currentFileURL = dest }
        if let editor = editors.removeValue(forKey: source) {
            adopt(editor, for: dest)
            if let pending = saveTasks.removeValue(forKey: source) {
                pending.cancel()
                scheduleSave(dest, editor.text)
            }
        }
        revealTransfer(in: folder)
    }

    private func revealTransfer(in folder: URL) {
        if folder != root { expandedFolders.insert(folder) }
        refreshThemes()
    }

    func bumpTree() {
        let files = Workspace.allFiles(in: root)
        decks = files.filter(\.isMarkdownFile)
        imageURLs = files.filter { FileNode(url: $0, isDirectory: false).isImage }
        treeVersion += 1
    }

    // MARK: Scanning

    private static func findThemes(in root: URL) -> [ThemeFile] {
        allFiles(in: root)
            .filter(\.isCSSFile)
            .compactMap { url in themeName(in: url.readText()).map { ThemeFile(name: $0, url: url) } }
    }

    /// Folder names that never hold deck content and would only slow the scan.
    nonisolated private static let ignoredDirectories: Set<String> = [
        "node_modules", ".git", ".build", "build", "DerivedData", ".next", "dist", "out", ".venv",
    ]

    /// Every regular file in the workspace, recursively, depth-first and sorted
    /// by path so decks and themes in subfolders are found too.
    nonisolated private static func allFiles(in root: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true {
                if ignoredDirectories.contains(url.lastPathComponent) { enumerator.skipDescendants() }
            } else if values?.isRegularFile == true {
                files.append(url)
            }
        }
        // Shallower paths first (so a root deck opens before a subfolder one),
        // then alphabetically.
        return files.sorted { a, b in
            let da = a.pathComponents.count, db = b.pathComponents.count
            if da != db { return da < db }
            return a.path.localizedStandardCompare(b.path) == .orderedAscending
        }
    }

    /// Theme CSS found recursively under a folder, for the headless export,
    /// which has no `Workspace`. Uses the in-app scan, so a theme in a
    /// subfolder (e.g. `themes/`) is included rather than dropped.
    nonisolated static func themeCSS(in root: URL) -> [String] {
        allFiles(in: root).filter(\.isCSSFile).map { $0.readText() }.filter { themeName(in: $0) != nil }
    }

    nonisolated static func themeName(in css: String) -> String? {
        guard let r = css.range(of: #"/\*\s*@theme\s+([A-Za-z0-9_-]+)"#, options: .regularExpression) else { return nil }
        let frag = String(css[r])
        return frag.range(of: #"[A-Za-z0-9_-]+$"#, options: .regularExpression).map { String(frag[$0]) }
    }
}
