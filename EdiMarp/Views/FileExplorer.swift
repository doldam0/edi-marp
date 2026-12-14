import SwiftUI
import UniformTypeIdentifiers

struct FileExplorer: View {
    @ObservedObject var workspace: Workspace

    @State private var folders: [URL: CGRect] = [:]
    @State private var bounds = CGRect.zero
    @GestureState private var hoveredFolder: URL?
    private let space = "explorer"

    private func destination(at point: CGPoint) -> URL? {
        guard bounds.contains(point) else { return nil }
        return folders.first { $0.value.contains(point) }?.key ?? workspace.root
    }

    private func folderTarget(_ url: URL) -> some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(hoveredFolder == url ? Color.accentColor.opacity(0.23) : .clear)
    }

    var body: some View {
        VStack(spacing: 0) {
            Label(workspace.root.lastPathComponent, systemImage: "folder.fill")
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(folderTarget(workspace.root))
                .modifier(FolderDrop(workspace: workspace, folder: workspace.root))
                .padding(.horizontal, 8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(workspace.visibleFiles) { entry in
                        item(entry.node)
                            .padding(.leading, CGFloat(min(entry.depth, 6)) * 12)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(FolderDrop(workspace: workspace, folder: workspace.root))
        }
        .coordinateSpace(name: space)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { bounds = CGRect(origin: .zero, size: $0) }
        .onPreferenceChange(FolderFrames.self) { folders = $0 }
        .alert("파일을 복사하거나 이동하지 못했습니다", isPresented: Binding(
            get: { workspace.fileTransferError != nil },
            set: { if !$0 { workspace.fileTransferError = nil } }
        )) { Button("확인", role: .cancel) { workspace.fileTransferError = nil } } message: {
            Text(workspace.fileTransferError ?? "")
        }
    }

    @ViewBuilder
    private func item(_ node: FileNode) -> some View {
        if node.isDirectory {
            Button { workspace.toggleFolder(node.url) } label: { row(node) }
                .buttonStyle(.plain)
                .background(folderTarget(node.url))
                .background {
                    GeometryReader { proxy in
                        Color.clear.preference(key: FolderFrames.self, value: [node.url: proxy.frame(in: .named(space))])
                    }
                }
                .modifier(FolderDrop(workspace: workspace, folder: node.url))
        } else {
            row(node)
                .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(space))
                    .updating($hoveredFolder) { value, folder, _ in folder = destination(at: value.location) }
                    .onEnded { value in
                        guard let folder = destination(at: value.location) else { return }
                        do { try workspace.moveFile(node.url, into: folder) }
                        catch { workspace.fileTransferError = error.localizedDescription }
                    })
                .onTapGesture { workspace.open(node.url) }
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { workspace.open(node.url) }
        }
    }

    private func row(_ node: FileNode) -> some View {
        let isActiveDeck = node.url == workspace.deckURL
        let isCurrent = node.url == workspace.currentFileURL && !workspace.showThemePrompt
        let isTheme = workspace.themeFiles.contains { $0.url == node.url }
        return HStack(spacing: 6) {
            if node.isDirectory {
                Image(systemName: workspace.expandedFolders.contains(node.url) ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
            }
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

private struct FolderFrames: PreferenceKey {
    static let defaultValue: [URL: CGRect] = [:]
    static func reduce(value: inout [URL: CGRect], nextValue: () -> [URL: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct FolderDrop: ViewModifier {
    @ObservedObject var workspace: Workspace
    let folder: URL
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .background(targeted ? Color.accentColor.opacity(0.2) : .clear,
                        in: RoundedRectangle(cornerRadius: 5))
            .onDrop(of: [.fileURL], isTargeted: $targeted) { workspace.receiveFiles($0, into: folder) }
    }
}

extension Workspace {
    func receiveFiles(_ providers: [NSItemProvider], into folder: URL) -> Bool {
        guard !providers.isEmpty else { return false }
        Task {
            var copies: [URL] = []
            for provider in providers {
                do {
                    let url: URL = try await withCheckedThrowingContinuation { continuation in
                        _ = provider.loadObject(ofClass: URL.self) { url, error in
                            if let url, url.isFileURL {
                                continuation.resume(returning: url)
                            } else {
                                continuation.resume(throwing: error ?? CocoaError(.fileReadCorruptFile))
                            }
                        }
                    }
                    copies.append(url)
                } catch {
                    fileTransferError = error.localizedDescription
                }
            }
            if !copies.isEmpty { await copyFiles(copies, into: folder) }
        }
        return true
    }
}
