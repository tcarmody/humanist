import Foundation
import Combine
import Observation
import LibraryIndexing

/// What the Library window's search field looks at.
enum LibrarySearchScope: Hashable {
    case titles
    case insideBooks
}

/// Keeps the full-text index in step with the library in the
/// background, and answers searches against it.
@MainActor
@Observable
final class LibrarySearchModel {
    struct Progress: Sendable, Equatable {
        /// Books that needn't be read, or already have been.
        let ready: Int
        let total: Int
    }

    /// Non-nil while books are being read into the index.
    private(set) var progress: Progress?
    /// Books a search can't cover: not on this Mac, unreadable, or
    /// scans without any text.
    private(set) var uncoveredCount = 0
    /// False until the first pass since launch finishes; before that,
    /// `uncoveredCount` isn't known.
    private var hasCheckedLibrary = false
    /// Why the index can't be used at all.
    private(set) var failure: String?
    /// Goes up when the index's contents change, so open results refresh.
    private(set) var revision = 0
    /// The app's own model, for chat's `find_text` tool. Chats are
    /// created in several windows that don't otherwise need it.
    static weak var app: LibrarySearchModel?

    /// What a search might be missing, in words for the chat model;
    /// nil when every book is covered.
    var coverageNote: String? {
        if failure != nil {
            return "The text index has a problem, so results may be out of date."
        }
        if let progress {
            return "The text index is still being built (\(progress.ready) of \(progress.total) books checked), so this may be missing matches."
        }
        if !hasCheckedLibrary {
            return "Humanist has just started and hasn't checked the text index against the library yet, so this may be missing matches."
        }
        if uncoveredCount > 0 {
            return "\(uncoveredCount) books in the library couldn't be searched, because they aren't downloaded to this Mac, can't be read or contain no text. The words may appear in them."
        }
        return nil
    }

    /// Set by the menu command; the Library window clears it.
    var isFieldRequested = false

    @ObservationIgnored private let indexURL: URL
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private weak var library: LibraryStore?
    @ObservationIgnored private var opening: Task<FullTextIndex, Error>?
    @ObservationIgnored private var changes: Set<AnyCancellable> = []
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var isUpdating = false
    @ObservationIgnored private var needsAnotherPass = false

    /// `delay` lets launch and bursts of catalog changes settle first.
    init(indexURL: URL = FullTextIndex.defaultURL, delay: Duration = .seconds(5)) {
        self.indexURL = indexURL
        self.delay = delay
    }

    /// Index now and whenever a book is added, removed or edited.
    func start(library: LibraryStore) {
        self.library = library
        changes.removeAll()
        // Any catalog change counts, not just new ids: converting a
        // book again rewrites the file behind the same entry.
        library.$entries
            .sink { [weak self] _ in self?.scheduleUpdate() }
            .store(in: &changes)
        NotificationCenter.default.publisher(for: .humanistEPUBSavedFromEditor)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleUpdate() }
            }
            .store(in: &changes)
    }

    private func scheduleUpdate() {
        guard !isUpdating else {
            needsAnotherPass = true
            return
        }
        scheduled?.cancel()
        scheduled = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.update()
        }
    }

    /// Bring the index in line with the library.
    func update() async {
        // Until the catalog has loaded, its books would look removed.
        guard !isUpdating, let library, library.loadState == .loaded else { return }
        isUpdating = true
        let books = library.entries.map { ($0.id, $0.epubURL) }
        do {
            let index = try await openIndex()
            let result = try await Self.update(index, books: books) { [weak self] progress in
                await self?.show(progress)
            }
            uncoveredCount = result.uncovered
            hasCheckedLibrary = true
            if result.didChange { revision += 1 }
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        progress = nil
        isUpdating = false
        if needsAnotherPass {
            needsAnotherPass = false
            scheduleUpdate()
        }
    }

    private func show(_ progress: Progress) {
        self.progress = progress
    }

    private struct UpdateResult: Sendable {
        let didChange: Bool
        let uncovered: Int
    }

    /// Nonisolated: checking and unzipping happen off the main thread.
    @concurrent
    private nonisolated static func update(
        _ index: FullTextIndex, books: [(UUID, URL)],
        report: @Sendable (Progress) async -> Void
    ) async throws -> UpdateResult {
        var didChange = try await index.removeBooks(notIn: Set(books.map(\.0))) > 0
        var stale: [(UUID, URL)] = []
        for (id, url) in books {
            // An unreadable file counts as uncovered below.
            if (try? await index.needsUpdate(id, epubURL: url)) == true {
                stale.append((id, url))
            }
        }
        for (position, (id, url)) in stale.enumerated() {
            await report(Progress(
                ready: books.count - stale.count + position, total: books.count
            ))
            do {
                if case .indexed = try await index.update(id, epubURL: url) {
                    didChange = true
                }
            } catch {
                NSLog(
                    "Humanist: couldn't index %@ for search: %@",
                    url.lastPathComponent, error.localizedDescription
                )
            }
        }
        return UpdateResult(
            didChange: didChange,
            uncovered: max(0, books.count - (try await index.searchableBookCount()))
        )
    }

    private func openIndex() async throws -> FullTextIndex {
        if let opening { return try await opening.value }
        let url = indexURL
        let task = Task.detached(priority: .utility) { try FullTextIndex(url: url) }
        opening = task
        do {
            return try await task.value
        } catch {
            // Try again next time; the disk may have been full.
            opening = nil
            throw error
        }
    }

    // MARK: - Searching

    /// One book's share of the results.
    struct BookResult: Identifiable, Equatable {
        let id: UUID
        let count: Int
        var passages: [FullTextIndex.Passage]
    }

    struct Results: Equatable {
        /// The first books, with their first passages.
        var books: [BookResult]
        let bookCount: Int
        let passageCount: Int
    }

    static let passagesPerBook = 3

    /// The best-matching `limit` books among `allowed`.
    func results(
        for query: FullTextQuery, among allowed: Set<UUID>, limit: Int,
        passagesPerBook: Int = LibrarySearchModel.passagesPerBook, offset: Int = 0
    ) async throws -> Results {
        let index = try await openIndex()
        let matches = try await index.books(matching: query)
            .filter { allowed.contains($0.libraryID) }
        var books: [BookResult] = []
        for match in matches.prefix(limit) {
            try Task.checkCancellation()
            books.append(BookResult(
                id: match.libraryID, count: match.count,
                passages: try await index.passages(
                    matching: query, in: match.libraryID,
                    limit: passagesPerBook, offset: offset
                )
            ))
        }
        return Results(
            books: books, bookCount: matches.count,
            passageCount: matches.reduce(0) { $0 + $1.count }
        )
    }

    /// The passages that hold the phrases a question quotes, best first.
    func passages(
        with words: ExactWords, among allowed: Set<UUID>?, limit: Int
    ) async throws -> [FullTextIndex.RankedPassage] {
        try await openIndex().passages(with: words, among: allowed, limit: limit)
    }

    /// The number of the paragraph a mark is in, as chat citations count.
    /// Marks know theirs by an id instead, which an edit can change.
    func paragraph(of mark: Annotation, in id: UUID) async -> Int? {
        guard let index = try? await openIndex(), let passages = try? await index.passages(
            of: id, chapter: mark.chapterIdx, limit: 10_000
        ) else { return nil }
        func packed(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        let text = mark.passageText.map(packed) ?? ""
        let holding = text.isEmpty ? [] : passages.filter { packed($0.text).contains(text) }
        let named = { (passage: FullTextIndex.Passage) in
            mark.paragraphAnchorId != nil && passage.anchorID == mark.paragraphAnchorId
        }
        return (holding.first(where: named) ?? holding.first ?? passages.first(where: named))?
            .paragraphIdx
    }

    func passages(
        for query: FullTextQuery, in id: UUID, after offset: Int
    ) async throws -> [FullTextIndex.Passage] {
        try await openIndex().passages(
            matching: query, in: id, limit: 25, offset: offset
        )
    }
}
