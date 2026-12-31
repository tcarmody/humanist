import AI
import EPUB
import Foundation
import LibraryIndexing

/// `search_notes`: what the user has highlighted and written, for library
/// chat.
extension LibraryChatTools {

    /// Whether library chat may read the user's marks. On unless turned off.
    static let readsNotesKey = "humanist.chat.readsNotes"
    static var readsNotes: Bool {
        UserDefaults.standard.object(forKey: readsNotesKey) as? Bool ?? true
    }

    struct SearchNotesArgs: Decodable {
        var query: String?
        /// `[book:N]` index, for the marks in one book.
        var book: Int?
        /// Leave out highlights without a note.
        var notesOnly: Bool?
        var limit: Int?

        private enum CodingKeys: String, CodingKey {
            case query, book, limit
            case notesOnly = "notes_only"
        }
    }

    static let searchNotesTool: Tool = {
        let schemaJSON = """
        {
          "type": "object",
          "properties": {
            "query": {
              "type": "string",
              "description": "A topic or question. Marks closest to it in meaning come first. Leave out for the latest marks."
            },
            "book": {
              "type": "integer",
              "description": "Optional [book:N] index from this conversation turn, for the marks in that book only."
            },
            "notes_only": {
              "type": "boolean",
              "description": "Only marks the user wrote a note on."
            },
            "limit": {
              "type": "integer",
              "description": "Marks to return. Defaults to 20, at most 50."
            }
          }
        }
        """
        return Tool(
            name: "search_notes",
            description: """
                Look through the passages the user has highlighted and the \
                notes the user wrote on them, in every book. Call this when \
                the user asks about their own reading: what they marked, \
                highlighted, noted or thought about something.
                """,
            inputSchema: Data(schemaJSON.utf8)
        )
    }()

    /// The system prompt's entry for this tool.
    static let searchNotesGuidance = """
          • `search_notes(query?, book?, notes_only?, limit?)` finds \
            what **the user** has highlighted, and the notes the user \
            wrote. Use it when the question is about their own marks, \
            notes or reading. A highlight is the book's words; a note is \
            the user's. Keep the two apart in your answer, and cite the \
            passage a note is on.
        """

    static var tools: [Tool] { readsNotes ? allTools + [searchNotesTool] : allTools }

    /// Whether a question asks about the user's own marks, so that they are
    /// looked up without waiting for the model to do it.
    static func asksAboutNotes(_ question: String) -> Bool {
        let marks = "(?:marked|marks|highlight\\w*|annotat\\w*|underlined|notes?|noted)"
        let pattern = "\\b(?:i|my|i['\u{2019}]ve)\\b(?:\\W+\\w+){0,3}?\\W+\(marks)\\b"
            + "|\\b(?:notes|highlights|marks|annotations)\\b(?:\\W+\\w+){0,2}?\\W+i\\b"
        return question.range(
            of: pattern, options: [.regularExpression, .caseInsensitive]
        ) != nil
    }

    /// One mark with the book it is in.
    struct FoundMark: Sendable {
        let entry: LibraryEntry
        let mark: Annotation

        /// What is compared with the question.
        var words: String {
            [mark.passageText, mark.note].compactMap(\.self).joined(separator: "\n")
        }
    }

    /// Runs one `search_notes` call. `embed` gives vectors for the marks'
    /// words and `queryVector` the question's; without them marks are
    /// compared by their words.
    @MainActor
    static func searchNotes(
        _ args: SearchNotesArgs,
        entries: [LibraryEntry],
        scope: Set<URL>?,
        excluded: Set<URL>,
        registry: TurnBookRegistry,
        search: LibrarySearchModel?,
        store: ReadingStore = .shared,
        maxParaChars: Int,
        queryVector: [Float]?,
        embed: ([String]) async -> [[Float]]?
    ) async throws -> (text: String, hits: [LibraryEmbeddingIndex.Hit]) {
        var allowed = entriesInScope(entries, scope: scope, excluded: excluded)
        if let book = args.book {
            guard registry.ordered.indices.contains(book) else {
                throw FindTextError.unknownBook(book)
            }
            let path = registry.ordered[book].url.canonicalForFile
            allowed = allowed.filter { $0.epubURL.canonicalForFile == path }
        }
        let byID = Dictionary(allowed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let books = await NotesModel.read(allowed.compactMap(NotesModel.Source.init), from: store)
        var marks: [FoundMark] = books.flatMap { book -> [FoundMark] in
            guard let entry = book.entryID.flatMap({ byID[$0] }) else { return [] }
            return book.marks.map { FoundMark(entry: entry, mark: $0) }
        }.filter { found in
            !found.words.isEmpty
                && (args.notesOnly != true || found.mark.note?.isEmpty == false)
        }
        guard !marks.isEmpty else {
            return ("The user has no highlights or notes in these books.", [])
        }
        marks.sort { $0.mark.updatedAt > $1.mark.updatedAt }

        let total = marks.count
        let limit = min(max(args.limit ?? 20, 1), 50)
        let query = args.query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var order = "all of them, latest first"
        if total > limit {
            order = "the latest \(limit)"
            if !query.isEmpty {
                let vectors = queryVector == nil ? nil : await embed(marks.map(\.words))
                marks = ranked(marks, for: query, queryVector: queryVector, vectors: vectors)
                order = "the \(limit) closest to \"\(query)\""
            }
        }

        var lines: [String] = [], hits: [LibraryEmbeddingIndex.Hit] = []
        for found in marks.prefix(limit) {
            let (entry, mark) = (found.entry, found.mark)
            let index = registry.index(
                for: entry.epubURL, title: entry.title, author: entry.author
            )
            let paragraph = await search?.paragraph(of: mark, in: entry.id)
            var line = "[book:\(index) chapter:\(mark.chapterIdx)"
                + (paragraph.map { " para:\($0)" } ?? "") + "]"
                + " marked \(mark.createdAt.formatted(.iso8601.year().month().day()))"
            if let text = mark.passageText {
                line += "\n  • Highlighted: \(text.prefix(maxParaChars))"
            }
            if let note = mark.note, !note.isEmpty {
                line += "\n  • The user's note: \(note.prefix(maxParaChars))"
            }
            lines.append(line)
            hits.append(.init(
                epubURL: entry.epubURL, bookTitle: entry.title, bookAuthor: entry.author,
                chapterIdx: mark.chapterIdx, paragraphIdx: paragraph ?? -1,
                text: mark.passageText, score: 0
            ))
        }
        let names = registry.ordered.enumerated().map { index, book in
            "[book:\(index)] \"\(book.title)\"" + (book.author.map { " — \($0)" } ?? "")
        }
        return ("""
            The user's own highlights and notes: \(total) in \
            \(Set(marks.map(\.entry.id)).count) books. Below are \(order).

            Books in scope so far:
            \(names.joined(separator: "\n"))

            \(lines.joined(separator: "\n"))

            Whenever you mention one of these, put its label after it exactly as \
            given, such as \(lines[0].prefix { $0 != "]" })]. The user sees a link.
            """, hits)
    }

    /// Closest first. A mark with a word of the question in it moves up.
    static func ranked(
        _ marks: [FoundMark], for query: String, queryVector: [Float]?, vectors: [[Float]]?
    ) -> [FoundMark] {
        func words(_ text: String) -> Set<String> {
            Set(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 }.map(String.init))
        }
        func length(_ vector: [Float]) -> Float {
            vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        }
        let wanted = words(query)
        let scores = marks.enumerated().map { index, found -> Float in
            let shared = Float(wanted.intersection(words(found.words)).count)
                / Float(max(wanted.count, 1))
            guard let queryVector, let vectors, vectors.count == marks.count,
                  vectors[index].count == queryVector.count else { return shared }
            let dot = zip(queryVector, vectors[index]).reduce(Float(0)) { $0 + $1.0 * $1.1 }
            let lengths = length(queryVector) * length(vectors[index])
            return (lengths > 0 ? dot / lengths : 0) + 0.2 * shared
        }
        return zip(marks, scores).enumerated()
            .sorted { ($0.element.1, -$0.offset) > ($1.element.1, -$1.offset) }
            .map(\.element.0)
    }
}
