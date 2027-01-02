import LibraryIndexing
import SwiftUI
import WebKit

/// Two editions or translations of one book, passage beside passage.
struct EditionsWindowView: View {
    static let windowID = "editions"

    let model: EditionsModel
    @State private var search = ""
    @FocusState private var isSearching: Bool
    @AppStorage("humanist.editions.textSize") private var textSize = 1.0
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { model.part }, set: { part in
                if let part { model.show(.init(side: .left, at: part)) }
            })) {
                ForEach(model.contents, id: \.paragraph) { item in
                    Text(item.title)
                        .lineLimit(2)
                        .padding(.leading, CGFloat(item.level - 1) * 10)
                        .tag(item.paragraph)
                }
            }
            .background(HumanistTheme.sidebar)
            .navigationSplitViewColumnWidth(min: 150, ideal: 210)
        } detail: {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    title(.left)
                    Divider()
                    title(.right)
                }
                .fixedSize(horizontal: false, vertical: true)
                Divider()
                page
                Divider()
                bar
            }
        }
        .navigationTitle("\(model.left.title) | \(model.right.title)")
        .toolbar {
            ToolbarItemGroup {
                Button("Smaller Text", systemImage: "textformat.size.smaller") { textSize = max(0.7, textSize - 0.1) }
                Button("Larger Text", systemImage: "textformat.size.larger") { textSize = min(2, textSize + 0.1) }
            }
            ToolbarItem {
                TextField("Find in both", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .focused($isSearching)
                    .onSubmit { Task { await model.find(search) } }
            }
        }
        .background {
            Group {
                Button("Find") { isSearching = true }.keyboardShortcut("f")
                Button("Find Next") { Task { await model.find(search) } }.keyboardShortcut("g")
                Button("Find Previous") { Task { await model.find(search, backwards: true) } }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        .onChange(of: textSize, initial: true) { model.webView.pageZoom = textSize }
        .task { await model.load() }
    }

    private func title(_ side: EditionsModel.Side) -> some View {
        let entry = model.entry(side)
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title).font(.headline).lineLimit(1)
                if let author = entry.author { Text(author).foregroundStyle(.secondary).lineLimit(1) }
            }
            .help(entry.epubURL.lastPathComponent)
            Spacer()
            Button("Read") {
                let place = model.place(in: side)
                OpenRouter.openInReader(
                    url: entry.epubURL, chapterIdx: place?.chapter ?? 0, paragraphIdx: place?.index,
                    openWindow: openWindow
                )
            }
            .help("Open this book in the reader at this place, to highlight or take notes")
            .disabled(model.books == nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var page: some View {
        if let failure = model.failure {
            ContentUnavailableView("Can\u{2019}t Compare", systemImage: "book.closed", description: Text(failure))
        } else {
            EditionsWebView(webView: model.webView)
                .background(HumanistTheme.page)
                .overlay {
                    if model.books == nil {
                        ProgressView("Matching the two books\u{2026}")
                    } else if model.isMatching {
                        ProgressView().controlSize(.small).padding(10).background(.regularMaterial, in: .circle)
                    }
                }
        }
    }

    /// What is known of the selection, and what can be done with it.
    private var bar: some View {
        HStack {
            Text(status)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if model.isPicking {
                Button("Cancel") { model.stopPicking() }.keyboardShortcut(.cancelAction)
            } else if let row = model.selectedRow {
                if model.selectedPoint != nil {
                    Button("Undo Match") { Task { await model.removeMatch() } }
                        .help("Forget that you matched these, and match them by their words again")
                }
                Button("These Match\u{2026}") { model.startPicking() }
                    .help("Choose the paragraph in the other book that belongs with this one")
                Button(row.isPair ? "Copy Both with Citations" : "Copy with Citation") { model.copyPassages() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
            }
        }
        .disabled(model.isMatching)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 40)
    }

    private var status: String {
        if let notice = model.notice { return notice }
        guard let books = model.books else { return "" }
        if model.isPicking, let side = model.selected?.side.other {
            return "Click the paragraph in \u{201C}\(model.entry(side).title)\u{201D} that belongs with the selected one."
        }
        if let selected = model.selected, let row = model.selectedRow {
            if !row.isPair {
                return "Nothing in \u{201C}\(model.entry(selected.side.other).title)\u{201D} matches this paragraph."
            }
            if model.selectedPoint != nil { return "You matched these." }
            return row.isSure ? "These match."
                : "These may match. They stand in the same place, but their words don\u{2019}t show it."
        }
        if !books.isOneWork {
            return "Little in these two books matches. They may not be editions of the same work."
        }
        return "Click a paragraph to see what it matches."
    }
}

private struct EditionsWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

/// Finds the books of a window, which may be opened before the library is.
struct EditionsWindowLoader: View {
    let key: EditionsKey
    @EnvironmentObject private var library: LibraryStore
    @State private var model: EditionsModel?

    var body: some View {
        Group {
            if let model {
                EditionsWindowView(model: model)
            } else {
                ContentUnavailableView(
                    "Can\u{2019}t Compare", systemImage: "book.closed",
                    description: Text("One of these books is no longer in your library.")
                )
            }
        }
        .onChange(of: library.entries.count, initial: true) {
            guard model == nil, let left = entry(key.left), let right = entry(key.right) else { return }
            model = EditionsModel(left: left, right: right)
        }
    }

    private func entry(_ id: UUID) -> LibraryEntry? { library.entries.first { $0.id == id } }
}
