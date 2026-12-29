import Foundation
import EPUB

/// R-Reader. Persists "where the user left off" per book, keyed by
/// the EPUB's SHA-256 content hash so positions survive file
/// moves and multi-machine syncs. Stored in Application Support
/// at `Humanist/ReadingPositions/<hash>.json`.
///
/// v1 scope: spine index only. Scroll-within-chapter persistence
/// is documented in the schema (`scrollFraction`) but always
/// written as 0 — the JS bridge to capture WKWebView scroll on a
/// debounce lands in a follow-up commit. Reopening still lands
/// the user at the chapter they were reading, which is the
/// dominant win.
public struct ReadingPosition: Codable, Equatable, Sendable {
    /// EPUB content hash. The store keys files by this so two
    /// copies of the same book (different file paths) share a
    /// position.
    public let contentHash: String
    /// Zero-based spine index — drives `ReaderViewModel.jump(toSpineIndex:)`
    /// on restore.
    public var spineIndex: Int
    /// Scroll-within-chapter offset, normalized 0.0–1.0.
    /// Schema-forward — always 0 in v1; the future scroll-
    /// capture bridge will write meaningful values without
    /// changing the file shape.
    public var scrollFraction: Double
    /// Last touched. The library window's "Continue reading" hover
    /// affordance (R-Reader-Library-Continue follow-up) consumes
    /// this to sort recent reads.
    public var updatedAt: Date

    public init(
        contentHash: String,
        spineIndex: Int,
        scrollFraction: Double = 0,
        updatedAt: Date = Date()
    ) {
        self.contentHash = contentHash
        self.spineIndex = spineIndex
        self.scrollFraction = scrollFraction
        self.updatedAt = updatedAt
    }
}

/// Where the user is in each book. Saved positions are sent to the user's
/// other Macs if the library is shared. See `ReadingStore` and
/// `ReadingSync`.
public enum ReadingPositionStore {

    static func fileURL(forContentHash contentHash: String) -> URL? {
        ReadingStore.shared.fileURL(.positions, contentHash)
    }

    /// nil when the book has no position.
    public static func load(forContentHash contentHash: String) -> ReadingPosition? {
        ReadingStore.shared.position(for: contentHash)
    }

    public static func save(_ position: ReadingPosition) {
        ReadingStore.shared.savePosition(position)
        ReadingSync.shared.changed(position.contentHash)
    }
}
