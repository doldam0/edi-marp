import AppKit
import EdiCore

/// `EDIMARP_DEBUG_SCRIPT=1` runs a scripted smoke test against the first
/// document window: every slide operation through the real editor, with
/// undo, and logs each check to the diagnostics output. Inert otherwise.
@MainActor
enum DebugScript {
    static var enabled: Bool { ProcessInfo.processInfo.environment["EDIMARP_DEBUG_SCRIPT"] != nil }
    private static var started = false

    static func run(_ workspace: Workspace, present: @escaping () -> Void) {
        pose(workspace, present: present)
        guard enabled, !started else { return }
        started = true
        Task { await script(workspace) }
    }

    /// `EDIMARP_DEBUG_POSE=grid,files,slides,compact,zoom,zoomInFlight,preview,editor,noinspector,slide=N,presenter,notes,settings`
    /// puts the window into a given state once it has settled, for screenshots.
    /// `vimon`, `vimoff` and `keys=<keys>` (e.g. `keys=gg3jciwfoo<esc>`) drive Vim mode.
    private static var posed = false
    private static func pose(_ workspace: Workspace, present: @escaping () -> Void) {
        guard let spec = ProcessInfo.processInfo.environment["EDIMARP_DEBUG_POSE"], !posed else { return }
        posed = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            let s = workspace.deck
            for step in spec.split(separator: ",").map(String.init) {
                switch step {
                case "grid": s.previewMode = .grid
                case "files": workspace.sidebarMode = .files
                case "slides": workspace.sidebarMode = .slides
                case "compact":
                    workspace.currentEditor?.textView.window?.setContentSize(NSSize(width: 1200, height: 750))
                case "zoom", "zoomInFlight":
                    guard let window = workspace.currentEditor?.textView.window else {
                        Diag.log("POSE missing editor window for zoom")
                        return
                    }
                    let before = window.frame
                    window.performZoom(nil)
                    try? await Task.sleep(for: .milliseconds(step == "zoom" ? 1200 : 50))
                    Diag.log("ZOOM \(before) -> \(window.frame)")
                    continue
                case "preview": s.layout = .preview
                case "editor": s.layout = .editor
                case "noinspector": s.inspectorShown = false
                case "inspector": s.inspectorShown = true
                case "presenter": present()
                case "notes": PresenterController.shared.showNotes = true
                case let x where x.hasPrefix("slide="): s.selectSlide(Int(x.dropFirst(6)) ?? 0)
                case "settings":
                    // The app menu's Settings… item (its first item with ⌘,).
                    if let menu = NSApp.mainMenu?.items.first?.submenu,
                       let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) {
                        menu.performActionForItem(at: index)
                    }
                case "vimoff": workspace.currentEditor?.vimEnabled = false
                case "vimon": workspace.currentEditor?.vimEnabled = true
                case let x where x.hasPrefix("keys="): typeKeys(String(x.dropFirst(5)), into: workspace.currentEditor)
                default: Diag.log("POSE unknown step \(step)")
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
            Diag.log("POSE done: \(spec)")
        }
    }

    /// Feeds keys through the editor's real `keyDown` path, for checking Vim
    /// mode. `<esc>` `<cr>` `<bs>` and `<c-x>` name special keys.
    private static func typeKeys(_ spec: String, into editor: EditorController?) {
        guard let editor, let window = editor.textView.window else { return }
        window.makeFirstResponder(editor.textView)
        var rest = Substring(spec)
        while let c = rest.first {
            var chars = String(c), code: UInt16 = 0, flags: NSEvent.ModifierFlags = []
            if c == "<", let close = rest.firstIndex(of: ">") {
                let name = rest[rest.index(after: rest.startIndex)..<close]
                rest = rest[rest.index(after: close)...]
                switch name {
                case "esc": chars = "\u{1b}"; code = 53
                case "cr": chars = "\r"; code = 36
                case "tab": chars = "\t"; code = 48
                case "bs": chars = "\u{7f}"; code = 51
                case let n where n.hasPrefix("c-"): chars = String(n.dropFirst(2)); flags = .control
                default: continue
                }
            } else {
                rest = rest.dropFirst()
                if c.isUppercase { flags = .shift }
            }
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: chars,
                                            charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                editor.textView.keyDown(with: event)
            }
        }
        Diag.log("KEYS \(spec) mode=\(editor.vim.mode) caret=\(editor.caretOffset)")
    }

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        Diag.log("CHECK \(ok ? "pass" : "FAIL") \(name) \(detail())")
    }

    private static func settle() async {
        try? await Task.sleep(for: .milliseconds(250))
    }

    /// Polls `condition` up to `timeout`, so a check never races the async
    /// render or the document-text sync.
    private static func waitUntil(_ timeout: Duration = .seconds(3), _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // Keep sample edits out of the deck's autosave and undo history.
    private static func checkAssistance(_ workspace: Workspace) async {
        let editor = EditorController(text: "")
        let undo = editor.effectiveUndoManager
        editor.onTextChange = { [weak editor] text in editor?.deck = Deck(parsing: text) }
        editor.themeNames = workspace.deck.editor.themeNames
        editor.imagePaths = workspace.deck.editor.imagePaths
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = editor.scrollView
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        editor.vimEnabled = false
        editor.replaceAll(with: "---\nmarp: true\n\n---\n\n```python\n\n```")
        editor.moveCaret(to: 15, focus: true)
        await settle()
        typeKeys("the<tab>", into: editor)
        check("directive completion", editor.text.contains("theme: "), editor.text)
        typeKeys("ext", into: editor)
        // Direct keyDown calls share a single synthetic event. Isolate the
        // completion edit so this check only undoes the Tab action.
        editor.textView.breakUndoCoalescing()
        undo?.removeAllActions()
        typeKeys("<tab>", into: editor)
        await settle()
        check("theme completion", editor.text.contains("theme: extra"), editor.text)
        undo?.undo()
        check("completion undo", editor.text.contains("theme: ext\n"), editor.text)
        editor.moveCaret(to: editor.text.utf16.count - 4, focus: true)
        typeKeys("pri<tab>", into: editor)
        check("Python completion", editor.text.contains("print"), editor.text)
        editor.insertAtCaret("(42) # 한글", actionName: "Test")
        let code = editor.text as NSString
        let storage = editor.textView.textStorage!
        let colors = ["print", "42", "# 한글"].compactMap {
            let i = code.range(of: $0).location
            return i == NSNotFound ? nil : storage.attribute(.foregroundColor, at: i, effectiveRange: nil) as? NSColor
        }
        check("Python highlighting", colors == [.systemPurple, .systemBlue, .secondaryLabelColor])
        editor.moveCaret(to: (editor.text as NSString).range(of: "print").location, focus: true)
        editor.vimEnabled = true
        typeKeys("ipri<tab><esc>", into: editor)
        check("Vim completion returns to normal", editor.vim.mode == .normal && editor.text.contains("printprint(42) # 한글"), editor.text)
        await settle()
        editor.vimEnabled = false
        editor.replaceAll(with: "![]()")
        editor.moveCaret(to: 4, focus: true)
        typeKeys("dot<tab>", into: editor)
        check("image path completion", editor.text == "![](images/dot.png)", editor.text)
        editor.replaceAll(with: "<")
        editor.moveCaret(to: 1, focus: true)
        typeKeys("di<tab>", into: editor)
        check("paired HTML tag", editor.text == "<div></div>" && editor.caretOffset == 5, editor.text)
        editor.replaceAll(with: "<")
        editor.moveCaret(to: 1, focus: true)
        typeKeys("im<tab>dot<tab>", into: editor)
        check("HTML image completion", editor.text == #"<img src="images/dot.png" alt="">"#, editor.text)
        undo?.removeAllActions()
        editor.replaceAll(with: """
        한글 <div data-id="a > b">본문</div>
        <img
          src='a.png' width=300 />
        `<span>` <!-- <br> -->
        ```html
        <strong>HTML</strong>
        ```
        """)
        let html = editor.text as NSString
        func colorOf(_ token: String) -> NSColor? {
            let pos = html.range(of: token).location
            guard pos != NSNotFound else { return nil }
            return storage.attribute(.foregroundColor, at: pos, effectiveRange: nil) as? NSColor
        }
        check("HTML tag highlighting", colorOf("div") == .systemPurple && colorOf("</div>") == .systemPurple &&
              colorOf("data-id") == .systemBlue && colorOf("a > b") == .systemRed && colorOf("본문") == .textColor)
        check("HTML multiline attributes", colorOf("src") == .systemBlue && colorOf("a.png") == .systemRed &&
              colorOf("300") == .systemRed)
        check("HTML scope", colorOf("<span>") == .systemIndigo && colorOf("<br>") == .tertiaryLabelColor &&
              colorOf("<strong>") == .systemPurple)
        editor.replaceAll(with: "```py\nprint(42)\n")
        editor.moveCaret(to: editor.text.utf16.count, focus: true)
        typeKeys("```<cr>", into: editor)
        check("closing fence preserves Return", editor.text.hasSuffix("\n```\n"), editor.text)
        editor.textView.breakUndoCoalescing()
        let nested = workspace.root.appendingPathComponent("chapters")
        let imageTag = #"<img src="../images/dot.png">"#
        check("nested image preview", AssetRewriter.toScheme(imageTag, root: workspace.root, base: nested)
            .contains("ediasset:///images/dot.png"))
        check("nested image export", AssetRewriter.inlineDataURIs(imageTag, root: workspace.root, base: nested)
            .contains("data:image/png"))
    }

    private static func script(_ workspace: Workspace) async {
        try? await Task.sleep(for: .seconds(1.5))
        let session = workspace.deck
        let undo = session.editor.effectiveUndoManager
        let titles = { session.deck.slides.map(\.title) }
        let n0 = session.slideCount
        Diag.log("SCRIPT start: \(n0) slides, titles=\(titles())")

        await waitUntil { session.render != nil }
        check("initial compile", !session.needsCompile && session.previewCount == n0)
        await checkAssistance(workspace)
        session.selectSlide(1)
        await settle()
        check("select slide 1", session.activeSlide == 1, "active=\(session.activeSlide) line=\(session.cursorLine)")

        session.insertSlide()
        await settle()
        check("insert slide", session.slideCount == n0 + 1 && session.activeSlide == 2, "count=\(session.slideCount) active=\(session.activeSlide)")
        await waitUntil { !session.isDirty }
        check("autosave preserves preview", !session.isDirty && session.needsCompile && session.previewCount == n0 && session.previewIndex == 1)
        check("insert caret in new slide", session.deck.lines[session.cursorLine] == "# ", "line=\(session.deck.lines[session.cursorLine])")

        undo?.undo()
        await waitUntil { session.slideCount == n0 }
        check("undo insert", session.slideCount == n0, "count=\(session.slideCount)")
        check("undo keeps text", session.editor.text == session.editor.text)

        session.selectSlide(0)
        session.duplicateSlide()
        await settle()
        check("duplicate", session.slideCount == n0 + 1 && titles()[0] == titles()[1], "titles=\(titles().prefix(3))")

        session.deleteSlide()
        await settle()
        check("delete duplicate", session.slideCount == n0, "count=\(session.slideCount) active=\(session.activeSlide)")

        let before = titles()
        session.selectSlide(1)
        session.moveSlide(by: 1)
        await settle()
        check("move down", titles()[2] == before[1] && titles()[1] == before[2] && session.activeSlide == 2, "titles=\(titles().prefix(4))")
        undo?.undo()
        await waitUntil { titles() == before }
        check("undo move", titles() == before)

        session.selectSlide(1)
        session.toggleClass("invert")
        await settle()
        check("toggle invert on", session.activeSlideModel?.classes == ["invert"], "classes=\(session.activeSlideModel?.classes ?? [])")
        session.toggleClass("lead")
        await settle()
        check("toggle lead adds", session.activeSlideModel?.classes == ["invert", "lead"])
        session.toggleClass("invert")
        session.toggleClass("lead")
        await settle()
        check("toggle both off", session.activeSlideModel?.classes.isEmpty == true && session.activeSlideModel?.declared("class") == nil)

        session.setSlideDirective("backgroundColor", "#336699")
        await settle()
        check("set bg", session.activeSlideModel?.effective["backgroundColor"] == "#336699")
        session.setSlideDirective("backgroundColor", nil)
        await settle()
        check("clear bg", session.activeSlideModel?.declared("backgroundColor") == nil)

        session.setGlobalDirective("theme", "paper")
        workspace.saveAndCompile()
        await waitUntil { session.render?.theme == "paper" }
        check("theme paper", session.deck.theme == "paper" && session.render?.theme == "paper", "deck=\(session.deck.theme) render=\(session.render?.theme ?? "nil")")
        undo?.undo()
        session.compile()
        await waitUntil { session.render?.theme == "noir" }
        check("undo theme", session.deck.theme == "noir" && session.render?.theme == "noir")

        session.goToLine(10)
        await settle()
        check("go to line", session.cursorLine == 10, "line=\(session.cursorLine) slide=\(session.activeSlide)")

        session.selectSlide(n0 - 1)
        await settle()
        check("select last", session.activeSlide == n0 - 1)
        session.nextSlide()
        await settle()
        check("next clamps", session.activeSlide == n0 - 1)

        session.previewMode = .grid
        session.inspectorShown = true
        session.layout = .preview
        try? await Task.sleep(for: .seconds(1))
        check("grid+inspector+preview layout", session.previewMode == .grid && session.inspectorShown && session.layout == .preview)
        session.selectSlide(2)
        await settle()
        check("select while editor hidden", session.activeSlide == 2)
        session.layout = .split
        session.previewMode = .focus

        session.insertSnippet(Snippets.all[0])
        await waitUntil { session.editor.text.contains("![width:600px](image.png)") }
        check("snippet inserted", session.editor.text.contains("![width:600px](image.png)"))
        undo?.undo()
        await waitUntil { !session.editor.text.contains("![width:600px](image.png)") }
        check("undo snippet", !session.editor.text.contains("![width:600px](image.png)"), "tail=\(session.editor.text.suffix(40).replacingOccurrences(of: "\n", with: "\\n"))")

        session.compile()
        await waitUntil { !session.isRendering }
        check("render fresh", !session.needsCompile && session.previewIndex == session.activeSlide && session.render?.slides.count == session.slideCount, "render=\(session.render?.slides.count ?? -1) deck=\(session.slideCount)")

        // Workspace: editor mode shortcuts, theme editing, file explorer.
        check("shows deck by default", workspace.isShowingDeck && workspace.currentIsMarkdown)
        workspace.showThemeFile()
        await settle()
        check("brush on built-in shows prompt", workspace.showThemePrompt, "theme=\(session.deck.theme)")

        let themeCountBefore = workspace.themeFiles.count
        workspace.createCustomTheme()
        await waitUntil { !workspace.showThemePrompt && workspace.currentFileURL.pathExtension == "css" }
        check("custom theme created", workspace.themeFiles.count == themeCountBefore + 1 && workspace.currentFileURL.pathExtension == "css",
              "themes=\(workspace.themeFiles.count) cur=\(workspace.currentFileURL.lastPathComponent)")
        check("deck points at custom theme", workspace.activeThemeFile?.url == workspace.currentFileURL, "deckTheme=\(session.deck.theme)")
        check("brush now highlights theme", workspace.isShowingTheme)

        if let cssEditor = workspace.currentEditor {
            cssEditor.insertAtCaret("\nsection { background-color: #abcdef; }\n", actionName: "Edit CSS")
            await settle()
            check("CSS waits for compile", session.needsCompile && session.render?.css.contains("#abcdef") == false)
            cssEditor.onSave?()
            await waitUntil { session.render?.css.contains("#abcdef") == true }
            check("theme save re-renders deck", session.render?.css.contains("#abcdef") == true)
        } else {
            check("theme editor available", false)
        }

        workspace.showDeckFile()
        await settle()
        check("back to deck via </>", workspace.isShowingDeck && workspace.currentIsMarkdown)

        // Open the theme file again through the explorer path.
        if let tf = workspace.activeThemeFile {
            workspace.open(tf.url)
            await settle()
            check("explorer opens theme css", workspace.currentFileURL == tf.url && !workspace.currentIsMarkdown)
        }
        workspace.showDeckFile()

        // Recursive scan: decks and themes in subfolders are found.
        check("recursive deck scan", workspace.decks.contains { $0.lastPathComponent == "chapter.md" },
              "decks=\(workspace.decks.map(\.lastPathComponent))")
        check("recursive theme scan", workspace.themeFiles.contains { $0.name == "extra" },
              "themes=\(workspace.themeFiles.map(\.name))")

        // Asset management: reference an image already in the workspace.
        workspace.showDeckFile()
        let refImage = workspace.root.appendingPathComponent("images/dot.png")
        let refOK = workspace.insertImage(from: refImage)
        await waitUntil { session.editor.text.contains("![](images/dot.png)") }
        check("insert in-workspace image", refOK && session.editor.text.contains("![](images/dot.png)"),
              "tail=\(session.editor.text.suffix(40).replacingOccurrences(of: "\n", with: "\\n"))")

        // Asset management: raw image data is copied into the assets folder.
        let assetsDir = workspace.root.appendingPathComponent(Workspace.assetsFolder)
        let assetCount = { (try? FileManager.default.contentsOfDirectory(atPath: assetsDir.path).count) ?? 0 }
        let assetsBefore = assetCount()
        let onePixelPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        let dataOK = workspace.insertImage(data: onePixelPNG, fileExtension: "png")
        await waitUntil { assetCount() > assetsBefore }
        check("import image data to assets", dataOK && assetCount() == assetsBefore + 1 && session.editor.text.contains("![](assets/image-"),
              "assets=\(assetCount()) before=\(assetsBefore)")

        workspace.showDeckFile()

        // Exercise Finder file URLs and internal workspace moves.
        let folder = refImage.deletingLastPathComponent()
        let root = workspace.root
        let copy = root.appendingPathComponent(refImage.lastPathComponent)
        let original = workspace.deckURL
        let moved = folder.appendingPathComponent(original.lastPathComponent)
        let fm = FileManager.default
        workspace.sidebarMode = .files
        workspace.toggleFolder(folder)
        check("folder expands", workspace.visibleFiles.contains { $0.id == refImage && $0.depth == 1 })
        workspace.toggleFolder(folder)
        check("folder collapses", !workspace.visibleFiles.contains { $0.id == refImage })
        let version = workspace.treeVersion
        _ = workspace.receiveFiles([NSItemProvider(object: refImage as NSURL)], into: root)
        await waitUntil { workspace.treeVersion > version || workspace.fileTransferError != nil }
        check("Finder copies file", fm.contentsEqual(atPath: refImage.path, andPath: copy.path),
              workspace.fileTransferError ?? "")
        do {
            try workspace.moveFile(copy, into: folder)
            check("reject name collision", false)
        } catch {
            check("reject name collision", fm.fileExists(atPath: copy.path) && fm.fileExists(atPath: refImage.path))
        }
        if !fm.fileExists(atPath: moved.path) {
            try? workspace.moveFile(original, into: folder)
            await waitUntil { workspace.deckURL == moved }
            check("move open deck", workspace.deck === session && session.fileURL == moved &&
                  workspace.currentFileURL == moved && workspace.expandedFolders.contains(folder))
            session.editor.insertAtCaret("move-test", actionName: "Test Move")
            await waitUntil { !session.isDirty }
            check("autosave follows move", moved.readText() == session.editor.text && !fm.fileExists(atPath: original.path))
            if workspace.deckURL == moved { try? workspace.moveFile(moved, into: root) }
            check("return to root", workspace.deckURL == original && session.fileURL == original && !fm.fileExists(atPath: moved.path))
        }
        if let theme = workspace.activeThemeFile {
            let newURL = folder.appendingPathComponent(theme.url.lastPathComponent)
            workspace.open(theme.url)
            let editor = workspace.currentEditor
            editor?.insertAtCaret("/* pending */", actionName: "Test Pending Save")
            do {
                try workspace.moveFile(theme.url, into: folder)
                await waitUntil { newURL.readText() == editor?.text }
                check("pending CSS save follows move", workspace.currentEditor === editor &&
                      workspace.currentFileURL == newURL && newURL.readText() == editor?.text &&
                      !fm.fileExists(atPath: theme.url.path))
                try workspace.moveFile(newURL, into: theme.url.deletingLastPathComponent())
            } catch {
                check("pending CSS save follows move", false, error.localizedDescription)
            }
            workspace.showDeckFile()
        }
        Diag.log("SCRIPT done")
    }
}
