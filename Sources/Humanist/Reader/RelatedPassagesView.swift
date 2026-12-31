import SwiftUI

/// The reader's list of passages in other books that discuss the same
/// thing as the selected one.
struct RelatedPassagesView: View {
    @ObservedObject var model: RelatedPassagesModel
    let onClose: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Related Passages").font(.callout.weight(.medium))
                Spacer()
                Button(action: onClose) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help("Close related passages")
                    .accessibilityLabel("Close related passages")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            if !model.selection.isEmpty {
                Text("\u{201C}\(model.selection)\u{201D}")
                    .font(.callout.italic())
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                Divider()
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle:
            ContentUnavailableView(
                "Select a Passage", systemImage: "books.vertical",
                description: Text("""
                    Then press \u{2325}\u{2318}R to see where your other books \
                    discuss the same thing.
                    """)
            )
        case .searching:
            ProgressView("Looking through your library\u{2026}")
        case .failed(let message):
            ContentUnavailableView(
                "Couldn\u{2019}t Look for Passages", systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        case .found(let passages) where passages.isEmpty:
            ContentUnavailableView(
                "Nothing Related Found", systemImage: "books.vertical",
                description: Text("Try selecting a whole paragraph.")
            )
        case .found(let passages):
            List(passages) { passage in
                Button { open(passage) } label: { row(passage) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the book at this passage")
            }
            .listStyle(.inset)
        }
    }

    private func row(_ passage: RelatedPassagesModel.Passage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(passage.title).font(.headline).lineLimit(2)
            if let author = passage.author, !author.isEmpty {
                Text(author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Text(passage.text).lineLimit(6)
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func open(_ passage: RelatedPassagesModel.Passage) {
        OpenRouter.openInReader(
            url: passage.url, chapterIdx: passage.chapterIdx,
            paragraphIdx: passage.paragraphIdx, openWindow: openWindow
        )
    }
}
