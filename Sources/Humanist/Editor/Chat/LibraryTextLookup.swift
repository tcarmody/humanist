import Foundation
import AI
import EPUB  // canonicalForFile
import LibraryIndexing

/// `find_text`: exact words and phrases, looked up in the index behind
/// the Library window's Inside Books search. The other library tools
/// rank by meaning or by known names, so they can miss a passage that
/// contains the very words the user asked about.
extension LibraryChatTools {

    struct FindTextArgs: Decodable {
        let query: String
        /// `[book:N]` index, to look inside one book.
        let book: Int?
        let limit: Int?
        let offset: Int?
    }

    static let findTextTool: Tool = {
        let schemaJSON = """
        {
          "type": "object",
          "properties": {
            "query": {
              "type": "string",
              "description": "Words that must all appear in one paragraph. Put double quotes around an exact phrase, e.g. \\"speech act\\" Austin. Capitals and accents are ignored; other word forms are not matched."
            },
            "book": {
              "type": "integer",
              "description": "Optional [book:N] index from this conversation turn, to search only that book."
            },
            "limit": {
              "type": "integer",
              "description": "Paragraphs to return. Defaults to 12, at most 30."
            },
            "offset": {
              "type": "integer",
              "description": "With book: how many matching paragraphs to skip, to read further results."
            }
          },
          "required": ["query"]
        }
        """
        return Tool(
            name: "find_text",
            description: """
                Find exact words or a quoted phrase in the full text of \
                every book, including books and PDFs the other tools don't \
                cover. Returns how many paragraphs match in each book, and \
                a sample with [book:N chapter:M para:K] markers. Call this to:

                  • locate or check a quotation
                  • find a rare term, or a name search_topic doesn't know
                  • count how widely a word or phrase is used
                  • confirm that something really isn't in the library

                It matches words, not meaning. Use search_library for ideas \
                that may be phrased differently.
                """,
            inputSchema: Data(schemaJSON.utf8)
        )
    }()

    static let allTools = [searchLibraryTool, searchTopicTool, findTextTool]

    /// The system prompt's entry for this tool.
    static let findTextGuidance = """
          • `find_text(query, book?, limit?, offset?)` finds **exact \
            words** in the full text of every book. Put double quotes \
            around a phrase. Use it to locate or check a quotation, to \
            find a rare term, or to count uses of a word, and call it \
            before saying that a phrase doesn't appear in the library. \
            Its counts are paragraphs, not occurrences.
        """

    enum FindTextError: Error, LocalizedError {
        case unavailable
        case emptyQuery
        case unknownBook(Int)

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "The library's text index isn't available"
            case .emptyQuery:
                return "The query has no words in it"
            case .unknownBook(let index):
                return "[book:\(index)] hasn't come up in this turn"
            }
        }
    }

    private static let booksPerLookup = 20

    /// Runs one `find_text` call. `scope` nil means every book.
    @MainActor
    static func findText(
        inputJSON: Data,
        entries: [LibraryEntry],
        scope: Set<URL>?,
        excluded: Set<URL>,
        registry: TurnBookRegistry,
        search: LibrarySearchModel?,
        maxParaChars: Int
    ) async throws -> (text: String, hits: [LibraryEmbeddingIndex.Hit]) {
        guard let search else { throw FindTextError.unavailable }
        let args = try JSONDecoder().decode(FindTextArgs.self, from: inputJSON)
        // The space finishes the last word, which would otherwise match
        // as a prefix.
        guard let query = FullTextQuery(args.query + " ") else {
            throw FindTextError.emptyQuery
        }
        var allowed = entriesInScope(entries, scope: scope, excluded: excluded)
        if let book = args.book {
            guard registry.ordered.indices.contains(book) else {
                throw FindTextError.unknownBook(book)
            }
            let path = registry.ordered[book].url.canonicalForFile
            allowed = allowed.filter { $0.epubURL.canonicalForFile == path }
        }
        let limit = min(max(args.limit ?? 12, 1), 30)
        let oneBook = args.book != nil
        let results = try await search.results(
            for: query, among: Set(allowed.map(\.id)), limit: booksPerLookup,
            passagesPerBook: oneBook ? limit : LibrarySearchModel.passagesPerBook,
            offset: oneBook ? max(args.offset ?? 0, 0) : 0
        )
        return renderFindTextResult(
            input: args.query, query: query, results: results, entries: allowed,
            limit: limit, coverageNote: search.coverageNote,
            registry: registry, maxParaChars: maxParaChars
        )
    }

    /// Passages with the exact words of a question, for ranking together
    /// with those that are close in meaning. Empty when the index can't be
    /// used: the search by meaning still answers.
    @MainActor
    static func exactPassages(
        for question: String,
        entries: [LibraryEntry],
        scope: Set<URL>?,
        excluded: Set<URL>,
        search: LibrarySearchModel?,
        limit: Int
    ) async -> [LibraryEmbeddingIndex.Hit] {
        guard let search, let words = ExactWords(question: question) else { return [] }
        let allowed = entriesInScope(entries, scope: scope, excluded: excluded)
        let byID = Dictionary(
            allowed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let isWhole = allowed.count == entries.count
        let found = (try? await search.passages(
            with: words, among: isWhole ? nil : Set(byID.keys), limit: limit
        )) ?? []
        return found.compactMap { match in
            guard let entry = byID[match.libraryID] else { return nil }
            return LibraryEmbeddingIndex.Hit(
                epubURL: entry.epubURL, bookTitle: entry.title, bookAuthor: entry.author,
                chapterIdx: match.passage.chapterIdx, paragraphIdx: match.passage.paragraphIdx,
                textHash: "", text: match.passage.text, score: 0
            )
        }
    }

    private static func entriesInScope(
        _ entries: [LibraryEntry], scope: Set<URL>?, excluded: Set<URL>
    ) -> [LibraryEntry] {
        // Resolving thousands of paths takes a moment; most chats have
        // no scope.
        guard scope != nil || !excluded.isEmpty else { return entries }
        let included = scope.map { Set($0.map(\.canonicalForFile)) }
        let excluded = Set(excluded.map(\.canonicalForFile))
        return entries.filter {
            let url = $0.epubURL.canonicalForFile
            return (included?.contains(url) ?? true) && !excluded.contains(url)
        }
    }

    static func renderFindTextResult(
        input: String,
        query: FullTextQuery,
        results: LibrarySearchModel.Results,
        entries: [LibraryEntry],
        limit: Int,
        coverageNote: String?,
        registry: TurnBookRegistry,
        maxParaChars: Int
    ) -> (text: String, hits: [LibraryEmbeddingIndex.Hit]) {
        let note = coverageNote.map { "\n\nNote: \($0)" } ?? ""
        guard !results.books.isEmpty else {
            return ("find_text(\(input)) found no matching paragraphs.\(note)", [])
        }
        let byID = Dictionary(
            entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        var bookLines: [String] = []
        var paragraphLines: [String] = []
        var hits: [LibraryEmbeddingIndex.Hit] = []
        for book in results.books {
            guard let entry = byID[book.id] else { continue }
            let index = registry.index(
                for: entry.epubURL, title: entry.title, author: entry.author
            )
            let author = entry.author.flatMap { $0.isEmpty ? nil : " — \($0)" } ?? ""
            // PDFs have no chapters; the page stands in, from 0.
            let kind = entry.isPDF ? ", PDF: chapter M is page M+1" : ""
            bookLines.append(
                "[book:\(index)] \"\(entry.title)\"\(author) (\(book.count) matching\(kind))"
            )
            for passage in book.passages.prefix(limit - hits.count) {
                let text = query.excerpt(of: passage.text, length: maxParaChars).text
                paragraphLines.append(
                    "[book:\(index) chapter:\(passage.chapterIdx) para:\(passage.paragraphIdx)]\n  • \(text)"
                )
                hits.append(LibraryEmbeddingIndex.Hit(
                    epubURL: entry.epubURL,
                    bookTitle: entry.title,
                    bookAuthor: entry.author,
                    chapterIdx: passage.chapterIdx,
                    paragraphIdx: passage.paragraphIdx,
                    textHash: "",
                    text: text,
                    score: 0
                ))
            }
        }
        let more = results.bookCount - results.books.count
        if more > 0 { bookLines.append("…and \(more) more books with fewer matches.") }
        return ("""
            find_text(\(input)) matches \(results.passageCount) paragraphs in \
            \(results.bookCount) books.

            Books, most matches first:
            \(bookLines.joined(separator: "\n"))

            Matching paragraphs (\(hits.count) shown):
            \(paragraphLines.joined(separator: "\n"))\(note)
            """, hits)
    }
}
