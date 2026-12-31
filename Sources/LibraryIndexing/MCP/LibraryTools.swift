import AI
import EPUB
import Foundation

/// The library as another AI app sees it: find passages by meaning or by
/// their words, list books, and read on from a passage. Everything is read
/// only, and comes from the indexes on this Mac.
public actor LibraryTools {

    struct Failure: Error, LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// One tool call's arguments.
    struct Arguments: Decodable {
        var query: String?
        var book: String?
        var chapter: Int?
        var paragraph: Int?
        var limit: Int?
        var offset: Int?
    }

    private let catalog: URL
    private let sidecars: EmbeddingsSidecarStore
    private let fullTextURL: URL
    private let makeBackend: @Sendable () async throws -> any EmbeddingBackend

    private var fullText: FullTextIndex?
    private var listed: (modified: Date?, books: [LibraryBook])?
    private var opened: (key: IndexKey, index: LibraryEmbeddingIndex, words: LibraryKeywordIndex)?

    private struct IndexKey: Equatable {
        let backend: String, dimension: Int
        /// New books and new vectors change these.
        let catalog: Date?, sidecars: Date?
    }

    /// `makeBackend` gives the model the books were indexed with. It is
    /// asked for each search, because a local model can be stopped.
    public init(
        catalog: URL,
        sidecars: EmbeddingsSidecarStore = EmbeddingsSidecarStore(),
        fullText: URL = FullTextIndex.defaultURL,
        makeBackend: @escaping @Sendable () async throws -> any EmbeddingBackend
    ) {
        self.catalog = catalog
        self.sidecars = sidecars
        fullTextURL = fullText
        self.makeBackend = makeBackend
    }

    /// Runs a tool. Nil when there is no tool with that name.
    func call(_ name: String, _ arguments: Arguments) async throws -> String? {
        switch name {
        case "search_library": try await searchLibrary(arguments)
        case "find_text": try await findText(arguments)
        case "list_books": try listBooks(arguments)
        case "list_chapters": try await listChapters(arguments)
        case "read_passages": try await readPassages(arguments)
        case "cite_passage": try citePassage(arguments)
        default: nil
        }
    }

    // MARK: - Tools

    private func searchLibrary(_ arguments: Arguments) async throws -> String {
        let query = try text(arguments.query, "query")
        let limit = clamp(arguments.limit, 12, 30)
        let books = try self.books()
        let scope = try arguments.book.map { try self.book($0) }
        if scope?.isPDF == true {
            throw Failure("PDFs can't be searched by meaning. Use find_text.")
        }
        let backend: any EmbeddingBackend
        do {
            backend = try await makeBackend()
        } catch {
            throw Failure("""
                Searching by meaning needs the embedding model the library was \
                indexed with: \(error.localizedDescription) find_text works without it.
                """)
        }
        let (index, words) = open(books, backend: backend)
        guard index.totalParagraphCount > 0 else {
            throw Failure("""
                No books are indexed for searching by meaning yet. The user can choose \
                Build Missing Indexes in Humanist's Library window. find_text may work.
                """)
        }
        guard let vector = try await backend.embedQuery([query]).first else {
            throw Failure("The embedding model gave no answer.")
        }
        let byID = Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var exact: [LibraryEmbeddingIndex.Hit] = []
        if let phrases = ExactWords(question: query) {
            exact = (try? await textIndex().passages(
                with: phrases, among: scope.map { [$0.id] }, limit: limit
            ))?.compactMap { match in
                byID[match.libraryID].map { hit(match.passage, in: $0) }
            } ?? []
        }
        let hits = index.search(
            queryVector: vector,
            topK: limit * LibraryEmbeddingIndex.spareHits,
            names: index.names(in: query),
            keywordHits: words.search(query: query),
            exactHits: exact,
            restrictTo: scope.map { [$0.epubURL] }
        )
        let chosen = LibraryEmbeddingIndex.selection(of: hits, for: query, count: limit)
        guard !chosen.isEmpty else { return "Nothing found." }
        let byURL = Dictionary(
            books.map { ($0.epubURL, $0) }, uniquingKeysWith: { first, _ in first }
        )
        return render(chosen.compactMap { hit in
            byURL[hit.epubURL].map {
                ($0, hit.chapterIdx, hit.paragraphIdx, hit.text ?? "")
            }
        })
    }

    private func findText(_ arguments: Arguments) async throws -> String {
        // The space ends the last word, which would otherwise match as the
        // start of a longer one.
        guard let query = FullTextQuery(try text(arguments.query, "query") + " ") else {
            throw Failure("The query has no words in it.")
        }
        let limit = clamp(arguments.limit, 12, 30)
        let index = try textIndex()
        if let id = arguments.book {
            let book = try self.book(id)
            let found = try await index.passages(
                matching: query, in: book.id, limit: limit, offset: max(arguments.offset ?? 0, 0)
            )
            guard !found.isEmpty else { return "No passage in this book has these words." }
            return render(found.map { (book, $0.chapterIdx, $0.paragraphIdx, $0.text) })
        }
        let byID = Dictionary(
            try books().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let matches = try await index.books(matching: query).filter { byID[$0.libraryID] != nil }
        guard !matches.isEmpty else { return "No passage in the library has these words." }
        var found: [(LibraryBook, Int, Int, String)] = []
        for match in matches where found.count < limit {
            guard let book = byID[match.libraryID] else { continue }
            for passage in try await index.passages(
                matching: query, in: book.id, limit: min(3, limit - found.count)
            ) {
                found.append((book, passage.chapterIdx, passage.paragraphIdx, passage.text))
            }
        }
        let counts = matches.prefix(30).compactMap { match in
            byID[match.libraryID].map { "- \($0.title): \(match.count) (book \($0.id))" }
        }
        let more = matches.count > 30 ? "\n- and \(matches.count - 30) more books" : ""
        let total = matches.reduce(0) { $0 + $1.count }
        return """
            \(total) matching passages in \(matches.count) books, most first:
            \(counts.joined(separator: "\n"))\(more)

            Examples:

            \(render(found))
            """
    }

    private func listBooks(_ arguments: Arguments) throws -> String {
        let wanted = FullTextTokenizer.words(in: arguments.query ?? "").map(\.folded)
        let found = try books().filter { book in
            let words = FullTextTokenizer.foldedText(book.title + " " + (book.author ?? ""))
            return wanted.allSatisfy { words.contains($0) }
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        guard !found.isEmpty else { return "No book's title or author has all these words." }
        let offset = max(arguments.offset ?? 0, 0)
        let page = found.dropFirst(offset).prefix(clamp(arguments.limit, 50, 200))
        let lines = page.map { "- \(name(of: $0))\($0.isPDF ? " [PDF]" : "") (book \($0.id))" }
        let end = offset + page.count
        let more = end < found.count ? "\nGo on with offset \(end)." : ""
        return "\(found.count) books.\n" + lines.joined(separator: "\n") + more
    }

    private func listChapters(_ arguments: Arguments) async throws -> String {
        let book = try self.book(text(arguments.book, "book"))
        let chapters = try await textIndex().chapters(of: book.id)
        guard !chapters.isEmpty else {
            throw Failure("Humanist hasn't read this book's text yet, or it has none.")
        }
        let offset = max(arguments.offset ?? 0, 0)
        let page = chapters.dropFirst(offset).prefix(clamp(arguments.limit, 100, 300))
        let lines = page.map {
            "- \(book.isPDF ? "page \($0.index + 1), " : "")chapter \($0.index): "
                + "\($0.passageCount) passages, begins \"\(shortened($0.opening, to: 80))\""
        }
        let end = offset + page.count
        let more = end < chapters.count ? "\nGo on with offset \(end)." : ""
        return "\(name(of: book))\n" + lines.joined(separator: "\n") + more
    }

    private func readPassages(_ arguments: Arguments) async throws -> String {
        let book = try self.book(text(arguments.book, "book"))
        guard let chapter = arguments.chapter else { throw Failure("chapter is missing.") }
        let start = max(arguments.paragraph ?? 0, 0)
        let limit = clamp(arguments.limit, 10, 40)
        let found = try await textIndex().passages(
            of: book.id, chapter: chapter, from: start, limit: limit + 1
        )
        guard !found.isEmpty else {
            return "Nothing there. Call list_chapters to see which chapters have text."
        }
        let next = found.count > limit
            ? "Go on with paragraph \(found[limit].paragraphIdx)." : "The chapter ends here."
        return render(found.prefix(limit).map {
            (book, $0.chapterIdx, $0.paragraphIdx, $0.text)
        }) + "\n\n" + next
    }

    private func citePassage(_ arguments: Arguments) throws -> String {
        let book = try self.book(text(arguments.book, "book"))
        let file = book.isPDF ? nil : try? CitableBook(epubURL: book.epubURL)
        let reference = file?.reference?.corrected(title: book.title, author: book.author)
            ?? BookReference(title: book.title, author: book.author)
        var place: CitationPlace?
        if let chapter = arguments.chapter {
            place = book.isPDF ? .other("p. \(chapter + 1)")
                : file?.place(chapter: chapter, paragraph: max(arguments.paragraph ?? 0, 0))
        }
        let missing = arguments.chapter != nil && place == nil
            ? "\n\nThis book doesn't say on which printed page the passage is." : ""
        return CitationStyle.allCases.map {
            "\($0.name): \($0.cite(reference, at: place).markdown)"
        }.joined(separator: "\n") + missing
    }

    // MARK: - Library

    private func books() throws -> [LibraryBook] {
        let modified = Self.modified(catalog)
        if let listed, listed.modified == modified { return listed.books }
        do {
            let books = try LibraryBook.all(inCatalog: catalog)
            listed = (modified, books)
            return books
        } catch {
            throw Failure("Humanist's list of books can't be read: \(error.localizedDescription)")
        }
    }

    private func book(_ id: String) throws -> LibraryBook {
        guard let uuid = UUID(uuidString: id),
              let book = try books().first(where: { $0.id == uuid })
        else { throw Failure("No book has the id \(id). list_books gives the ids.") }
        return book
    }

    private func textIndex() throws -> FullTextIndex {
        if let fullText { return fullText }
        let index = try FullTextIndex(readingFrom: fullTextURL)
        fullText = index
        return index
    }

    private func open(
        _ books: [LibraryBook], backend: any EmbeddingBackend
    ) -> (LibraryEmbeddingIndex, LibraryKeywordIndex) {
        let key = IndexKey(
            backend: backend.identifier, dimension: backend.dimension,
            catalog: Self.modified(catalog), sidecars: Self.modified(sidecars.baseDirectory)
        )
        if let opened, opened.key == key { return (opened.index, opened.words) }
        let index = LibraryEmbeddingIndex.build(
            books: books, backend: backend, store: sidecars, makesMissing: false
        )
        let words = LibraryKeywordIndex(books: books, store: sidecars, makesMissing: false)
        opened = (key, index, words)
        return (index, words)
    }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    // MARK: - Text

    private func hit(
        _ passage: FullTextIndex.Passage, in book: LibraryBook
    ) -> LibraryEmbeddingIndex.Hit {
        .init(
            epubURL: book.epubURL, bookTitle: book.title, bookAuthor: book.author,
            chapterIdx: passage.chapterIdx, paragraphIdx: passage.paragraphIdx,
            text: passage.text, score: 0
        )
    }

    private func name(of book: LibraryBook) -> String {
        guard let author = book.author, !author.isEmpty else { return book.title }
        return "\(book.title), by \(author)"
    }

    /// Passages under the name of their book, in the order given.
    private func render(_ passages: [(LibraryBook, Int, Int, String)]) -> String {
        var out: [String] = []
        var current: UUID?
        for (book, chapter, paragraph, text) in passages {
            if book.id != current {
                out.append("## \(name(of: book))\nbook \(book.id)")
                current = book.id
            }
            let link = BookLink(bookID: book.id, chapterIdx: chapter, paragraphIdx: paragraph)
            let page = book.isPDF ? "page \(chapter + 1), " : ""
            out.append("""
                [\(page)chapter \(chapter), paragraph \(paragraph)](\(link.url))
                \(shortened(text, to: 4_000))
                """)
        }
        return out.joined(separator: "\n\n")
    }

    private func shortened(_ text: String, to length: Int) -> String {
        text.count > length ? text.prefix(length) + "…" : text
    }

    private func text(_ value: String?, _ name: String) throws -> String {
        let value = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !value.isEmpty else { throw Failure("\(name) is missing.") }
        return value
    }

    private func clamp(_ value: Int?, _ usual: Int, _ most: Int) -> Int {
        min(max(value ?? usual, 1), most)
    }
}
