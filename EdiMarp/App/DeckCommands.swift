import SwiftUI

/// Menu bar. Items route to the focused window's workspace / active deck.
struct DeckCommands: Commands {
    @FocusedObject private var workspace: Workspace?
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Pref.vimMode) private var vimMode = false

    private var deck: DeckSession? { workspace?.deck }

    var body: some Commands {
        // File: open / create workspaces, recents, save.
        CommandGroup(after: .newItem) {
            Button("Open Workspace…") {
                if let ref = WorkspaceActions.openPanel() { openWindow(value: ref) }
            }
            .keyboardShortcut("o", modifiers: .command)
            Button("New Workspace…") {
                if let ref = WorkspaceActions.newPanel() { openWindow(value: ref) }
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Menu("Recent Workspaces") {
                ForEach(RecentWorkspaces.all()) { ref in
                    if let url = ref.displayURL {
                        Button(url.lastPathComponent) { openWindow(value: ref) }
                    }
                }
            }
            .disabled(RecentWorkspaces.all().isEmpty)
            Divider()
            Button("Save") { workspace?.saveAll() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(workspace == nil)
        }

        CommandGroup(replacing: .printItem) {
            Button("Print…") { if let deck { Exporter.printDeck(deck) } }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(deck == nil)
        }

        CommandGroup(replacing: .importExport) {
            Menu("Export") {
                Button("HTML…") { if let deck { Exporter.exportHTML(deck) } }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("PDF…") { if let deck { Exporter.exportPDF(deck) } }
            }
            .disabled(deck == nil)
        }

        CommandMenu("Slide") {
            Group {
                Button("New Slide") { deck?.insertSlide() }
                    .keyboardShortcut(.return, modifiers: .command)
                Button("Duplicate Slide") { deck?.duplicateSlide() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Delete Slide") { deck?.deleteSlide() }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                Divider()
                Button("Move Up") { deck?.moveSlide(by: -1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .shift])
                Button("Move Down") { deck?.moveSlide(by: 1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .shift])
                Divider()
                Button("Previous Slide") { deck?.previousSlide() }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Next Slide") { deck?.nextSlide() }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Divider()
                Toggle("Lead", isOn: classBinding("lead"))
                    .keyboardShortcut("l", modifiers: [.command, .shift])
                Toggle("Invert", isOn: classBinding("invert"))
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            }
            .disabled(deck == nil)
        }

        CommandMenu("Insert") {
            Button {
                workspace?.importImagesViaPanel()
            } label: {
                Label("Add Images…", systemImage: "photo.badge.plus")
            }
            .keyboardShortcut("i", modifiers: [.command, .control])
            .disabled(workspace == nil)
            Button {
                deck?.toggleComment()
            } label: {
                Label("Toggle Comment", systemImage: "text.bubble")
            }
            .keyboardShortcut("/", modifiers: [.command])
            .disabled(deck == nil)
            Divider()
            Button {
                deck?.toggleBold()
            } label: {
                Label("Bold", systemImage: "bold")
            }
            .keyboardShortcut("b", modifiers: [.command])
            .disabled(deck == nil)
            Button {
                deck?.toggleItalic()
            } label: {
                Label("Italic", systemImage: "italic")
            }
            .keyboardShortcut("i", modifiers: [.command])
            .disabled(deck == nil)
            Divider()
            ForEach(Snippets.all) { snippet in
                Button {
                    deck?.insertSnippet(snippet)
                } label: {
                    Label(snippet.title, systemImage: snippet.symbol)
                }
            }
            .disabled(deck == nil)
        }

        CommandGroup(after: .sidebar) {
            Divider()
            Button("Edit Deck Markdown") { workspace?.showDeckFile() }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("Edit Theme CSS") { workspace?.showThemeFile() }
                .keyboardShortcut("2", modifiers: [.command, .option])
            Toggle("Vim Mode", isOn: $vimMode)
                .keyboardShortcut("v", modifiers: [.command, .option])
            Button("Sidebar: Slides / Files") {
                if let ws = workspace {
                    ws.sidebarMode = ws.sidebarMode == .slides ? .files : .slides
                    UserDefaults.standard.set(ws.sidebarMode.rawValue, forKey: Pref.sidebarMode)
                }
            }
            .keyboardShortcut("0", modifiers: .command)
            Divider()
            Picker("Layout", selection: Binding(
                get: { deck?.layout ?? .split },
                set: { deck?.layout = $0 }
            )) {
                Text("Editor Only").tag(DeckSession.Layout.editor).keyboardShortcut("1", modifiers: .command)
                Text("Split").tag(DeckSession.Layout.split).keyboardShortcut("2", modifiers: .command)
                Text("Preview Only").tag(DeckSession.Layout.preview).keyboardShortcut("3", modifiers: .command)
            }
            .pickerStyle(.inline)
            .disabled(deck == nil)
            Divider()
            Toggle("Slide Grid", isOn: Binding(
                get: { deck?.previewMode == .grid },
                set: { deck?.previewMode = $0 ? .grid : .focus }
            ))
            .keyboardShortcut("g", modifiers: [.command, .option])
            .disabled(deck == nil)
            Toggle("Inspector", isOn: Binding(
                get: { deck?.inspectorShown ?? false },
                set: { deck?.inspectorShown = $0 }
            ))
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(deck == nil)
            Divider()
            Button("Reload Engine") { MarpEngine.shared.reload() }
                .keyboardShortcut("r", modifiers: [.command, .control])
        }

        CommandMenu("Present") {
            Group {
                Button("Start Presenting") { present(from: 0) }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                Button("Present from Current Slide") { present(from: deck?.activeSlide ?? 0) }
                    .keyboardShortcut("p", modifiers: [.command, .option, .shift])
            }
            .disabled(deck == nil)
        }
    }

    private func present(from index: Int) {
        guard let deck else { return }
        PresenterController.shared.start(deck, at: index)
        openWindow(id: PresenterController.windowID)
    }

    private func classBinding(_ name: String) -> Binding<Bool> {
        Binding(
            get: { deck?.activeSlideModel?.classes.contains(name) ?? false },
            set: { _ in deck?.toggleClass(name) }
        )
    }
}
