import Foundation
import LibraryIndexing
import EPUB

/// Names and topics across the library: which books mention each one, and
/// which others appear in the same paragraphs. Powers the Topics window and
/// chat's `search_topic`.
///
/// Built from each book's `BookDigest`. Only totals are kept in memory; the
/// books and the related topics of one concept are looked up in the digests
/// when asked for. A library of thousands of books has millions of names and
/// tens of millions of pairs, too many to hold.
///
/// Constraint: only entities NLTagger caught at per-book index time
/// participate. Anything missed stays missed until that book is
/// re-indexed.
struct LibraryConceptGraph: Sendable {

    /// One book's contribution to a single concept. `mentionCount`
    /// is the number of paragraphs in this book
    /// that mention the concept; `chapters` is the set they
    /// live in, useful for the detail-view "appears in
    /// chapters 3, 7, 12" badge.
    struct BookCoverage: Sendable, Equatable, Hashable {
        let epubURL: URL
        let bookTitle: String
        let mentionCount: Int
        let chapters: Set<Int>
    }

    /// Totals for a single canonical concept across every book that
    /// mentions it.
    struct ConceptStats: Sendable, Equatable {
        let canonical: String
        let displayName: String
        let totalMentions: Int
        let bookCount: Int
    }

    private struct Book: Sendable {
        let epubURL: URL
        let title: String
        let digest: BookDigest
    }

    /// Concepts found in at least two books, by canonical name. `stats(for:)`
    /// also finds the ones of a single book.
    let concepts: [String: ConceptStats]
    /// Number of books that contributed at least one concept to
    /// the graph. Surfaced in the sidebar header so the user can
    /// see when the corpus grew but the graph hasn't been rebuilt.
    var indexedBookCount: Int { books.count }

    private let books: [Book]
    /// `concepts`, broadest first.
    private let byBreadth: [ConceptStats]
    private let appliesFilters: Bool

    // MARK: - Building

    /// Filters applied:
    /// - **Stopwords** — entries in `ConceptStopwords` are left out.
    ///   Suppresses the NLTagger-at-scale publication-metadata noise that
    ///   would otherwise dominate the breadth ranking.
    /// - **Aliases** — entries map through `ConceptAliases
    ///   .canonical(for:)` so synonyms
    ///   like america/united states merge into one row.
    static func build(
        libraryEntries: [LibraryEntry],
        store: EmbeddingsSidecarStore = EmbeddingsSidecarStore(),
        applyFilters: Bool = true
    ) -> LibraryConceptGraph {
        let digests = store.digests(for: libraryEntries.map { ($0.epubURL, $0.id) })
        let books = zip(libraryEntries, digests).compactMap { entry, digest -> Book? in
            guard let digest, digest.nameCount > 0 else { return nil }
            return Book(epubURL: entry.epubURL, title: entry.title, digest: digest)
        }
        return LibraryConceptGraph(books: books, appliesFilters: applyFilters)
    }

    private init(books: [Book], appliesFilters: Bool) {
        self.books = books
        self.appliesFilters = appliesFilters
        let keys = Keys(filters: appliesFilters)

        // First count, by the hash of the name: most names are in one book
        // only, and need no string.
        struct Count { var books: Int32 = 0, mentions: Int32 = 0 }
        var counts: [UInt64: Count] = [:]
        for book in books {
            // Two spellings of one concept in a book are still one book.
            var merged: Set<UInt64> = []
            for index in 0..<book.digest.nameCount {
                guard let key = keys.key(of: index, in: book.digest) else { continue }
                counts[key, default: Count()].mentions
                    += Int32(book.digest.mentionCount(ofName: index))
                if !keys.isMerged(key) || merged.insert(key).inserted {
                    counts[key]?.books += 1
                }
            }
        }

        // Then find the best way to write each name found in several books.
        struct Name { var score: Int, book: Int32, index: Int32 }
        var names: [UInt64: Name] = [:]
        for (number, book) in books.enumerated() {
            for index in 0..<book.digest.nameCount {
                guard let key = keys.key(of: index, in: book.digest),
                      let count = counts[key], count.books >= 2 else { continue }
                let score = book.digest.withDisplayName(index) { Self.scoreDisplay($0) }
                if score > names[key]?.score ?? -1 {
                    names[key] = Name(score: score, book: Int32(number), index: Int32(index))
                }
            }
        }
        var concepts: [String: ConceptStats] = [:]
        concepts.reserveCapacity(names.count)
        for (key, name) in names {
            guard let count = counts[key] else { continue }
            let digest = books[Int(name.book)].digest
            let raw = digest.name(Int(name.index))
            let canonical = appliesFilters ? ConceptAliases.canonical(for: raw) : raw
            concepts[canonical] = ConceptStats(
                canonical: canonical,
                displayName: Self.presentation(
                    digest.displayName(Int(name.index)) ?? canonical, filters: appliesFilters
                ),
                totalMentions: Int(count.mentions),
                bookCount: Int(count.books)
            )
        }
        self.concepts = concepts
        byBreadth = concepts.values.sorted {
            if $0.bookCount != $1.bookCount { return $0.bookCount > $1.bookCount }
            if $0.totalMentions != $1.totalMentions {
                return $0.totalMentions > $1.totalMentions
            }
            return $0.displayName < $1.displayName
        }
    }

    /// Names as hashes, with aliases merged and stopwords left out.
    private struct Keys {
        private var primaries: [UInt64: UInt64] = [:]
        private var merged: Set<UInt64> = []
        private var stopwords: Set<UInt64> = []

        init(filters: Bool) {
            guard filters else { return }
            for (alias, primary) in ConceptAliases.snapshot {
                primaries[Self.hash(Array(alias.utf8))] = Self.hash(Array(primary.utf8))
                merged.insert(Self.hash(Array(primary.utf8)))
            }
            stopwords = Set(ConceptStopwords.snapshot.map { Self.hash(Array($0.utf8)) })
        }

        /// Nil for a stopword.
        func key(of index: Int, in digest: BookDigest) -> UInt64? {
            let raw = digest.withName(index) { Self.hash($0) }
            let key = primaries[raw] ?? raw
            return stopwords.contains(key) ? nil : key
        }

        /// Whether several names can have this key.
        func isMerged(_ key: UInt64) -> Bool { merged.contains(key) }

        /// FNV-1a, with a final mix. Two of ten million names share a hash
        /// about once in 300,000 libraries.
        static func hash(_ bytes: some Sequence<UInt8>) -> UInt64 {
            var hash: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
            hash ^= hash >> 32
            return hash &* 0x9e37_79b9_7f4a_7c15
        }
    }

    /// Prefers names with capitals, then longer ones.
    private static func scoreDisplay(_ name: some Sequence<UInt8>) -> Int {
        name.reduce(0) { $0 + ((0x41...0x5a).contains($1) ? 11 : 1) }
    }

    private static func presentation(_ name: String, filters: Bool) -> String {
        filters ? presentationName(name) : name
    }

    /// Convert a display name to UI-friendly form. NLTagger
    /// frequently captures proper nouns from ALL-CAPS running
    /// titles and section headings ("UNITED STATES",
    /// "JESUS CHRIST") which then dominate the scoreDisplay
    /// heuristic and bubble up to the federated displayName.
    /// For the sidebar we don't want to yell at the user, so
    /// fully-uppercase names get title-cased; mixed-case names
    /// pass through unchanged (those are correctly capitalized
    /// proper nouns like "Michel Foucault").
    static func presentationName(_ display: String) -> String {
        let nonSpace = display.filter { !$0.isWhitespace }
        guard !nonSpace.isEmpty,
              nonSpace.allSatisfy({ !$0.isLetter || $0.isUppercase })
        else { return display }
        return display
            .split(separator: " ")
            .map { word -> String in
                guard let first = word.first else { return String(word) }
                return String(first).uppercased()
                    + word.dropFirst().lowercased()
            }
            .joined(separator: " ")
    }

    // MARK: - Querying

    /// Concepts sorted by `bookCount` descending — the natural
    /// default for the sidebar's "broadly-discussed first" ordering.
    /// Ties broken by `totalMentions` desc, then `displayName` asc
    /// so the list is deterministic across rebuilds.
    func conceptsByBreadth() -> [ConceptStats] { byBreadth }

    /// Default sidebar feed: concepts that appear in at least
    /// `minBookCount` books, sorted by breadth.
    func significantConcepts(minBookCount: Int = 2) -> [ConceptStats] {
        Array(byBreadth.prefix { $0.bookCount >= minBookCount })
    }

    /// The totals of a concept, also when only one book mentions it.
    func stats(for canonical: String) -> ConceptStats? {
        if let known = concepts[canonical] { return known }
        if appliesFilters {
            guard ConceptAliases.canonical(for: canonical) == canonical,
                  !ConceptStopwords.contains(canonical) else { return nil }
        }
        let coverage = coverage(of: canonical)
        guard !coverage.isEmpty else { return nil }
        let display = books.lazy.flatMap { book in
            spellings(of: canonical).compactMap { spelling in
                book.digest.index(ofName: spelling).flatMap(book.digest.displayName)
            }
        }
        .max { Self.scoreDisplay($0.utf8) < Self.scoreDisplay($1.utf8) }
        return ConceptStats(
            canonical: canonical,
            displayName: Self.presentation(display ?? canonical, filters: appliesFilters),
            totalMentions: coverage.reduce(0) { $0 + $1.mentionCount },
            bookCount: coverage.count
        )
    }

    /// The books that mention a concept, the ones with most mentions first.
    func coverage(of canonical: String) -> [BookCoverage] {
        let spellings = spellings(of: canonical)
        return books.compactMap { book -> BookCoverage? in
            let places = spellings.flatMap { spelling in
                book.digest.index(ofName: spelling).map(book.digest.places(ofName:)) ?? []
            }
            guard !places.isEmpty else { return nil }
            return BookCoverage(
                epubURL: book.epubURL, bookTitle: book.title, mentionCount: places.count,
                chapters: Set(places.map { Int($0 >> 32) })
            )
        }
        .sorted {
            if $0.mentionCount != $1.mentionCount { return $0.mentionCount > $1.mentionCount }
            return $0.bookTitle < $1.bookTitle
        }
    }

    /// Top `limit` related concepts for `canonical`, ranked by the number of
    /// paragraphs across the library that mention both. Pairs below
    /// `minCount` are left out: a pair that occurs once is mostly noise.
    /// Goes through every name of every book with the concept, so call it off
    /// the main actor.
    func related(
        to canonical: String, limit: Int = 8, minCount: Int = 2
    ) -> [(concept: String, count: Int)] {
        let keys = Keys(filters: appliesFilters)
        let spellings = spellings(of: canonical)
        let own = Keys.hash(Array(canonical.utf8))
        typealias Shared = [UInt64: (count: Int, index: Int)]
        let found = Slots<Shared>(count: books.count)
        DispatchQueue.concurrentPerform(iterations: books.count) { number in
            let digest = books[number].digest
            let places = Set(spellings.flatMap { spelling in
                digest.index(ofName: spelling).map(digest.places(ofName:)) ?? []
            })
            guard !places.isEmpty else { return }
            var shared: Shared = [:]
            var seen: [UInt64: Set<UInt64>] = [:]
            for index in 0..<digest.nameCount {
                guard let key = keys.key(of: index, in: digest), key != own else { continue }
                var common = digest.places(ofName: index).filter(places.contains)
                guard !common.isEmpty else { continue }
                if keys.isMerged(key) {
                    common = common.filter { seen[key, default: []].insert($0).inserted }
                }
                shared[key, default: (0, index)].count += common.count
            }
            found[number] = shared
        }
        var totals: [UInt64: (count: Int, book: Int, index: Int)] = [:]
        for (number, shared) in found.values.enumerated() {
            for (key, value) in shared ?? [:] {
                totals[key, default: (0, number, value.index)].count += value.count
            }
        }
        return totals.values
            .filter { $0.count >= minCount }
            .map { total -> (concept: String, count: Int) in
                let raw = books[total.book].digest.name(total.index)
                return (appliesFilters ? ConceptAliases.canonical(for: raw) : raw, total.count)
            }
            .sorted { ($1.count, $0.concept) < ($0.count, $1.concept) }
            .prefix(limit)
            .map { $0 }
    }

    /// The names that count as this concept.
    private func spellings(of canonical: String) -> [String] {
        guard appliesFilters else { return [canonical] }
        return [canonical] + ConceptAliases.snapshot.filter { $0.value == canonical }.keys.sorted()
    }
}
