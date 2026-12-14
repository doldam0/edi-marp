import SwiftUI

/// The editor panel: a thin bar with the `</>` (deck markdown) and brush
/// (theme CSS) shortcuts and the current file's name, over the editor for the
/// current file. Selecting a file in the explorer or pressing a shortcut swaps
/// what is shown here; the preview always tracks the active deck.
struct EditorPane: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .background(Color(nsColor: .textBackgroundColor))
        .imageDropTarget(workspace)
    }

    private var header: some View {
        HStack(spacing: 6) {
            shortcut(symbol: "chevron.left.forwardslash.chevron.right", active: workspace.isShowingDeck,
                     help: "Deck markdown") { workspace.showDeckFile() }
            shortcut(symbol: "paintbrush", active: workspace.isShowingTheme,
                     help: "Edit Theme CSS") { workspace.showThemeFile() }

            Divider().frame(height: 14)

            Text(currentName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if workspace.currentIsMarkdown, workspace.deck.isDirty {
                Circle().fill(Color.secondary).frame(width: 5, height: 5)
            }
            Spacer()
            if let editor = workspace.currentEditor, !workspace.showThemePrompt {
                VimControls(status: editor.vimStatus) { editor.focus() }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(.bar)
    }

    private func shortcut(symbol: String, active: Bool, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 24, height: 20)
                .headerToggle(active: active)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    @ViewBuilder private var content: some View {
        if workspace.showThemePrompt {
            ThemePromptView(workspace: workspace)
        } else if let editor = workspace.currentEditor {
            EditorView(controller: editor)
                .id(workspace.currentFileURL)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Can’t Open File", systemImage: "doc")
        }
    }

    private var currentName: String {
        workspace.showThemePrompt ? String(localized: "New Theme") : workspace.currentFileURL.lastPathComponent
    }
}

/// Shown when the brush is pressed while the deck uses a built-in theme, which
/// cannot be edited directly.
private struct ThemePromptView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "paintbrush.pointed")
                .font(.system(size: 42))
                .foregroundStyle(.tertiary)
            Text(.init("**\(workspace.deck.deck.theme)** is a built-in theme and can’t be edited."))
                .font(.title3)
            Button {
                workspace.createCustomTheme()
            } label: {
                Label("Create Custom Theme", systemImage: "plus")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button("Cancel") {
                workspace.showThemePrompt = false
                workspace.showDeckFile()
            }
            .buttonStyle(.link)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// The editor header's toggle look: tinted with the accent color when on.
    func headerToggle(active: Bool) -> some View {
        background(active ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .foregroundStyle(active ? Color.accentColor : .secondary)
    }
}
