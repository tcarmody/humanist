import Document
import Foundation
import Pipeline

/// A collection that fills itself: every book that meets its conditions.
///
/// Kept apart from the catalog, because an older Humanist sharing the
/// library couldn't read a catalog with these in it.
struct SmartCollection: SharedRecord, Identifiable, Hashable {
    static let folder = ReadingStore.Folder.smartCollections

    var id = UUID()
    var name: String
    /// Whether a book has to meet all of the conditions, or any.
    var matchesAll = true
    var conditions: [SmartCondition]
    var updatedAt = Date()
    /// Kept as a record, so that other Macs hear of it.
    var isDeleted = false

    var key: String { id.uuidString }

    func matches(_ book: SmartCondition.Book) -> Bool {
        guard !conditions.isEmpty else { return false }
        return matchesAll
            ? conditions.allSatisfy { $0.matches(book) }
            : conditions.contains { $0.matches(book) }
    }

    /// The books in it, in the order of `books`.
    func members(of books: [SmartCondition.Book]) -> [UUID] {
        books.filter(matches).map(\.entry.id)
    }

    var asksForYear: Bool { conditions.contains { $0.field == .year } }

    /// Nothing left to fill in.
    var isComplete: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !conditions.isEmpty && conditions.allSatisfy(\.isComplete)
    }
}

/// One line of a smart collection, such as "Genre is Philosophy".
struct SmartCondition: Codable, Hashable, Sendable {

    enum Field: String, Codable, CaseIterable, Sendable {
        case status, genre, year, author, title, language, type, added

        var name: String {
            switch self {
            case .status: "Reading status"
            case .genre: "Genre"
            case .year: "First published"
            case .author: "Author"
            case .title: "Title"
            case .language: "Language"
            case .type: "Kind"
            case .added: "Added"
            }
        }

        var comparisons: [Comparison] {
            switch self {
            case .status, .genre, .language, .type: [.equal, .notEqual]
            case .year: [.before, .after, .equal]
            case .author, .title: [.contains, .excludes]
            case .added: [.withinDays, .beforeDays]
            }
        }
    }

    enum Comparison: String, Codable, Sendable {
        case equal, notEqual, before, after, contains, excludes, withinDays, beforeDays

        var name: String {
            switch self {
            case .equal: "is"
            case .notEqual: "is not"
            case .before: "before"
            case .after: "after"
            case .contains: "contains"
            case .excludes: "doesn\u{2019}t contain"
            case .withinDays: "in the last"
            case .beforeDays: "not in the last"
            }
        }
    }

    /// What the conditions look at.
    struct Book: Sendable {
        let entry: LibraryEntry
        let status: ReadingStatus
        /// Nil when the book doesn't say, or hasn't been looked at.
        let year: Int?
    }

    var field: Field
    var comparison: Comparison
    /// A status, a language code, a kind, a year or number of days, or a
    /// genre: one `BookGenre`, or a whole family after `familyPrefix`.
    var value: String

    static let familyPrefix = "family:"
    static let pdf = "pdf"

    var isComplete: Bool {
        switch field {
        case .year, .added: number != nil
        default: !text.isEmpty
        }
    }

    private var text: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var number: Int? { Int(text).flatMap { $0 > 0 ? $0 : nil } }

    func matches(_ book: Book, now: Date = Date()) -> Bool {
        let entry = book.entry
        switch field {
        case .status: return isOrIsNot(book.status.rawValue == value)
        case .genre:
            let isThis = entry.genre.map { genre in
                value.hasPrefix(Self.familyPrefix)
                    ? genre.topLevel == value.dropFirst(Self.familyPrefix.count)
                    : genre.rawValue == value
            } ?? false
            return isOrIsNot(isThis)
        case .language:
            return isOrIsNot(LanguageGroup.codes(for: entry.languages).contains(value))
        case .type:
            let kind = entry.isPDF ? Self.pdf : entry.conversionType?.rawValue
            return isOrIsNot(kind == value)
        case .year:
            guard let year = book.year, let number else { return false }
            return switch comparison {
            case .before: year < number
            case .after: year > number
            default: year == number
            }
        case .author, .title:
            guard !text.isEmpty else { return false }
            let has = (field == .author ? entry.author ?? "" : entry.title)
                .localizedStandardContains(text)
            return comparison == .excludes ? !has : has
        case .added:
            guard let number else { return false }
            let isRecent = now.timeIntervalSince(entry.addedAt) < Double(number) * 86_400
            return comparison == .beforeDays ? !isRecent : isRecent
        }
    }

    private func isOrIsNot(_ isThis: Bool) -> Bool {
        comparison == .notEqual ? !isThis : isThis
    }

    /// Genres to choose from: each family with more than one genre, then
    /// its genres.
    static let genreChoices: [(value: String, name: String)] = {
        let genres = BookGenre.allCases.filter {
            !BookGenre.legacyCases.contains($0) && $0 != .uncategorized
        }
        var families: [String] = []
        for genre in genres where !families.contains(genre.topLevel) {
            families.append(genre.topLevel)
        }
        return families.flatMap { family in
            let members = genres.filter { $0.topLevel == family }
            guard members.count > 1 else {
                return members.map { ($0.rawValue, $0.collectionName) }
            }
            return [(familyPrefix + family, family)]
                + members.map { ($0.rawValue, $0.collectionName) }
        }
    }()
}
