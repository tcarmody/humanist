import SwiftUI
import LibraryIndexing

/// Passages matching the Library window's search, grouped by book.
struct LibrarySearchResultsView: View {
    let query: String
    /// Books allowed by the collection and language filters.
    let entries: [LibraryEntry]
    let unavailableIDs: Set<UUID>
    let search: LibrarySearchModel

    @Environment(\.openWindow) private var openWindow
    @State private var results: LibrarySearchModel.Results?
    /// The query `results` answers; `query` may be ahead of it.
    @State private var answered: FullTextQuery?
    @State private var errorMessage: String?
    @State private var bookLimit = Self.booksPerPage

    private static let booksPerPage = 30

    private struct SearchKey: Equatable {
        let query: String
        let allowed: Set<UUID>
        let bookLimit: Int
        let revision: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            LibrarySearchStatusView(search: search, summary: summary)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: query) { _, _ in bookLimit = Self.booksPerPage }
        .task(id: SearchKey(
            query: query, allowed: Set(entries.map(\.id)),
            bookLimit: bookLimit, revision: search.revision
        )) {
            await runSearch()
        }
    }

    @ViewBuilder
    private var content: some View {
        if let message = errorMessage ?? search.failure {
            ContentUnavailableView(
                "Search isn\u{2019}t available",
                systemImage: "exclamationmark.triangle",
                description: Text(message)
            )
        } else if let results, let answered {
            if results.books.isEmpty {
                ContentUnavailableView(
                    "No passages found",
                    systemImage: "magnifyingglass",
                    description: Text(
                        "Every word has to appear in the same paragraph. Put quotation marks around an exact phrase."
                    )
                )
            } else {
                list(results, query: answered)
            }
        } else {
            ProgressView()
        }
    }

    private func list(
        _ results: LibrarySearchModel.Results, query: FullTextQuery
    ) -> some View {
        let byID = Dictionary(
            entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        return List {
            ForEach(results.books) { book in
                if let entry = byID[book.id] {
                    section(book, entry: entry, query: query)
                }
            }
            if results.books.count < results.bookCount {
                Button("Show More Books") { bookLimit += Self.booksPerPage }
            }
        }
        .listStyle(.inset)
    }

    private func section(
        _ book: LibrarySearchModel.BookResult, entry: LibraryEntry,
        query: FullTextQuery
    ) -> some View {
        let isUnavailable = unavailableIDs.contains(entry.id)
        return Section {
            ForEach(book.passages, id: \.self) { passage in
                Button {
                    open(passage, in: entry, query: query)
                } label: {
                    Text(Self.styled(query.excerpt(of: passage.text)))
                        .lineLimit(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isUnavailable)
                .accessibilityHint("Opens the book at this passage")
            }
            if book.passages.count < book.count {
                Button("Show More from This Book") {
                    Task { await showMore(of: book, query: query) }
                }
                .buttonStyle(.link)
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let author = entry.author, !author.isEmpty {
                    Text(author).lineLimit(1)
                }
                Spacer()
                if isUnavailable { Text("File not available") }
                Text("\(book.count)")
                    .monospacedDigit()
                    .accessibilityLabel(Self.counted(book.count, "passage"))
            }
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: - Actions

    private func runSearch() async {
        guard let parsed = FullTextQuery(query) else {
            results = nil
            answered = nil
            return
        }
        // Wait for a pause in typing.
        if parsed != answered {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        do {
            let found = try await search.results(
                for: parsed, among: Set(entries.map(\.id)), limit: bookLimit
            )
            guard !Task.isCancelled else { return }
            results = found
            answered = parsed
            errorMessage = nil
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func showMore(
        of book: LibrarySearchModel.BookResult, query: FullTextQuery
    ) async {
        guard let more = try? await search.passages(
            for: query, in: book.id, after: book.passages.count
        ), answered == query,
              let position = results?.books.firstIndex(of: book)
        else { return }
        results?.books[position].passages += more
    }

    private func open(
        _ passage: FullTextIndex.Passage, in entry: LibraryEntry,
        query: FullTextQuery
    ) {
        let matched = query.matchRanges(in: passage.text)
            .map { String(passage.text[$0]) }
        OpenRouter.openInReader(
            url: entry.epubURL,
            chapterIdx: passage.chapterIdx,
            paragraphIdx: passage.paragraphIdx,
            highlights: Array(Set(matched)),
            openWindow: openWindow
        )
    }

    // MARK: - Text

    private var summary: String? {
        guard let results, !results.books.isEmpty else { return nil }
        return Self.counted(results.passageCount, "passage")
            + " in " + Self.counted(results.bookCount, "book")
    }

    private static func counted(_ count: Int, _ noun: String) -> String {
        "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")"
    }

    /// Matches in bold.
    static func styled(_ excerpt: FullTextQuery.Excerpt) -> AttributedString {
        var out = AttributedString()
        var position = excerpt.text.startIndex
        for match in excerpt.matches where match.lowerBound >= position {
            out += AttributedString(excerpt.text[position..<match.lowerBound])
            var bold = AttributedString(excerpt.text[match])
            bold.inlinePresentationIntent = .stronglyEmphasized
            out += bold
            position = match.upperBound
        }
        return out + AttributedString(excerpt.text[position...])
    }
}

/// Result count and what the search doesn't cover yet. Separate so
/// that indexing progress doesn't redraw the results.
private struct LibrarySearchStatusView: View {
    let search: LibrarySearchModel
    let summary: String?

    var body: some View {
        HStack(spacing: 8) {
            if let summary { Text(summary) }
            Spacer()
            if let progress = search.progress {
                ProgressView(
                    value: Double(progress.ready), total: Double(max(progress.total, 1))
                )
                .frame(width: 100)
                .accessibilityHidden(true)
                Text("Searching \(progress.ready.formatted()) of \(progress.total.formatted()) books")
                    .monospacedDigit()
                    .help("Humanist is reading the rest of your library. Results grow as it goes.")
            } else if search.uncoveredCount > 0 {
                Text("\(search.uncoveredCount.formatted()) not searched")
                    .help("These books aren\u{2019}t downloaded to this Mac, can\u{2019}t be read, or are scans without any text.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}
