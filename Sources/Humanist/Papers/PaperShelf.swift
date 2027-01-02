import AppKit
import Combine
import Foundation
import Observation

/// Which books in the library are papers. They have their own place in the
/// library and stay out of library chat unless the user lets them in.
@MainActor
@Observable
final class PaperShelf {

    static let shared = PaperShelf()

    /// Papers in the library.
    private(set) var bookIDs: Set<UUID> = []
    /// Where each one is, by arXiv number.
    private(set) var files: [String: URL] = [:]
    /// Papers that came by themselves and haven't been opened.
    private(set) var newIDs: Set<UUID> = []
    /// Whether it is known which books are papers.
    private(set) var isReady = false
    @ObservationIgnored private var urls: Set<URL> = []

    @ObservationIgnored private let store: ReadingStore
    @ObservationIgnored private let sync: ReadingSync?
    @ObservationIgnored private var entries: [LibraryEntry] = []
    @ObservationIgnored private var records: [PaperRecord] = []
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    nonisolated static let inChatKey = "libraryChatIncludesPapers"

    init(store: ReadingStore = .shared, sync: ReadingSync? = .shared) {
        self.store = store
        self.sync = sync
    }

    func follow(_ library: LibraryStore) {
        update(library.entries)
        library.$entries
            .sink { [weak self] entries in
                MainActor.assumeIsolated { self?.update(entries) }
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .humanistReadingDataSynced)
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.readRecords() } }
            .store(in: &subscriptions)
        readRecords()
    }

    func update(_ entries: [LibraryEntry]) {
        self.entries = entries
        workOut()
    }

    func add(_ record: PaperRecord) {
        if store.save(record) { sync?.changed(record.key) }
        records.removeAll { $0.bookID == record.bookID }
        records.append(record)
        workOut()
    }

    /// The papers to leave out when the whole library is asked.
    var leftOutOfChat: Set<URL> {
        UserDefaults.standard.bool(forKey: Self.inChatKey) ? [] : urls
    }

    func readRecords() {
        reading?.cancel()
        let store = store
        reading = Task {
            let found = await Task.detached(priority: .userInitiated) {
                store.records(PaperRecord.self)
            }.value
            guard !Task.isCancelled else { return }
            // One saved while the files were being read may not be in them.
            let ids = Set(found.map(\.bookID))
            records = found + records.filter { !ids.contains($0.bookID) }
            workOut()
            isReady = true
        }
    }

    private func workOut() {
        guard !records.isEmpty else { return }
        let byID = Dictionary(
            records.map { ($0.bookID, $0) }, uniquingKeysWith: { first, _ in first }
        )
        let papers = entries.filter { byID[$0.id] != nil }
        // A paper kept as a PDF may have been made into an EPUB since.
        let hashes = Set(papers.filter(\.isPDF).flatMap(\.sourceContentHashes))
        let converted = hashes.isEmpty ? [] : entries.filter {
            byID[$0.id] == nil && !hashes.isDisjoint(with: $0.sourceContentHashes)
        }
        let ids = Set((papers + converted).map(\.id))
        if ids != bookIDs { bookIDs = ids }
        urls = Set((papers + converted).map(\.epubURL))
        let files = Dictionary(
            papers.map { (byID[$0.id]!.arxivID, $0.epubURL) }, uniquingKeysWith: { first, _ in first }
        )
        if files != self.files { self.files = files }
        let new = Set(papers.filter { byID[$0.id]?.feed != nil && $0.lastOpened == nil }.map(\.id))
        if new != newIDs { newIDs = new }
    }
}
