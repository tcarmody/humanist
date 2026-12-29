import Foundation
import PDFIngest

/// R-Reader. One user-marked thing inside an EPUB: a bookmark, a
/// highlight, or a passage (= highlight + note). Unified model
/// because all three share the same anchor + storage shape; only
/// the rendering and what fields are populated differ.
///
/// Anchor strategy is "text match first, offsets second": the
/// renderer tries to find `selectedText` verbatim inside the
/// paragraph at restore time, falling back to `selectionRange`
/// offsets when the text has been edited away. The verbatim
/// match survives small paragraph edits / OCR fixes; offsets
/// survive larger edits when the original text no longer
/// appears.
public struct Annotation: Codable, Equatable, Identifiable, Sendable {

    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// Anchor-only marker — "return here." No selection text,
        /// no note.
        case bookmark
        /// Selected passage with optional note. The default for
        /// the highlight gesture.
        case highlight
        /// Selected passage with a non-empty note. The kind is
        /// the same as highlight at storage time; this case
        /// signals "the user wrote something about this." UI may
        /// filter / sort separately.
        case passage
    }

    /// Offsets within the containing paragraph's text node. The
    /// 0-based start + end character positions of the selection
    /// when it was first captured. Used as the fallback anchor
    /// when verbatim text matching fails at restore time.
    public struct TextRange: Codable, Equatable, Sendable {
        public let startOffset: Int
        public let endOffset: Int

        public init(startOffset: Int, endOffset: Int) {
            self.startOffset = startOffset
            self.endOffset = endOffset
        }
    }

    /// One line of a highlight in a PDF, in the page's own coordinates.
    public struct PageRegion: Codable, Equatable, Sendable {
        /// Page number, from 0.
        public let page: Int
        public let rect: CGRect

        public init(page: Int, rect: CGRect) {
            self.page = page
            self.rect = rect
        }
    }

    public let id: UUID
    /// Zero-based spine index of the containing chapter. For a PDF,
    /// the page.
    public var chapterIdx: Int
    /// Paragraph anchor id (`hu-p-{chapterIdx}-{paragraphIdx}`).
    /// nil for bookmarks placed in EPUBs without Humanist
    /// per-paragraph anchors — those degrade to chapter-top on
    /// restore.
    public var paragraphAnchorId: String?
    /// The selected text at capture time. nil for bookmarks
    /// (anchor-only). The renderer uses this for the verbatim-
    /// match restore path; preserved exactly so trailing
    /// whitespace and punctuation match what the user grabbed.
    public var selectedText: String?
    /// Character-offset range within the paragraph's text. The
    /// offset-based fallback when verbatim match fails. nil for
    /// bookmarks.
    public var selectionRange: TextRange?
    /// Whitespace-insensitive fingerprint of the containing
    /// paragraph's full text at capture time. Lets restore
    /// relocate the highlight when paragraph indices shift (the
    /// book was edited so `paragraphAnchorId`'s `hu-p-N-M` index
    /// now points at a different paragraph). nil for bookmarks
    /// and for annotations captured before fingerprinting
    /// existed — those fall back to the raw anchor id.
    public var paragraphFingerprint: String?
    /// Optional user-written note. nil → plain bookmark or
    /// highlight; non-empty → annotation kind = `.passage`.
    public var note: String?
    public var kind: Kind
    public internal(set) var createdAt: Date
    public var updatedAt: Date
    /// Where a highlight sits in a PDF. nil in EPUBs, and for
    /// bookmarks.
    public var pageRegions: [PageRegion]?
    /// nil for bookmarks, and for marks last saved by a version of
    /// Humanist without colors. See `shownColor`.
    public var color: HighlightColor?
    /// When the color last changed. nil if it's still the first one. Set
    /// by `MarkHistory`.
    public internal(set) var colorChangedAt: Date?

    public init(
        id: UUID = UUID(),
        chapterIdx: Int,
        paragraphAnchorId: String? = nil,
        selectedText: String? = nil,
        selectionRange: TextRange? = nil,
        paragraphFingerprint: String? = nil,
        note: String? = nil,
        kind: Kind,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        pageRegions: [PageRegion]? = nil,
        color: HighlightColor? = nil
    ) {
        self.id = id
        self.chapterIdx = chapterIdx
        self.paragraphAnchorId = paragraphAnchorId
        self.selectedText = selectedText
        self.selectionRange = selectionRange
        self.paragraphFingerprint = paragraphFingerprint
        self.note = note
        self.kind = kind
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.pageRegions = pageRegions
        self.color = color
    }
}

extension Annotation {
    /// Marks of an EPUB by chapter, then paragraph, then when they were
    /// made. For a PDF, see `PDFReaderModel.sorted`.
    static func inReadingOrder(_ marks: [Annotation]) -> [Annotation] {
        marks.sorted {
            ($0.chapterIdx, $0.paragraphIdx, $0.createdAt)
                < ($1.chapterIdx, $1.paragraphIdx, $1.createdAt)
        }
    }

    /// The paragraph in `hu-p-N-M`. Without one, last in the chapter.
    private var paragraphIdx: Int {
        let parts = paragraphAnchorId?.split(separator: "-") ?? []
        return parts.count >= 4 ? Int(parts[3]) ?? .max : .max
    }

    /// The highlighted text for people to read. `selectedText` has the
    /// line ends of the PDF page or of the EPUB's source, and has to keep
    /// them: finding the highlight in the book again depends on it.
    /// nil when there is no text.
    var passageText: String? {
        guard let selectedText else { return nil }
        let text = pageRegions != nil
            ? PDFPageText.flowing(selectedText)
            : selectedText.replacingOccurrences(of: "\u{00AD}", with: "")
                // An older version of the editor could put a line end
                // between italics and the comma after them.
                .replacingOccurrences(
                    of: #"[ \t]*[\r\n]\s*(?=[,.;:?!)\]\u201D])"#, with: "",
                    options: .regularExpression
                )
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    /// With this note. A highlight with a note is a passage; a bookmark
    /// stays a bookmark.
    func withNote(_ note: String) -> Annotation {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = self
        changed.note = note.isEmpty ? nil : note
        if kind != .bookmark { changed.kind = note.isEmpty ? .highlight : .passage }
        return changed
    }
}

/// Per-book annotations bundle. One file per content hash on
/// disk; the array is sorted by `createdAt` (ascending) for
/// deterministic file output. The reader UI sorts at display
/// time as needed.
public struct AnnotationsBundle: Codable, Equatable, Sendable {
    public let contentHash: String
    public var annotations: [Annotation]

    public init(contentHash: String, annotations: [Annotation] = []) {
        self.contentHash = contentHash
        self.annotations = annotations
    }
}

/// The marks in each book, as the readers use them. Changes are saved at
/// once and sent to the user's other Macs if the library is shared. See
/// `ReadingStore` and `ReadingSync`.
///
/// Each change returns the book's marks afterwards, or nil if they
/// couldn't be saved.
public enum AnnotationStore {

    static func fileURL(forContentHash contentHash: String) -> URL? {
        ReadingStore.shared.fileURL(.marks, contentHash)
    }

    /// Empty when the book has no marks.
    public static func load(forContentHash contentHash: String) -> AnnotationsBundle {
        AnnotationsBundle(
            contentHash: contentHash,
            annotations: ReadingStore.shared.marks(for: contentHash)
        )
    }

    /// Add or change every mark in `bundle`. Marks that aren't in it stay.
    @discardableResult
    static func save(_ bundle: AnnotationsBundle) -> [Annotation]? {
        change(bundle.contentHash) { history in
            bundle.annotations.forEach { history.add($0) }
        }
    }

    @discardableResult
    static func add(
        _ annotation: Annotation, forContentHash contentHash: String
    ) -> [Annotation]? {
        change(contentHash) { $0.add(annotation) }
    }

    /// Replace the mark with the same id, if there is one. `shown` is the
    /// mark as the user saw it when they began: if another Mac has changed
    /// it since, both changes are kept.
    @discardableResult
    static func update(
        _ annotation: Annotation, shown: Annotation? = nil,
        forContentHash contentHash: String
    ) -> [Annotation]? {
        change(contentHash) { $0.update(annotation, shown: shown) }
    }

    @discardableResult
    static func remove(
        id: UUID, shown: Annotation? = nil, forContentHash contentHash: String
    ) -> [Annotation]? {
        change(contentHash) { $0.remove(id: id, shown: shown) }
    }

    private static func change(
        _ key: String, _ body: (inout MarkHistory) -> Void
    ) -> [Annotation]? {
        let marks = ReadingStore.shared.changeMarks(for: key, body)
        ReadingSync.shared.changed(key)
        NotificationCenter.default.post(name: .humanistMarksChanged, object: nil)
        return marks
    }
}
