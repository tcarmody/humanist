import Foundation
import LibraryIndexing
import Observation

/// Every mark in every book, for the Notes and Highlights window.
@MainActor
@Observable
final class NotesModel {

    /// A book with its marks.
    struct Book: Identifiable, Equatable, Sendable {
        /// The key the marks are stored under.
        let id: String
        let title: String
        let author: String?
        /// nil when the book isn't in the library.
        let url: URL?
        let entryID: UUID?
        /// In reading order.
        var marks: [Annotation]

        var isPDF: Bool { url?.pathExtension.lowercased() == "pdf" }
        /// When a mark was last made or changed.
        var changedAt: Date { marks.map(\.updatedAt).max() ?? .distantPast }
    }

    /// Which marks to show.
    struct Filter: Equatable, Sendable {
        enum Kind: String, CaseIterable, Identifiable, Sendable {
            case all = "All Marks"
            case notes = "Notes"
            case highlights = "Highlights"
            case bookmarks = "Bookmarks"
            var id: Self { self }
        }

        var text = ""
        var kind = Kind.all
        var color: HighlightColor?

        func apply(to books: [Book]) -> [Book] {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return books.compactMap { book in
                // A book found by its name shows all its marks.
                let isNamed = text.isEmpty || [book.title, book.author ?? ""]
                    .contains { $0.localizedStandardContains(text) }
                var book = book
                book.marks = book.marks.filter { mark in
                    includes(mark) && (isNamed || [mark.passageText, mark.note]
                        .contains { $0?.localizedStandardContains(text) == true })
                }
                return book.marks.isEmpty ? nil : book
            }
        }

        private func includes(_ mark: Annotation) -> Bool {
            if let color, mark.kind == .bookmark || mark.shownColor != color {
                return false
            }
            switch kind {
            case .all: return true
            case .notes: return mark.note?.isEmpty == false
            case .highlights: return mark.kind != .bookmark
            case .bookmarks: return mark.kind == .bookmark
            }
        }
    }

    /// Latest marks first. nil until they have been read.
    private(set) var books: [Book]?

    /// What is needed from a library entry to find its marks.
    struct Source: Equatable, Sendable {
        let entryID: UUID
        let title: String
        let author: String?
        let url: URL
        /// Where the marks may be: first the key in use, then an earlier
        /// one.
        let keys: [String]

        init?(_ entry: LibraryEntry) {
            guard let hash = entry.epubContentHash else { return nil }
            let key = entry.isPDF ? hash
                : AnnotationKey.resolve(bookID: entry.epubBookID, contentHash: hash)
            entryID = entry.id
            title = entry.title
            author = entry.author
            url = entry.epubURL
            keys = key == hash ? [key] : [key, hash]
        }
    }

    func load(_ sources: [Source], from store: ReadingStore = .shared) async {
        let found = await Self.read(sources, from: store)
        guard !Task.isCancelled, found != books else { return }
        books = found
    }

    @concurrent
    nonisolated static func read(
        _ sources: [Source], from store: ReadingStore
    ) async -> [Book] {
        var left = store.keysWithMarks()
        /// Marks that belong to a book in the library, deleted ones too.
        var placed: Set<UUID> = []
        var books: [Book] = []
        for source in sources {
            // The same as the reader does when it opens the book.
            var history = MarkHistory()
            for key in source.keys where left.remove(key) != nil {
                if let stored = store.history(for: key) { history.merge(stored) }
            }
            placed.formUnion(history.entries.map(\.id))
            guard !history.marks.isEmpty else { continue }
            let isPDF = source.url.pathExtension.lowercased() == "pdf"
            books.append(Book(
                id: source.keys[0], title: source.title, author: source.author,
                url: source.url, entryID: source.entryID,
                marks: isPDF ? PDFReaderModel.sorted(history.marks)
                    : Annotation.inReadingOrder(history.marks)
            ))
        }
        // Marks in books that were removed, or never added. An edited
        // EPUB can leave copies of its marks under earlier keys.
        for key in left.sorted() {
            let history = store.history(for: key) ?? MarkHistory()
            let marks = history.marks.filter { !placed.contains($0.id) }
            placed.formUnion(history.entries.map(\.id))
            guard !marks.isEmpty else { continue }
            books.append(Book(
                id: key, title: "Book Not in Your Library", author: nil,
                url: nil, entryID: nil, marks: Annotation.inReadingOrder(marks)
            ))
        }
        return books.sorted {
            ($0.changedAt, $0.id) > ($1.changedAt, $1.id)
        }
    }

    // MARK: - Changes

    func setNote(_ note: String, on mark: Annotation, in book: Book) {
        change(mark.withNote(note), from: mark, in: book)
    }

    func setColor(_ color: HighlightColor, on mark: Annotation, in book: Book) {
        var changed = mark
        changed.color = color
        change(changed, from: mark, in: book)
    }

    private func change(_ changed: Annotation, from mark: Annotation, in book: Book) {
        guard changed != mark else { return }
        var changed = changed
        changed.updatedAt = Date()
        AnnotationStore.update(changed, shown: mark, forContentHash: book.id)
        tellReaders(book)
    }

    func remove(_ mark: Annotation, in book: Book) {
        AnnotationStore.remove(id: mark.id, shown: mark, forContentHash: book.id)
        tellReaders(book)
    }

    /// An open reader shows the change as it does one from another Mac.
    private func tellReaders(_ book: Book) {
        NotificationCenter.default.post(
            name: .humanistReadingDataSynced, object: nil,
            userInfo: ["keys": Set([book.id])]
        )
    }

    // MARK: - Export

    /// With the pages the marks are on, where the books give them.
    static func citedMarkdown(_ books: [Book]) async -> String {
        var citations: [Book.ID: MarkCitations] = [:]
        for book in books {
            guard let url = book.url else { continue }
            citations[book.id] = await MarkCitations.load(
                book.marks, in: url, title: book.title, author: book.author, style: .current
            )
        }
        return markdown(books, citations: citations)
    }

    static func markdown(
        _ books: [Book], citations: [Book.ID: MarkCitations] = [:]
    ) -> String {
        books.map { book in
            AnnotationMarkdownExporter.markdown(
                bookTitle: book.title, author: book.author, annotations: book.marks,
                chapterTitles: book.isPDF ? Dictionary(
                    book.marks.map { ($0.chapterIdx, "Page \($0.chapterIdx + 1)") },
                    uniquingKeysWith: { first, _ in first }
                ) : [:],
                citations: citations[book.id] ?? MarkCitations()
            )
        }.joined(separator: "\n")
    }
}
