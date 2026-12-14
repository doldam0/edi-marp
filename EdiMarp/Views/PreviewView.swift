import SwiftUI

struct PreviewView: View {
    @ObservedObject var session: DeckSession

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    session.compile()
                } label: {
                    Label("Compile", systemImage: "hammer.fill")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(session.isRendering)
                .help("Compile Preview (⌘R)")
                if session.isRendering {
                    ProgressView().controlSize(.mini)
                } else {
                    Text("⌘R").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(.bar)
            Divider()
            canvas
        }
    }

    private var canvas: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
            if session.render == nil {
                if session.isRendering { ProgressView() }
            } else if session.previewMode == .grid {
                GridPreview(session: session)
            } else {
                FocusPreview(session: session)
            }
            if let error = session.renderError {
                VStack {
                    Spacer()
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .padding(10)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding()
                }
            }
        }
    }
}

/// One slide, fit to the panel. Click any block to jump the editor to its line.
private struct FocusPreview: View {
    @ObservedObject var session: DeckSession

    var body: some View {
        VStack(spacing: 0) {
            SlideCard(session: session, index: session.previewIndex, interactive: true, passthrough: session.needsCompile,
                      onLine: { if !session.needsCompile { session.goToLine($0) } })
                .padding(28)
            HStack(spacing: 16) {
                Button { session.selectPreviewSlide(session.previewIndex - 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(session.previewIndex == 0)
                Text("\(session.previewIndex + 1) / \(session.previewCount)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 56)
                Button { session.selectPreviewSlide(session.previewIndex + 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(session.previewIndex >= session.previewCount - 1)
            }
            .buttonStyle(.borderless)
            .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Every slide at once. Click selects, double-click opens it in focus view.
private struct GridPreview: View {
    @ObservedObject var session: DeckSession

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 420), spacing: 18)], spacing: 18) {
                    ForEach(0..<session.previewCount, id: \.self) { index in
                        VStack(spacing: 6) {
                            SlideCard(session: session, index: index, cornerRadius: 5, shadow: 8)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .strokeBorder(index == session.previewIndex ? Color.accentColor : Color.primary.opacity(0.1),
                                                      lineWidth: index == session.previewIndex ? 2.5 : 0.5)
                                )
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .id(index)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) {
                            session.selectPreviewSlide(index)
                            session.previewMode = .focus
                        }
                        .onTapGesture { session.selectPreviewSlide(index) }
                    }
                }
                .padding(24)
            }
            .onChange(of: session.previewIndex) { _, index in
                withAnimation { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }
}
