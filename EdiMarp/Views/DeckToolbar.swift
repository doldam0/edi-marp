import SwiftUI

struct DeckToolbar: ToolbarContent {
    @ObservedObject var workspace: Workspace
    @Environment(\.openWindow) private var openWindow

    private var deck: DeckSession { workspace.deck }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .automatic) {
            Button {
                deck.insertSlide()
            } label: {
                Label("New Slide", systemImage: "plus.rectangle.on.rectangle")
            }
            .help("New Slide (⌘⏎)")

            Button {
                workspace.importImagesViaPanel()
            } label: {
                Label("Add Images", systemImage: "photo.badge.plus")
            }
            .help("Add Images (⌃⌘I)")

            Button {
                deck.toggleComment()
            } label: {
                Label("Toggle Comment", systemImage: "text.bubble")
            }
            .help("Toggle Comment (⌘/)")

            Picker("Layout", selection: Binding(
                get: { deck.layout },
                set: { deck.layout = $0 }
            )) {
                ForEach(DeckSession.Layout.allCases) { layout in
                    Label(layout.title, systemImage: layout.symbol).tag(layout)
                }
            }
            .pickerStyle(.segmented)
            .help("Editor · Split · Preview (⌘1 · ⌘2 · ⌘3)")

            Toggle(isOn: Binding(
                get: { deck.previewMode == .grid },
                set: { deck.previewMode = $0 ? .grid : .focus }
            )) {
                Label("Grid", systemImage: "square.grid.2x2")
            }
            .help("Slide Grid (⌥⌘G)")

            Menu {
                Picker("Theme", selection: Binding(
                    get: { deck.deck.theme },
                    set: { deck.setGlobalDirective("theme", $0) }
                )) {
                    Section("Built-in") {
                        ForEach(ThemeCatalog.all) { theme in
                            Text(theme.label).tag(theme.name)
                        }
                    }
                    if !workspace.themeFiles.isEmpty {
                        Section("Workspace") {
                            ForEach(workspace.themeFiles) { file in
                                Text(file.name).tag(file.name)
                            }
                        }
                    }
                }
                .pickerStyle(.inline)
            } label: {
                Label("Theme", systemImage: "paintpalette")
            }
            .help("Theme")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                PresenterController.shared.start(deck, at: deck.activeSlide)
                openWindow(id: PresenterController.windowID)
            } label: {
                Label("Present", systemImage: "play.fill")
            }
            .help("Start Presenting (⌥⌘P)")

            Menu {
                Button("Export as HTML…") { Exporter.exportHTML(deck) }
                Button("Export as PDF…") { Exporter.exportPDF(deck) }
                Divider()
                Button("Print…") { Exporter.printDeck(deck) }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Export")

            Button {
                deck.inspectorShown.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help("Inspector (⌥⌘I)")
        }
    }
}
