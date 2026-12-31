import Foundation
import EPUB
import PDFIngest

/// Every passage of every book, searchable by word or exact phrase.
///
/// One SQLite database per Mac, never in a synced folder: file sync
/// can corrupt a live database, and this one can always be rebuilt
/// from the books.
public actor FullTextIndex {
    /// A book's text, read off disk and ready to store.
    public struct BookText: Sendable {
        struct Passage: Sendable {
            let chapterIdx: Int
            let paragraphIdx: Int
            let anchorID: String?
            let text: String
            let folded: String
        }
        let stamp: FileStamp
        let passages: [Passage]
        /// Whether any chapter needed `LooseText`, which the first version
        /// of the index didn't have.
        let hasLooseText: Bool

        public var passageCount: Int { passages.count }

        init(stamp: FileStamp, passages: [Passage], hasLooseText: Bool) {
            self.stamp = stamp
            self.passages = passages
            self.hasLooseText = hasLooseText
        }

        /// Opens the EPUB, so call it off the main thread.
        public init(epubURL: URL) throws {
            // Stamp first: an edit during the read then looks newer
            // than the index and gets picked up next time.
            stamp = try FileStamp(url: epubURL)
            var passages: [Passage] = []
            var hasLooseText = false
            for (chapterIdx, xhtml) in try EPUBTextReader
                .chapters(epubURL: epubURL).enumerated() {
                guard let xhtml else { continue }
                if !hasLooseText {
                    hasLooseText = ParagraphExtractor.readsLooseText(in: xhtml)
                }
                for (paragraphIdx, item) in ParagraphExtractor
                    .searchablePassages(in: xhtml).enumerated() {
                    let folded = FullTextTokenizer.foldedText(item.text)
                    guard !folded.isEmpty else { continue }
                    passages.append(Passage(
                        chapterIdx: chapterIdx,
                        paragraphIdx: paragraphIdx,
                        anchorID: item.anchorID,
                        text: item.text,
                        folded: folded
                    ))
                }
            }
            self.passages = passages
            self.hasLooseText = hasLooseText
        }

        /// A PDF's pages stand in for chapters. A scan without a text
        /// layer has no passages.
        public init(pdfURL: URL) throws {
            stamp = try FileStamp(url: pdfURL)
            var passages: [Passage] = []
            try PDFFile.forEachPageText(of: pdfURL) { page, text in
                try Task.checkCancellation()
                for (number, item) in PDFPassages.split(text).enumerated() {
                    let folded = FullTextTokenizer.foldedText(item.text)
                    guard !folded.isEmpty else { continue }
                    passages.append(Passage(
                        chapterIdx: page, paragraphIdx: number, anchorID: nil,
                        text: item.text, folded: folded
                    ))
                }
            }
            self.passages = passages
            hasLooseText = false
        }

        /// Reads a library book of either kind.
        init(bookURL: URL) throws {
            if bookURL.pathExtension.lowercased() == "pdf" {
                try self.init(pdfURL: bookURL)
            } else {
                try self.init(epubURL: bookURL)
            }
        }
    }

    /// Size and modification date: how the index notices that a book
    /// changed without reading it.
    public struct FileStamp: Sendable, Equatable {
        let size: Int64
        let modified: Double

        public init(url: URL) throws {
            let attributes = try FileManager.default
                .attributesOfItem(atPath: url.path)
            size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            modified = (attributes[.modificationDate] as? Date)?
                .timeIntervalSinceReferenceDate ?? 0
        }
    }

    public struct BookMatch: Sendable, Equatable {
        public let libraryID: UUID
        /// Number of matching passages.
        public let count: Int
    }

    public struct Passage: Sendable, Hashable {
        /// For a PDF, the page, from 0.
        public let chapterIdx: Int
        /// `ParagraphExtractor`'s numbering, or for a PDF the position
        /// in `PDFPassages.split`.
        public let paragraphIdx: Int
        /// Element to scroll to; nil when the chapter has no ids.
        public let anchorID: String?
        public let text: String
    }

    /// `~/Library/Application Support/Humanist/Search/passages.sqlite`
    public static var defaultURL: URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return support
            .appendingPathComponent("Humanist", isDirectory: true)
            .appendingPathComponent("Search", isDirectory: true)
            .appendingPathComponent("passages.sqlite")
    }

    /// Bump to discard and rebuild existing indexes.
    private static let schemaVersion: Int64 = 1

    /// How a book's text was read. Bump when `ParagraphExtractor` finds text
    /// it used to miss: each book is then read once more, and stored again
    /// only if that concerns it. Until then its old passages stay searchable.
    private static let readingVersion: Int64 = 1

    /// A passage's row id is its book's row id in the high bits and its
    /// position in the low bits. Counting matches per book then needs
    /// only the text index, and a book's rows form one range.
    static let positionBits: Int64 = 24

    let db: SQLiteConnection

    public init(url: URL = FullTextIndex.defaultURL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        do {
            db = try Self.open(url)
        } catch let error as SQLiteConnection.Failure where error.isDamaged {
            // Everything in it comes from the books, so start over.
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(atPath: url.path + suffix)
            }
            db = try Self.open(url)
        }
    }

    public struct NotReady: Error, LocalizedError {
        public var errorDescription: String? {
            "Humanist hasn't read the books' text yet. Open Humanist's Library window first."
        }
    }

    /// Opens an index that is there already, and changes nothing in it.
    public init(readingFrom url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw NotReady() }
        db = try SQLiteConnection(url: url, readOnly: true)
        var version: Int64 = 0
        try db.run("PRAGMA user_version") { version = $0.int(0) }
        guard version == Self.schemaVersion else { throw NotReady() }
    }

    private static func open(_ url: URL) throws -> SQLiteConnection {
        let db = try SQLiteConnection(url: url)
        // Lets searches run while another process is indexing.
        try db.run("PRAGMA journal_mode = WAL")
        try db.run("PRAGMA synchronous = NORMAL")
        try db.transaction {
            // Inside the transaction, so that two processes starting
            // together don't both rebuild.
            var version: Int64 = 0
            try db.run("PRAGMA user_version") { version = $0.int(0) }
            if version == schemaVersion {
                // Added later. Versions of the app without it can still use
                // the index.
                var hasReading = false
                try db.run(
                    "SELECT 1 FROM pragma_table_info('books') WHERE name = 'reading'"
                ) { _ in hasReading = true }
                if !hasReading {
                    try db.run("ALTER TABLE books ADD COLUMN reading INTEGER NOT NULL DEFAULT 0")
                }
                return
            }
            for table in ["passage_words", "passages", "books"] {
                try db.run("DROP TABLE IF EXISTS \(table)")
            }
            try db.run("""
                CREATE TABLE books (
                    id INTEGER PRIMARY KEY,
                    library_id TEXT NOT NULL UNIQUE,
                    size INTEGER NOT NULL,
                    modified REAL NOT NULL,
                    reading INTEGER NOT NULL DEFAULT 0
                )
                """)
            try db.run("""
                CREATE TABLE passages (
                    id INTEGER PRIMARY KEY,
                    chapter INTEGER NOT NULL,
                    paragraph INTEGER NOT NULL,
                    anchor TEXT,
                    text TEXT NOT NULL
                )
                """)
            // Contentless: the readable text is already in `passages`.
            try db.run("""
                CREATE VIRTUAL TABLE passage_words USING fts5(
                    words, content = '', contentless_delete = 1,
                    tokenize = 'unicode61 remove_diacritics 0'
                )
                """)
            try db.run("PRAGMA user_version = \(schemaVersion)")
        }
        return db
    }

    // MARK: - Indexing

    private enum State { case current, unchangedFile, changed }

    private func state(of libraryID: UUID, stamp: FileStamp) throws -> State {
        var state = State.changed
        try db.run(
            "SELECT size, modified, reading FROM books WHERE library_id = ?",
            [.text(libraryID.uuidString)]
        ) {
            guard $0.int(0) == stamp.size, $0.double(1) == stamp.modified else { return }
            state = $0.int(2) >= Self.readingVersion ? .current : .unchangedFile
        }
        return state
    }

    public func isCurrent(_ libraryID: UUID, stamp: FileStamp) throws -> Bool {
        try state(of: libraryID, stamp: stamp) == .current
    }

    /// Keeps what is stored for a book that a new reading doesn't change.
    /// False when there is something to store.
    private func confirm(_ book: BookText, for libraryID: UUID) throws -> Bool {
        guard !book.hasLooseText,
              try state(of: libraryID, stamp: book.stamp) != .changed
        else { return false }
        try db.run(
            "UPDATE books SET reading = ? WHERE library_id = ?",
            [.int(Self.readingVersion), .text(libraryID.uuidString)]
        )
        return true
    }

    /// Replace everything stored for one book.
    public func store(_ book: BookText, for libraryID: UUID) throws {
        try db.transaction {
            try delete(libraryID.uuidString)
            try db.run(
                "INSERT INTO books (library_id, size, modified, reading) VALUES (?, ?, ?, ?)",
                [.text(libraryID.uuidString), .int(book.stamp.size),
                 .double(book.stamp.modified), .int(Self.readingVersion)]
            )
            guard let bookRow = try bookRow(libraryID.uuidString) else { return }
            for (position, passage) in book.passages.enumerated() {
                let id = SQLiteConnection.Value.int(
                    bookRow << Self.positionBits | Int64(position)
                )
                try db.run(
                    """
                    INSERT INTO passages (id, chapter, paragraph, anchor, text)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    [id, .int(Int64(passage.chapterIdx)),
                     .int(Int64(passage.paragraphIdx)),
                     passage.anchorID.map { .text($0) } ?? .null,
                     .text(passage.text)]
                )
                try db.run(
                    "INSERT INTO passage_words (rowid, words) VALUES (?, ?)",
                    [id, .text(passage.folded)]
                )
            }
        }
    }

    /// Drop books that are no longer in the library. Returns how many.
    @discardableResult
    public func removeBooks(notIn libraryIDs: Set<UUID>) throws -> Int {
        let keep = Set(libraryIDs.map(\.uuidString))
        var gone: [String] = []
        try db.run("SELECT library_id FROM books") {
            if let id = $0.text(0), !keep.contains(id) { gone.append(id) }
        }
        guard !gone.isEmpty else { return 0 }
        try db.transaction { for id in gone { try delete(id) } }
        return gone.count
    }

    public func bookCount() throws -> Int {
        var count = 0
        try db.run("SELECT count(*) FROM books") { count = Int($0.int(0)) }
        return count
    }

    /// Books with any text to search. The rest are mostly scans.
    public func searchableBookCount() throws -> Int {
        var count = 0
        try db.run(
            """
            SELECT count(*) FROM books WHERE EXISTS (
                SELECT 1 FROM passages WHERE passages.id
                BETWEEN books.id << \(Self.positionBits)
                AND ((books.id + 1) << \(Self.positionBits)) - 1
            )
            """
        ) { count = Int($0.int(0)) }
        return count
    }

    // MARK: - Searching

    /// Books with at least one matching passage, most matches first.
    public func books(matching query: FullTextQuery) throws -> [BookMatch] {
        var out: [BookMatch] = []
        try db.run(
            """
            SELECT books.library_id, hits.n FROM (
                SELECT rowid >> \(Self.positionBits) AS book, count(*) AS n
                FROM passage_words WHERE passage_words MATCH ? GROUP BY book
            ) AS hits JOIN books ON books.id = hits.book
            ORDER BY hits.n DESC, books.id
            """,
            [.text(query.matchExpression)]
        ) {
            guard let id = $0.text(0).flatMap(UUID.init(uuidString:)) else { return }
            out.append(BookMatch(libraryID: id, count: Int($0.int(1))))
        }
        return out
    }

    /// One book's matching passages in reading order.
    public func passages(
        matching query: FullTextQuery, in libraryID: UUID,
        limit: Int, offset: Int = 0
    ) throws -> [Passage] {
        guard let bookRow = try bookRow(libraryID.uuidString) else { return [] }
        var out: [Passage] = []
        try db.run(
            """
            SELECT p.chapter, p.paragraph, p.anchor, p.text
            FROM passage_words JOIN passages AS p ON p.id = passage_words.rowid
            WHERE passage_words MATCH ? AND passage_words.rowid BETWEEN ? AND ?
            ORDER BY passage_words.rowid LIMIT ? OFFSET ?
            """,
            [.text(query.matchExpression), .int(Self.firstRow(bookRow)),
             .int(Self.lastRow(bookRow)), .int(Int64(limit)), .int(Int64(offset))]
        ) {
            out.append(Passage(
                chapterIdx: Int($0.int(0)), paragraphIdx: Int($0.int(1)),
                anchorID: $0.text(2), text: $0.text(3) ?? ""
            ))
        }
        return out
    }

    // MARK: - Reading

    /// A chapter's passages from `paragraph` on, in reading order.
    public func passages(
        of libraryID: UUID, chapter: Int, from paragraph: Int = 0, limit: Int
    ) throws -> [Passage] {
        guard let row = try bookRow(libraryID.uuidString) else { return [] }
        var out: [Passage] = []
        try db.run(
            """
            SELECT chapter, paragraph, anchor, text FROM passages
            WHERE id BETWEEN ? AND ? AND chapter = ? AND paragraph >= ?
            ORDER BY id LIMIT ?
            """,
            [.int(Self.firstRow(row)), .int(Self.lastRow(row)), .int(Int64(chapter)),
             .int(Int64(paragraph)), .int(Int64(limit))]
        ) {
            out.append(Passage(
                chapterIdx: Int($0.int(0)), paragraphIdx: Int($0.int(1)),
                anchorID: $0.text(2), text: $0.text(3) ?? ""
            ))
        }
        return out
    }

    public struct Chapter: Sendable, Equatable {
        public let index: Int
        public let passageCount: Int
        /// The first passage, usually the heading.
        public let opening: String
    }

    /// The parts of a book that have text. For a PDF, its pages.
    public func chapters(of libraryID: UUID) throws -> [Chapter] {
        guard let row = try bookRow(libraryID.uuidString) else { return [] }
        var out: [Chapter] = []
        // With min(), SQLite takes the other columns from the same row.
        try db.run(
            """
            SELECT chapter, count(*), text, min(id) FROM passages
            WHERE id BETWEEN ? AND ? GROUP BY chapter ORDER BY chapter
            """,
            [.int(Self.firstRow(row)), .int(Self.lastRow(row))]
        ) {
            out.append(Chapter(
                index: Int($0.int(0)), passageCount: Int($0.int(1)), opening: $0.text(2) ?? ""
            ))
        }
        return out
    }

    // MARK: - Rows

    private static func firstRow(_ book: Int64) -> Int64 { book << positionBits }
    private static func lastRow(_ book: Int64) -> Int64 {
        ((book + 1) << positionBits) - 1
    }

    private func bookRow(_ libraryID: String) throws -> Int64? {
        var row: Int64?
        try db.run(
            "SELECT id FROM books WHERE library_id = ?", [.text(libraryID)]
        ) { row = $0.int(0) }
        return row
    }

    private func delete(_ libraryID: String) throws {
        guard let row = try bookRow(libraryID) else { return }
        let range: [SQLiteConnection.Value] = [
            .int(Self.firstRow(row)), .int(Self.lastRow(row)),
        ]
        try db.run("DELETE FROM passage_words WHERE rowid BETWEEN ? AND ?", range)
        try db.run("DELETE FROM passages WHERE id BETWEEN ? AND ?", range)
        try db.run("DELETE FROM books WHERE id = ?", [.int(row)])
    }
}

extension FullTextIndex {
    public enum UpdateOutcome: Sendable, Equatable {
        case unchanged
        case indexed(passages: Int)
        /// Missing, or in iCloud and not downloaded. Reading it would
        /// start a download, so it waits until the file is here.
        case notOnThisMac
    }

    /// Whether `update` would read the book.
    public nonisolated func needsUpdate(
        _ libraryID: UUID, epubURL: URL
    ) async throws -> Bool {
        guard Self.isReadable(epubURL) else { return false }
        return try await !isCurrent(libraryID, stamp: FileStamp(url: epubURL))
    }

    private static func isReadable(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path) && !url.isDatalessFile
    }

    /// Bring one book up to date, reading the file only if it changed.
    public nonisolated func update(
        _ libraryID: UUID, epubURL: URL
    ) async throws -> UpdateOutcome {
        guard Self.isReadable(epubURL) else { return .notOnThisMac }
        guard try await needsUpdate(libraryID, epubURL: epubURL) else {
            return .unchanged
        }
        // Outside the actor, so searches aren't held up by unzipping.
        // XML parsing and regexes leave autoreleased objects behind; over
        // a whole library they reached 28 GB.
        let text = try autoreleasepool { try BookText(bookURL: epubURL) }
        try Task.checkCancellation()
        if try await confirm(text, for: libraryID) { return .unchanged }
        try await store(text, for: libraryID)
        return .indexed(passages: text.passageCount)
    }
}
