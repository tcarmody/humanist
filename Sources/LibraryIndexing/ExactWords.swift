import Foundation

/// The phrases a question puts between quotation marks: words the reader
/// wants found exactly as written.
///
/// Single words of a question were tried too. They pushed out passages that
/// say the same in other words: see
/// Tools/spike-results/exact-words-2026-12-29.md.
public struct ExactWords: Sendable, Equatable {
    /// The words of each phrase.
    let phrases: [[String]]

    /// Nil when the question quotes nothing.
    public init?(question: String) {
        var phrases: [[String]] = []
        // Text at odd places stands between quotation marks. After the last
        // place there is no closing mark.
        let parts = question.split(omittingEmptySubsequences: false) { "\"“”„«»".contains($0) }
        for (index, part) in parts.enumerated() where index % 2 == 1 && index < parts.count - 1 {
            let words = FullTextTokenizer.words(in: String(part)).map(\.folded)
            if !words.isEmpty, !phrases.contains(words) { phrases.append(words) }
        }
        guard !phrases.isEmpty else { return nil }
        self.phrases = phrases
    }
}

extension FullTextIndex {
    /// A passage of any book, for a list ranked across the library.
    public struct RankedPassage: Sendable, Equatable {
        public let libraryID: UUID
        public let passage: Passage
    }

    /// A phrase in more passages than this says little, and ranking all of
    /// them takes long.
    static let maxPassagesPerPhrase = 20_000

    /// The passages that hold the most, and the rarest, of the phrases.
    ///
    /// - Parameter allowed: The books to look in; nil for all.
    public func passages(
        with words: ExactWords, among allowed: Set<UUID>? = nil, limit: Int
    ) throws -> [RankedPassage] {
        let telling = try words.phrases.filter {
            (1...Self.maxPassagesPerPhrase).contains(try passageCount(of: $0))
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

    /// In how many passages a phrase stands, or one more than the limit.
    private func passageCount(of phrase: [String]) throws -> Int {
        var count = 0
        try db.run(
            """
            SELECT count(*) FROM (
                SELECT 1 FROM passage_words WHERE passage_words MATCH ? LIMIT ?
            )
            """,
            [.text("\"" + phrase.joined(separator: " ") + "\""),
             .int(Int64(Self.maxPassagesPerPhrase + 1))]
        ) { count = Int($0.int(0)) }
        return count
    }
}
