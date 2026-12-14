import SwiftUI
import UniformTypeIdentifiers

/// The left sidebar: a segmented toggle between slide thumbnails and the
/// workspace file explorer, over the chosen content.
struct WorkspaceSidebar: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: Binding(
                get: { workspace.sidebarMode },
                set: { workspace.sidebarMode = $0; UserDefaults.standard.set($0.rawValue, forKey: Pref.sidebarMode) }
            )) {
                Label("슬라이드", systemImage: "rectangle.on.rectangle").tag(Workspace.SidebarMode.slides)
                Label("파일", systemImage: "folder").tag(Workspace.SidebarMode.files)
            }
            .pickerStyle(.segmented)
            .labelStyle(.iconOnly)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            if workspace.sidebarMode == .slides {
                SlideSidebar(session: workspace.deck)
            } else {
                FileExplorer(workspace: workspace)
            }
        }
    }
}

private struct SlideDrag: Codable, Transferable {
    let sidebar: UUID
    let index: Int

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "com.doldam0.EdiMarp.slide", conformingTo: .data))
            .visibility(.ownProcess)
    }
}

/// Keep width-dependent WebKit thumbnails out of self-sizing NSTableView cells.
/// Window zoom can otherwise trigger repeated constraint passes during layout.
struct SlideSidebar: View {
    @ObservedObject var session: DeckSession
    @State private var sidebarID = UUID()
    @State private var dropTarget: Int?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(session.deck.slides) { slide in
                            thumbnail(slide.index, title: slide.title)
                                .id(slide.index)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .focusable()
                .focused($focused)
                .onKeyPress(.upArrow) { session.selectSlide(session.activeSlide - 1); return .handled }
                .onKeyPress(.downArrow) { session.selectSlide(session.activeSlide + 1); return .handled }
                .onKeyPress(.return) { session.selectSlide(session.activeSlide, focusEditor: true); return .handled }
                .onChange(of: session.activeSlide, initial: true) { _, index in
                    proxy.scrollTo(index)
                }
            }
            Divider()
            HStack {
                Button {
                    session.insertSlide()
                } label: {
                    Label("새 슬라이드", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private func thumbnail(_ index: Int, title: String) -> some View {
        let selected = session.activeSlide == index
        return SlideRow(session: session, index: index, title: title)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(selected ? Color.accentColor.opacity(0.18) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if dropTarget == index {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .accessibilityAddTraits(selected ? .isSelected : [])
            .onTapGesture(count: 2) { session.selectSlide(index, focusEditor: true) }
            .onTapGesture {
                focused = true
                session.selectSlide(index)
            }
            .contextMenu {
                Button("아래에 새 슬라이드") { session.selectSlide(index); session.insertSlide() }
                Button("복제") { session.selectSlide(index); session.duplicateSlide() }
                Divider()
                Button("삭제", role: .destructive) { session.deleteSlide(index) }
            }
            .draggable(SlideDrag(sidebar: sidebarID, index: index))
            .dropDestination(for: SlideDrag.self) { items, _ in
                guard let source = items.first, source.sidebar == sidebarID,
                      session.deck.slides.indices.contains(source.index) else { return false }
                session.moveSlide(from: source.index, to: index)
                return true
            } isTargeted: { targeted in
                if targeted { dropTarget = index }
                else if dropTarget == index { dropTarget = nil }
            }
    }
}

private struct SlideRow: View {
    @ObservedObject var session: DeckSession
    let index: Int
    let title: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            SlideCard(session: session, index: index, cornerRadius: 4, shadow: 4)
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
            HStack(spacing: 6) {
                Text("\(index + 1)")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                Text(title.isEmpty ? "빈 슬라이드" : title)
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(title.isEmpty ? .tertiary : .secondary)
            }
            .padding(.horizontal, 2)
        }
    }
}
