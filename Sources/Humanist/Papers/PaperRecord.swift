import Foundation

/// Marks a library book as a research paper and holds what the library's
/// catalog has no place for.
struct PaperRecord: SharedRecord {
    static let folder = ReadingStore.Folder.papers

    /// The `LibraryEntry`, which is the same on every Mac that shares the
    /// library.
    let bookID: UUID
    var arxivID: String
    var title: String
    var authors: [String]
    var abstract: String
    var published: Date?
    var addedAt = Date()
    /// The list it came from by itself. Nil if the user picked it.
    var feed: PaperSource?
    var updatedAt = Date()

    var key: String { bookID.uuidString }
}
