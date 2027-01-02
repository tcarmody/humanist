import Foundation
import LibraryIndexing

/// Two books the user has compared as editions of one work, and what the
/// user has said about which of their paragraphs belong together.
struct EditionPair: SharedRecord {
    static let folder = ReadingStore.Folder.editions

    /// A paragraph, by its number in the book and its first words. A book
    /// that is converted again counts differently, and then the words find it.
    struct Spot: Codable, Hashable, Sendable {
        var number: Int
        var words: String

        init(_ number: Int, in texts: [String]) {
            self.number = number
            words = Self.words(of: texts[number])
        }

        /// Where it is now, if it still is.
        func find(in texts: [String]) -> Int? {
            if texts.indices.contains(number), Self.words(of: texts[number]) == words { return number }
            return texts.indices.filter { Self.words(of: texts[$0]) == words }
                .min { abs($0 - number) < abs($1 - number) }
        }

        private static func words(of text: String) -> String { String(text.prefix(80)) }
    }

    struct Match: Codable, Hashable, Sendable {
        var first: Spot
        var second: Spot
    }

    /// Library ids, in alphabetical order, so that a pair is the same pair
    /// whichever book is on the left.
    let first: UUID
    let second: UUID
    /// The latest first, because it wins over ones it can't go with.
    var matches: [Match] = []
    var updatedAt = Date()

    init(_ one: UUID, _ other: UUID) {
        let isInOrder = one.uuidString < other.uuidString
        first = isInOrder ? one : other
        second = isInOrder ? other : one
    }

    /// No dot: the shared files have the Mac's name after one.
    var key: String { "\(first.uuidString)_\(second.uuidString)" }

    func contains(_ id: UUID) -> Bool { first == id || second == id }

    /// The other book of the pair.
    func partner(of id: UUID) -> UUID? {
        first == id ? second : second == id ? first : nil
    }

    // MARK: - With one of them on the left

    func points(left: UUID, _ leftTexts: [String], _ rightTexts: [String]) -> [EditionMatcher.Point] {
        matches.compactMap { match in
            let (l, r) = left == first ? (match.first, match.second) : (match.second, match.first)
            guard let l = l.find(in: leftTexts), let r = r.find(in: rightTexts) else { return nil }
            return EditionMatcher.Point(left: l, right: r)
        }
    }

    mutating func set(_ points: [EditionMatcher.Point], left: UUID, _ leftTexts: [String], _ rightTexts: [String]) {
        matches = points.map {
            let l = Spot($0.left, in: leftTexts), r = Spot($0.right, in: rightTexts)
            return left == first ? Match(first: l, second: r) : Match(first: r, second: l)
        }
    }
}

/// The two books of a window, the one on the left first.
struct EditionsKey: Codable, Hashable {
    let left: UUID
    let right: UUID
}

/// Which books of the library may be editions of one.
enum EditionFinder {
    struct Candidates {
        var compared: [LibraryEntry] = []
        var sameTitle: [LibraryEntry] = []
        var sameAuthor: [LibraryEntry] = []
    }

    static func candidates(
        for book: LibraryEntry, in entries: [LibraryEntry], compared: Set<UUID>
    ) -> Candidates {
        let title = words(book.title), surname = surname(book.author)
        var out = Candidates()
        for entry in entries where entry.id != book.id && !entry.isPDF {
            if compared.contains(entry.id) {
                out.compared.append(entry)
                continue
            }
            let isSameAuthor = surname != nil && self.surname(entry.author) == surname
            let other = words(entry.title)
            let shared = title.intersection(other).count
            // "Ulysses" and "Ulysses: The 1922 Text", but not two books with
            // one common word by different people.
            if shared > 0, shared == min(title.count, other.count),
               isSameAuthor || title == other {
                out.sameTitle.append(entry)
            } else if isSameAuthor {
                out.sameAuthor.append(entry)
            }
        }
        func sorted(_ entries: [LibraryEntry]) -> [LibraryEntry] {
            entries.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        return Candidates(
            compared: sorted(out.compared), sameTitle: sorted(out.sameTitle),
            sameAuthor: sorted(out.sameAuthor)
        )
    }

    private static let small: Set<String> = ["the", "a", "an", "of", "and", "le", "la", "les", "der", "die", "das", "de"]

    private static func words(_ title: String) -> Set<String> {
        Set(DuplicateDetector.normalizeTitle(title).split(separator: " ").map(String.init))
            .subtracting(small)
    }

    /// The start of the first author's last name, which most spellings of it
    /// share: Dostoevsky, Dostoyevsky, Dostoïevski.
    private static func surname(_ author: String?) -> String? {
        guard let first = author?.split(separator: #/;|&| and /#).first else { return nil }
        return DuplicateDetector.normalizeAuthor(String(first)).split(separator: " ").last
            .map { String($0.prefix(4)) }
    }
}
