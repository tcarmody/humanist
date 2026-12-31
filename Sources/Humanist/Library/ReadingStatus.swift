import Foundation

/// Whether the user has read a book.
enum ReadingStatus: String, Codable, CaseIterable, Sendable, Identifiable {
    case unread, wantToRead, reading, finished

    var id: Self { self }

    var name: String {
        switch self {
        case .unread: "Not Started"
        case .wantToRead: "Want to Read"
        case .reading: "Reading"
        case .finished: "Finished"
        }
    }

    var icon: String {
        switch self {
        case .unread: "book.closed"
        case .wantToRead: "bookmark"
        case .reading: "book"
        case .finished: "checkmark.circle"
        }
    }

    /// The status of a book from what the user chose, if anything, and how
    /// far they are. Reading on in a book moves it to Reading, except when
    /// it is finished: looking something up doesn't make it unfinished.
    static func of(
        chosen: ReadingStatusRecord?, position: ReadingPosition?
    ) -> ReadingStatus {
        let place = position.flatMap {
            $0.spineIndex > 0 || $0.scrollFraction > 0.01 ? $0 : nil
        }
        guard let chosen else { return place == nil ? .unread : .reading }
        switch chosen.status {
        case .reading, .finished: return chosen.status
        case .unread, .wantToRead:
            if let place, place.updatedAt.wholeSeconds > chosen.updatedAt.wholeSeconds {
                return .reading
            }
            return chosen.status
        }
    }
}

/// The status the user chose for a library book.
struct ReadingStatusRecord: SharedRecord {
    static let folder = ReadingStore.Folder.statuses

    /// The `LibraryEntry`, which is the same on every Mac that shares the
    /// library.
    let bookID: UUID
    var status: ReadingStatus
    var updatedAt = Date()

    var key: String { bookID.uuidString }
}
