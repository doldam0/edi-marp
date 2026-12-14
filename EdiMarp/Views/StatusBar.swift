import SwiftUI

struct StatusBar: View {
    @ObservedObject var session: DeckSession

    var body: some View {
        HStack(spacing: 14) {
            Text("Slide \(session.activeSlide + 1) of \(session.slideCount)")
            Text("Line \(session.cursorLine + 1)")
            Text("\(session.wordCount) words")
            Spacer()
            if session.isRendering {
                ProgressView().controlSize(.mini)
            } else if session.needsCompile {
                Text("Preview out of date").foregroundStyle(.orange).lineLimit(1)
            }
            Text(ThemeCatalog.label(for: session.deck.theme))
            Text(session.deck.globals["size"] ?? "16:9")
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}
