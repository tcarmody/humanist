import SwiftUI
import UniformTypeIdentifiers

/// All notes, highlights and bookmarks, grouped by book.
struct NotesWindowView: View {
    static let windowID = "notes"
    static let title = "Notes and Highlights"

    @EnvironmentObject private var library: LibraryStore
    @Environment(\.openWindow) private var openWindow
    @State private var model = NotesModel()
    @State private var filter = NotesModel.Filter()
    /// Goes up when marks change.
    @State private var revision = 0
    @State private var edited: Edited?
    @State private var exportError: String?

    private struct Edited: Identifiable {
        let mark: Annotation
        let book: NotesModel.Book
        var id: UUID { mark.id }
    }

    private struct LoadKey: Equatable {
        let sources: [NotesModel.Source]
        let revision: Int
    }

    var body: some View {
        let shown = filter.apply(to: model.books ?? [])
        content(shown)
            .frame(minWidth: 480, minHeight: 360)
            .navigationTitle(Self.title)
            .navigationSubtitle(summary(shown))
            .searchable(text: $filter.text, prompt: "Search notes and highlights")
            .toolbar { toolbar(shown) }
            .task(id: LoadKey(
                sources: library.entries.compactMap(NotesModel.Source.init),
                revision: revision
            )) {
                // Changes often come in groups.
                if model.books != nil {
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                }
                await model.load(library.entries.compactMap(NotesModel.Source.init))
            }
            .onReceive(NotificationCenter.default.publisher(for: .humanistMarksChanged)
                .receive(on: RunLoop.main)) { _ in revision += 1 }
            .onReceive(NotificationCenter.default.publisher(for: .humanistReadingDataSynced)
                .receive(on: RunLoop.main)) { _ in revision += 1 }
            .sheet(item: $edited) { edited in
                MarkNoteSheet(mark: edited.mark) {
                    model.setNote($0, on: edited.mark, in: edited.book)
                }
            }
            .alert(
                "Couldn\u{2019}t Export", isPresented: .constant(exportError != nil),
                presenting: exportError
            ) { _ in
                Button("OK") { exportError = nil }
            } message: { Text($0) }
    }

    @ViewBuilder
    private func content(_ shown: [NotesModel.Book]) -> some View {
        if model.books == nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if model.books?.isEmpty == true {
            ContentUnavailableView(
                "No Notes or Highlights Yet", systemImage: "highlighter",
                description: Text(
                    "Select text in a book and press \u{2303}\u{2318}H to highlight it."
                )
            )
        } else if shown.isEmpty {
            ContentUnavailableView(
                "Nothing Found", systemImage: "magnifyingglass",
                description: Text("No marks match the search and filters.")
            )
        } else {
            List {
                ForEach(shown) { book in
                    Section {
                        ForEach(book.marks) { row($0, in: book) }
                    } header: { header(book) }
                }
            }
            .listStyle(.inset)
            .background(HumanistTheme.page)
        }
    }

    private func header(_ book: NotesModel.Book) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(book.title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let author = book.author, !author.isEmpty {
                Text(author).lineLimit(1)
            }
            Spacer()
            if !isAvailable(book), book.url != nil { Text("File not available") }
            Text("\(book.marks.count)")
                .monospacedDigit()
                .accessibilityLabel(Self.counted(book.marks.count, "mark"))
        }
        .accessibilityElement(children: .combine)
    }

    private func row(_ mark: Annotation, in book: NotesModel.Book) -> some View {
        Button { open(mark, in: book) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: mark.icon)
                    .foregroundStyle(mark.tint)
                    .frame(width: 18)
                    .accessibilityLabel(mark.kind == .bookmark
                        ? "Bookmark" : "\(mark.shownColor.name) highlight")
                VStack(alignment: .leading, spacing: 4) {
                    if let text = mark.passageText {
                        Text(text).lineLimit(4)
                    } else if mark.kind == .bookmark {
                        Text("Bookmark").foregroundStyle(.secondary)
                    }
                    if let note = mark.note, !note.isEmpty {
                        Text(note).italic().foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 2) {
                    if book.isPDF { Text("Page \(mark.chapterIdx + 1)") }
                    Text(mark.updatedAt, format: .dateTime.year().month().day())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open in Book") { open(mark, in: book) }
                .disabled(!isAvailable(book))
            Divider()
            Button(mark.note == nil ? "Add Note…" : "Edit Note…") {
                edited = Edited(mark: mark, book: book)
            }
            if mark.kind != .bookmark {
                HighlightColorPicker(mark: mark) { model.setColor($0, on: mark, in: book) }
            }
            Button("Copy") { copy(mark) }
            GatherMenu { item in
                [.mark(mark, bookID: book.entryID, title: book.title, author: book.author, for: item)]
            }
            Divider()
            Button("Delete", role: .destructive) { model.remove(mark, in: book) }
        }
    }

    @ToolbarContentBuilder
    private func toolbar(_ shown: [NotesModel.Book]) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Picker("Show", selection: $filter.kind) {
                ForEach(NotesModel.Filter.Kind.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            .help("Kinds of marks to show")
            Picker("Color", selection: $filter.color) {
                Text("All Colors").tag(HighlightColor?.none)
                ForEach(HighlightColor.all, id: \.self) { color in
                    Label { Text(color.name) } icon: { Image(nsImage: color.swatch) }
                        .tag(HighlightColor?.some(color))
                }
            }
            .pickerStyle(.menu)
            .help("Show highlights in one color")
            Menu {
                Button("Save to File…") { save(shown) }
                Button("Copy to Clipboard") {
                    Task { copy(await NotesModel.citedMarkdown(shown)) }
                }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Export the marks shown here as Markdown")
            .disabled(shown.isEmpty)
        }
    }

    // MARK: - Actions

    private func isAvailable(_ book: NotesModel.Book) -> Bool {
        book.entryID.map { !library.unavailableIDs.contains($0) } ?? false
    }

    private func open(_ mark: Annotation, in book: NotesModel.Book) {
        guard let url = book.url, isAvailable(book) else { return }
        OpenRouter.openInReader(url: url, at: mark, openWindow: openWindow)
    }

    private func copy(_ mark: Annotation) {
        copy([mark.passageText, mark.note].compactMap(\.self)
            .filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func save(_ books: [NotesModel.Book]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "\(Self.title).md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await NotesModel.citedMarkdown(books)
                    .write(to: url, atomically: true, encoding: .utf8)
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    // MARK: - Text

    private func summary(_ books: [NotesModel.Book]) -> String {
        guard !books.isEmpty else { return "" }
        return Self.counted(books.reduce(0) { $0 + $1.marks.count }, "mark")
            + " in " + Self.counted(books.count, "book")
    }

    private static func counted(_ count: Int, _ noun: String) -> String {
        "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")"
    }
}
