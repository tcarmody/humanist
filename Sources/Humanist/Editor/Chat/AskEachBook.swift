import EPUB
import Foundation
import LibraryIndexing

/// Library chat's other mode: the question goes to each book by itself, for
/// one answer per book in place of a blend.
enum AskEachBook {
    /// Every book is a request of its own, so there is a limit.
    static let mostBooks = 12
    /// How many books are asked when the user chose none.
    static let booksFromLibrary = 8
    static let passagesPerBook = 8

    struct Book: Equatable, Sendable {
        let url: URL
        let title: String
        let author: String?

        var name: String { author.map { "\(title), by \($0)" } ?? title }
    }

    /// The books to ask, those with the closest passages first. Every passage
    /// counts, the closest most: by its best passage alone, a novel with one
    /// line about a promise comes before a book about promises.
    ///
    /// `hits` are the best passages in the books chosen, or in the whole
    /// library when `chosen` is nil. Chosen books without a passage among
    /// them are asked too, last; other copies of a book are not, unless the
    /// user chose them.
    static func books(
        for hits: [LibraryEmbeddingIndex.Hit], chosen: [Book]?
    ) -> (asked: [Book], leftOut: [Book]) {
        var weights: [URL: Double] = [:]
        for (place, hit) in hits.enumerated() {
            weights[hit.epubURL.canonicalForFile, default: 0] += 1 / Double(60 + place)
        }
        let ranked = hits.enumerated().map { place, hit in
            (place, hit, weights[hit.epubURL.canonicalForFile] ?? 0)
        }.sorted { ($1.2, $0.0) < ($0.2, $1.0) }.map(\.1)

        var found: [Book] = [], urls: Set<URL> = [], names: Set<String> = []
        for hit in ranked where urls.insert(hit.epubURL.canonicalForFile).inserted {
            let name = DuplicateDetector.normalizeTitle(hit.bookTitle)
                + "\n" + DuplicateDetector.normalizeAuthor(hit.bookAuthor ?? "")
            let isCopy = !names.insert(name).inserted
            guard chosen != nil || !isCopy else { continue }
            found.append(Book(url: hit.epubURL, title: hit.bookTitle, author: hit.bookAuthor))
        }
        guard let chosen else { return (Array(found.prefix(booksFromLibrary)), []) }
        found += chosen.filter { !urls.contains($0.url.canonicalForFile) }
        return (Array(found.prefix(mostBooks)), Array(found.dropFirst(mostBooks)))
    }

    // MARK: - Prompts

    /// What the model answers when the passages don't bear on the question.
    private static let nothing = "NOTHING"

    static func systemPrompt(longForm: Bool) -> String {
        """
        You are a research assistant. The user asks each of several books the same \
        question, one at a time, to compare them afterwards. You see passages from one of \
        the books.

        Say what this book says about the question: its claim, in its own terms, and where \
        its view shifts between passages. Quote a few telling words. Keep to the passages; \
        don't add what you know from elsewhere, and don't mention other books. If the book \
        reports someone else's view, say whose it is.

        After each claim put the label of its passage exactly as given, for example \
        [book:0 chapter:3 para:12]. Begin with the answer itself. The title is shown above \
        it already. Don't list the labels at the end.

        If the book has no view on the question, reply with the single word \(nothing). \
        That includes passages that only use its words in passing: "I promise you'll enjoy \
        this" says nothing about what a promise is.

        \(longForm ? "Write up to three paragraphs." : "Write one paragraph.")
        """
    }

    static func prompt(question: String, earlier: String?, book: Book, passages: String) -> String {
        """
        The book is "\(book.title)"\(book.author.map { " by \($0)" } ?? "").

        Passages:
        \(passages)

        \(earlier.map { "The user asked before: \($0)\n\n" } ?? "")Question: \(question)
        """
    }

    /// "(label; label)" without the brackets, which would be left empty once
    /// the labels become links.
    static func withoutBracketsAroundLabels(_ text: String) -> String {
        let label = #"\[book:\d+\s+chapter:\d+(?:\s+para:\d+)?\]"#
        return text.replacingOccurrences(
            of: "(\(label))(?:\\s|[,;]|and)+(?=\(label))", with: "$1 ", options: .regularExpression
        ).replacingOccurrences(
            of: "\\(\\s*(\(label)(?: \(label))*)\\s*\\)", with: "$1", options: .regularExpression
        )
    }

    /// The model's answer under the book's name. Nil when the book has
    /// nothing to say.
    static func message(for answer: String, from book: Book) -> String? {
        // Some models list the labels again at the end.
        let answer = answer.replacingOccurrences(
            of: #"\n\W*(?:Labels|Sources|Citations)\b\W*(?:\[book:[^\]]*\]\W*)*$"#, with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let word = answer.trimmingCharacters(in: .punctuationCharacters)
        guard !answer.isEmpty, word.uppercased() != nothing else { return nil }
        let author = book.author.map { "*\($0)*\n\n" } ?? ""
        return "### \(book.title)\n\n\(author)\(withoutBracketsAroundLabels(answer))"
    }

    /// What to say after the answers, if anything.
    static func closing(
        answered: Int, silent: [Book], unread: [Book], leftOut: [Book],
        failed: [Book] = [], error: String? = nil
    ) -> String? {
        func list(_ books: [Book]) -> String { books.map(\.title).joined(separator: "; ") }
        var parts: [String] = []
        if !silent.isEmpty {
            parts.append((answered == 0
                ? "None of these books says anything about this in the passages closest to it: "
                : "Nothing about this in the closest passages of: ") + list(silent) + ".")
        }
        if !unread.isEmpty {
            parts.append("Not indexed yet, so not asked: \(list(unread)).")
        }
        if !failed.isEmpty {
            parts.append("Couldn't get an answer (\(error ?? "unknown error")) from: "
                + list(failed) + ".")
        }
        if !leftOut.isEmpty {
            parts.append("Only \(mostBooks) books are asked at a time. Not asked: "
                + list(leftOut) + ".")
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }
}
