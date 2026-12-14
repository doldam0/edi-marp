import SwiftUI

/// A disclosure tree of the workspace folder. Clicking a file opens it as the
/// editor's current file (markdown also becomes the active deck); images are
/// revealed in Finder. The active deck and themes are marked.
struct FileExplorer: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        // Avoid AppKit table cell constraint updates during sidebar switches
        // while the window is resizing. Keep native folder disclosure controls.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                OutlineGroup(workspace.rootNode.children ?? [], children: \.children) { node in
                    if node.isDirectory {
                        row(node)
                    } else {
                        Button { workspace.open(node.url) } label: { row(node) }
                            .buttonStyle(.plain)
                    }
                }
                .id(workspace.treeVersion)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ node: FileNode) -> some View {
        let isActiveDeck = node.url == workspace.deckURL
        let isCurrent = node.url == workspace.currentFileURL && !workspace.showThemePrompt
        let isTheme = workspace.themeFiles.contains { $0.url == node.url }
        return HStack(spacing: 6) {
            Image(systemName: node.icon)
                .foregroundStyle(isActiveDeck ? Color.accentColor : (isTheme ? Color.purple : .secondary))
                .frame(width: 16)
            Text(node.name)
                .lineLimit(1)
                .fontWeight(isActiveDeck ? .semibold : .regular)
            Spacer(minLength: 0)
            if isActiveDeck {
                Image(systemName: "play.rectangle.fill").font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 24)
        .background(isCurrent ? Color.accentColor.opacity(0.14) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
    }
}
