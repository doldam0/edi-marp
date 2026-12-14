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
                get: { deck.showsGrid },
                set: { deck.showsGrid = $0 }
            )) {
                Label("Grid", systemImage: "square.grid.2x2")
            }
            .help("Slide Grid (⌥⌘G)")

            Menu {
                ThemePicker(session: deck)
                    .pickerStyle(.inline)
            } label: {
                Label("Theme", systemImage: "paintpalette")
            }
            .help("Theme")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                deck.compile()
            } label: {
                Label("Compile", systemImage: "hammer.fill")
                    .labelStyle(.titleAndIcon)
            }
            .help("Compile Preview (⌘R)")

            Button {
                PresenterController.shared.present(deck, at: deck.activeSlide, using: openWindow)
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
