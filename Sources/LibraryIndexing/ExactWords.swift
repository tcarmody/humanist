import Foundation

/// The words of a question worth looking up as written: names, numbers,
/// technical terms and quoted phrases. How rare a word is in the books
/// decides, not a list of what counts as a term.
public struct ExactWords: Sendable, Equatable {
    /// Each a word, or the words of a quoted phrase.
    let phrases: [[String]]

    /// Nil when the question holds nothing to look up.
    public init?(question: String) {
        var phrases: [[String]] = []
        func add(_ words: [String]) {
            if !words.isEmpty, !phrases.contains(words) { phrases.append(words) }
        }
        // Text at odd places stands between quotation marks.
        let parts = question.split(omittingEmptySubsequences: false) { "\"“”„«»".contains($0) }
        for (index, part) in parts.enumerated() {
            let words = FullTextTokenizer.words(in: String(part)).map(\.folded)
            if index % 2 == 1, index < parts.count - 1 {
                add(words)
            } else {
                for word in words where word.count > 1 && !Self.common.contains(word) { add([word]) }
            }
        }
        guard !phrases.isEmpty else { return nil }
        self.phrases = phrases
    }

    /// Words of the question itself, and those that say nothing.
    private static let common: Set<String> = [
        "a", "about", "according", "after", "all", "also", "an", "and", "any", "are", "as",
        "at", "author", "authors", "be", "been", "before", "between", "book", "books", "but",
        "by", "can", "chapter", "could", "describe", "did", "discuss", "do", "does", "each",
        "every", "explain", "find", "for", "from", "give", "had", "has", "have", "he", "her",
        "his", "how", "if", "in", "into", "is", "it", "its", "library", "list", "many", "me",
        "mean", "mention", "mentioned", "mentions", "more", "most", "much", "my", "no", "not",
        "of", "on", "one", "or", "other", "our", "out", "over", "passage", "passages", "said",
        "say", "says", "she", "should", "so", "some", "such", "tell", "than", "that", "the",
        "their", "them", "then", "there", "these", "they", "this", "those", "to", "was", "we",
        "were", "what", "when", "where", "which", "while", "who", "whom", "whose", "why",
        "will", "with", "would", "write", "writes", "you", "your",
    ]
}

extension FullTextIndex {
    /// A passage of any book, for a list ranked across the library.
    public struct RankedPassage: Sendable, Equatable {
        public let libraryID: UUID
        public let passage: Passage
    }

    /// A word in more passages than this says little, and ranking all of
    /// them takes long.
    static let maxPassagesPerWord = 20_000

    /// The passages that hold the most, and the rarest, of the words.
    ///
    /// - Parameter allowed: The books to look in; nil for all.
    public func passages(
        with words: ExactWords, among allowed: Set<UUID>? = nil, limit: Int
    ) throws -> [RankedPassage] {
        let telling = try words.phrases.filter { phrase in
            // A phrase is as rare as its rarest word, or rarer.
            let counts = try phrase.map(passageCount(of:))
            return counts.min().map { (1...Self.maxPassagesPerWord).contains($0) } ?? false
        }
        guard !telling.isEmpty, allowed?.isEmpty != true else { return [] }
        let expression = telling
            .map { "\"" + $0.joined(separator: " ") + "\"" }.joined(separator: " OR ")
        var values: [SQLiteConnection.Value] = [.text(expression)]
        var scope = ""
        if let allowed {
            // One JSON value, because the number of parameters is limited.
            let ids = "[" + allowed.map { "\"\($0.uuidString)\"" }.joined(separator: ",") + "]"
            scope = """
                AND rowid >> \(Self.positionBits) IN (
                    SELECT id FROM books WHERE library_id IN (SELECT value FROM json_each(?))
                )
                """
            values.append(.text(ids))
        }
        values.append(.int(Int64(limit)))
        var out: [RankedPassage] = []
        try db.run(
            """
            SELECT books.library_id, p.chapter, p.paragraph, p.anchor, p.text FROM (
                SELECT rowid AS id, rank AS score FROM passage_words
                WHERE passage_words MATCH ? \(scope)
                ORDER BY rank LIMIT ?
            ) AS hits
            JOIN passages AS p ON p.id = hits.id
            JOIN books ON books.id = hits.id >> \(Self.positionBits)
            ORDER BY hits.score, hits.id
            """,
            values
        ) {
            guard let id = $0.text(0).flatMap(UUID.init(uuidString:)) else { return }
            out.append(RankedPassage(libraryID: id, passage: Passage(
                chapterIdx: Int($0.int(1)), paragraphIdx: Int($0.int(2)),
                anchorID: $0.text(3), text: $0.text(4) ?? ""
            )))
        }
        return out
    }

    /// In how many passages a word stands. Read from the index's own word
    /// list, without going through the passages.
    private func passageCount(of word: String) throws -> Int {
        try db.run("""
            CREATE VIRTUAL TABLE IF NOT EXISTS temp.word_counts
            USING fts5vocab(main, passage_words, row)
            """)
        var count = 0
        try db.run("SELECT doc FROM temp.word_counts WHERE term = ?", [.text(word)]) {
            count = Int($0.int(0))
        }
        return count
    }
}
