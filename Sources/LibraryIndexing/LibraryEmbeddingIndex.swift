import Foundation
import AI
import EPUB

/// Every cataloged book whose sidecar matches the current embedding backend,
/// searched together. The passages stay on disk in `BookDigest`s, so a large
/// library costs little memory and a new or changed book only needs its own
/// digest made again.
///
/// Search compares the question with every passage, on all cores.
public struct LibraryEmbeddingIndex: Sendable {

    /// One book's contribution. `bookAuthor` carries the catalog entry's
    /// author when known; rendered alongside the title in the chat context so
    /// the `PRIMARY SOURCES FIRST` clause has a signal to act on (otherwise
    /// the model has to guess authorship from titles).
    public struct Source: Sendable {
        public let epubURL: URL
        public let bookTitle: String
        public let bookAuthor: String?
        public let digest: BookDigest

        public init(epubURL: URL, bookTitle: String, bookAuthor: String?, digest: BookDigest) {
            self.epubURL = epubURL
            self.bookTitle = bookTitle
            self.bookAuthor = bookAuthor
            self.digest = digest
        }
    }

    /// One paragraph hit. Carries the book identity so the chat
    /// pane can render a `[book:n chapter:m]` citation that opens
    /// the right editor window. `text` is the paragraph itself —
    /// nil for sidecars that pre-date the per-entry text storage,
    /// which the chat path resolves by opening the book on disk.
    public struct Hit: Sendable {
        public let epubURL: URL
        public let bookTitle: String
        public let bookAuthor: String?
        public let chapterIdx: Int
        public let paragraphIdx: Int
        public let text: String?
        public let score: Double

        public init(
            epubURL: URL, bookTitle: String, bookAuthor: String?,
            chapterIdx: Int, paragraphIdx: Int, text: String?, score: Double
        ) {
            self.epubURL = epubURL
            self.bookTitle = bookTitle
            self.bookAuthor = bookAuthor
            self.chapterIdx = chapterIdx
            self.paragraphIdx = paragraphIdx
            self.text = text
            self.score = score
        }
    }

    /// Build statistics returned alongside the index. Surfaced in
    /// the chat pane's status row ("87 of 124 books indexed for
    /// current backend") so the user knows what's participating.
    public struct Stats: Sendable {
        /// Books whose sidecar exists *and* matches the current
        /// backend identifier + dimension.
        public let indexed: Int
        /// Books skipped because no sidecar exists yet.
        public let unindexed: Int
        /// Books skipped because their sidecar uses a different
        /// backend (e.g. user switched from NLEmbedding to Voyage
        /// without re-indexing the older books).
        public let backendMismatch: Int

        public init(indexed: Int, unindexed: Int, backendMismatch: Int) {
            self.indexed = indexed
            self.unindexed = unindexed
            self.backendMismatch = backendMismatch
        }
    }

    public let sources: [Source]
    public let backend: any EmbeddingBackend
    public let stats: Stats

    /// Total paragraph count across every source — useful for the
    /// chat pane's "searching X paragraphs across Y books" display.
    public var totalParagraphCount: Int {
        sources.reduce(0) { $0 + $1.digest.passageCount }
    }

    public init(sources: [Source], backend: any EmbeddingBackend, stats: Stats) {
        self.sources = sources
        self.backend = backend
        self.stats = stats
    }

    // MARK: - Building

    /// Open each book's digest and keep the ones whose backend and dimension
    /// match `backend`. Books with missing or mismatched sidecars contribute
    /// to `stats` but not to retrieval. `makesMissing` makes digests for
    /// books that have a sidecar only, which takes a moment for each.
    public static func build(
        books: [LibraryBook],
        backend: any EmbeddingBackend,
        store: EmbeddingsSidecarStore = EmbeddingsSidecarStore(),
        makesMissing: Bool = true
    ) -> LibraryEmbeddingIndex {
        // Chat doesn't cover PDFs yet.
        let entries = books.filter { !$0.isPDF }
        let digests = store.digests(
            for: entries.map { ($0.epubURL, $0.id) }, makesMissing: makesMissing
        )
        var sources: [Source] = []
        var unindexed = 0
        var mismatch = 0
        for (entry, digest) in zip(entries, digests) {
            guard let digest else {
                unindexed += 1
                continue
            }
            guard digest.backendIdentifier == backend.identifier,
                  digest.dimension == backend.dimension else {
                mismatch += 1
                continue
            }
            sources.append(Source(
                epubURL: entry.epubURL,
                bookTitle: entry.title,
                bookAuthor: entry.author,
                digest: digest
            ))
        }
        return LibraryEmbeddingIndex(
            sources: sources,
            backend: backend,
            stats: Stats(
                indexed: sources.count,
                unindexed: unindexed,
                backendMismatch: mismatch
            )
        )
    }

    // MARK: - Search

    /// Names and topics in the question that some book mentions, as
    /// `BookEntityIndex` writes them.
    public func names(in question: String) -> [String] {
        Set(EntityExtractor.extract(from: question).map(\.0)).sorted().filter { name in
            sources.contains { $0.digest.index(ofName: name) != nil }
        }
    }

    /// The passages that answer best, best first. Several rankings are
    /// combined with reciprocal rank fusion, in which each adds
    /// `1 / (rrfK + place)`:
    ///
    ///  * by meaning, over every passage;
    ///  * by meaning, over the passages that mention one of `names`. A name
    ///    can have thousands of mentions in a large library, so a mention
    ///    alone doesn't put a passage first;
    ///  * `keywordHits`, books whose title, author or headings match. Counts
    ///    for all their passages in the other rankings;
    ///  * `exactHits`, passages with the very words of the question. They may
    ///    come from books without embeddings.
    public func search(
        queryVector: [Float],
        topK: Int = 12,
        names: [String] = [],
        keywordHits: [LibraryKeywordIndex.BookHit] = [],
        exactHits: [Hit] = [],
        rrfK: Double = 60,
        restrictTo: Set<URL>? = nil,
        excluding: Set<URL> = []
    ) -> [Hit] {
        guard !queryVector.isEmpty, topK > 0 else { return [] }
        // URL hashing can be inconsistent across resolved and standardized
        // forms, so books are compared by canonical path.
        func path(_ url: URL) -> String { url.canonicalForFile.standardizedFileURL.path }
        let allowed = restrictTo.map { Set($0.map(path)) }
        let excluded = Set(excluding.map(path))
        let paths = sources.map { path($0.epubURL) }

        // Each book gives its best passages, of all and of those with a name.
        // Passages in both rankings go first, so a greater depth changes even
        // the first places. It stays the same when more hits are asked for.
        let depth = max(topK, 96)
        let query = BookDigest.Query(queryVector)
        let found = Slots<(all: [Scored], named: [Scored])>(count: sources.count)
        DispatchQueue.concurrentPerform(iterations: sources.count) { book in
            guard allowed?.contains(paths[book]) ?? true, !excluded.contains(paths[book])
            else { return }
            let digest = sources[book].digest
            let scores = digest.scores(for: query)
            var all = Best(depth), named = Best(depth)
            for (passage, score) in scores.enumerated() {
                all.add(Scored(score: score, book: book, passage: passage))
            }
            var mentions: Set<Int> = []
            for name in names {
                guard let index = digest.index(ofName: name) else { continue }
                mentions.formUnion(digest.places(ofName: index).compactMap(digest.passage(at:)))
            }
            for passage in mentions {
                named.add(Scored(score: scores[passage], book: book, passage: passage))
            }
            found[book] = (all.items, named.items)
        }
        var all = Best(depth), named = Best(depth)
        for book in found.values {
            book?.all.forEach { all.add($0) }
            book?.named.forEach { named.add($0) }
        }

        struct Place: Hashable { let path: String, place: UInt64 }
        var fused: [Place: (hit: Hit, score: Double)] = [:]
        for ranking in [all.items, named.items] {
            for (rank, item) in ranking.enumerated() {
                let source = sources[item.book]
                let position = source.digest.position(of: item.passage)
                let place = Place(
                    path: paths[item.book],
                    place: BookDigest.place(position.chapterIdx, position.paragraphIdx)
                )
                fused[place, default: (Hit(
                    epubURL: source.epubURL,
                    bookTitle: source.bookTitle,
                    bookAuthor: source.bookAuthor,
                    chapterIdx: position.chapterIdx,
                    paragraphIdx: position.paragraphIdx,
                    text: source.digest.text(of: item.passage),
                    score: Double(item.score)
                ), 0)].score += 1 / (rrfK + Double(rank + 1))
            }
        }
        for (rank, hit) in exactHits.enumerated() {
            let place = Place(
                path: path(hit.epubURL),
                place: BookDigest.place(hit.chapterIdx, hit.paragraphIdx)
            )
            fused[place, default: (hit, 0)].score += 1 / (rrfK + Double(rank + 1))
        }
        let bookRanks = Dictionary(
            keywordHits.map { (path($0.epubURL), $0.rank) }, uniquingKeysWith: min
        )
        for (place, _) in fused {
            if let rank = bookRanks[place.path] {
                fused[place]?.score += 1 / (rrfK + Double(rank))
            }
        }
        // Equal places go to the closer passage, and are otherwise steady.
        return fused.sorted {
            ($0.value.score, $0.value.hit.score, $1.key.path, $1.key.place)
                > ($1.value.score, $1.value.hit.score, $0.key.path, $0.key.place)
        }
        .prefix(topK)
        .map(\.value.hit)
    }

    private struct Scored {
        let score: Float
        let book: Int
        let passage: Int

        /// Whether this one ranks above `other`.
        func beats(_ other: Scored) -> Bool {
            (score, -book, -passage) > (other.score, -other.book, -other.passage)
        }
    }

    /// The highest scores seen, best first.
    private struct Best {
        private(set) var items: [Scored] = []
        private let limit: Int

        init(_ limit: Int) { self.limit = limit }

        mutating func add(_ item: Scored) {
            if items.count == limit {
                guard let last = items.last, item.beats(last) else { return }
                items.removeLast()
            }
            var low = 0, high = items.count
            while low < high {
                let middle = (low + high) / 2
                if items[middle].beats(item) { low = middle + 1 } else { high = middle }
            }
            items.insert(item, at: low)
        }
    }
}
