import AppKit
import Combine
import Foundation
import LibraryIndexing
import Observation

/// What the user has read, wants to read and is reading, and the smart
/// collections. Worked out away from the main thread whenever something
/// they depend on changes, so that the library window only has to show it.
@MainActor
@Observable
final class LibraryShelves {

    static let shared = LibraryShelves()

    struct Contents: Equatable, Sendable {
        /// Books that aren't here are not started.
        var statuses: [UUID: ReadingStatus] = [:]
        /// By name.
        var smartCollections: [SmartCollection] = []
        /// The books of each smart collection.
        var members: [UUID: [UUID]] = [:]
        /// How many books have each status.
        var counts: [ReadingStatus: Int] = [:]
    }

    private(set) var contents = Contents()
    /// Books whose year of publication is still being looked up.
    private(set) var yearsLeft = 0

    @ObservationIgnored private let store: ReadingStore
    @ObservationIgnored private let sync: ReadingSync?
    @ObservationIgnored private let years: BookYears
    @ObservationIgnored private var entries: [LibraryEntry] = []
    @ObservationIgnored private var isWorking = false
    @ObservationIgnored private var hasChanged = false
    @ObservationIgnored private var yearSearch: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    init(store: ReadingStore = .shared, sync: ReadingSync? = .shared) {
        self.store = store
        self.sync = sync
        years = BookYears(file: store.directory.appendingPathComponent("BookYears.json"))
    }

    /// Keep up with the library, with reading, and with other Macs.
    func follow(_ library: LibraryStore) {
        library.$entries
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] entries in
                MainActor.assumeIsolated { self?.update(entries) }
            }
            .store(in: &subscriptions)
        let center = NotificationCenter.default
        for name in [
            Notification.Name.humanistReadingDataSynced,
            NSWindow.didBecomeKeyNotification,
        ] {
            center.publisher(for: name)
                .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in
                    MainActor.assumeIsolated { self?.update() }
                }
                .store(in: &subscriptions)
        }
    }

    // MARK: - Reading status

    func status(of id: UUID) -> ReadingStatus { contents.statuses[id] ?? .unread }

    func books(with status: ReadingStatus) -> [UUID] {
        entries.map(\.id).filter { self.status(of: $0) == status }
    }

    /// The library's id for a file.
    func bookID(for url: URL) -> UUID? {
        let file = url.canonicalForFile
        return entries.first { $0.epubURL.canonicalForFile == file }?.id
    }

    func setStatus(_ status: ReadingStatus, for ids: [UUID]) {
        for id in ids { contents.statuses[id] = status == .unread ? nil : status }
        let store = store, sync = sync
        Task {
            await Task.detached(priority: .userInitiated) {
                for id in ids {
                    let record = ReadingStatusRecord(bookID: id, status: status)
                    if store.save(record) { sync?.changed(record.key) }
                }
            }.value
            update()
        }
    }

    // MARK: - Smart collections

    func smartCollection(_ id: UUID) -> SmartCollection? {
        contents.smartCollections.first { $0.id == id }
    }

    func save(_ collection: SmartCollection) {
        var collection = collection
        collection.updatedAt = Date()
        if store.save(collection) { sync?.changed(collection.key) }
        update()
    }

    func delete(_ collection: SmartCollection) {
        var collection = collection
        collection.isDeleted = true
        save(collection)
    }

    /// The books a collection would have now.
    func members(of collection: SmartCollection) async -> [UUID] {
        if collection.asksForYear { findYears() }
        let entries = entries, statuses = contents.statuses, years = years
        return await Task.detached(priority: .userInitiated) {
            collection.members(of: Self.books(entries, statuses, years.known))
        }.value
    }

    /// Books that conditions about genre can't judge.
    var booksWithoutGenre: Int {
        entries.count { $0.genre == nil || $0.genre == .uncategorized }
    }

    /// Books that conditions about the year can't judge.
    var booksWithoutYear: Int {
        let known = years.known
        return entries.count { known[$0.id] == nil }
    }

    // MARK: - Working it out

    func update(_ entries: [LibraryEntry]? = nil) {
        if let entries { self.entries = entries }
        guard !isWorking else { hasChanged = true; return }
        isWorking = true
        Task {
            repeat {
                hasChanged = false
                let new = await Self.contents(of: self.entries, in: store, years: years)
                // Something changed meanwhile, such as a status just chosen.
                if !hasChanged, new != contents { contents = new }
            } while hasChanged
            isWorking = false
            if contents.smartCollections.contains(where: \.asksForYear) { findYears() }
        }
    }

    @concurrent
    nonisolated static func contents(
        of entries: [LibraryEntry], in store: ReadingStore, years: BookYears
    ) async -> Contents {
        let chosen = Dictionary(
            store.records(ReadingStatusRecord.self).map { ($0.bookID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let started = store.keysWithPositions()
        var out = Contents()
        for entry in entries {
            let status = ReadingStatus.of(
                chosen: chosen[entry.id],
                position: entry.readingPosition(in: store, among: started)
            )
            if status != .unread { out.statuses[entry.id] = status }
            out.counts[status, default: 0] += 1
        }
        out.smartCollections = store.records(SmartCollection.self)
            .filter { !$0.isDeleted }
            .sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame
                    ? $0.key < $1.key : order == .orderedAscending
            }
        if !out.smartCollections.isEmpty {
            let candidates = books(entries, out.statuses, years.known)
            for collection in out.smartCollections {
                out.members[collection.id] = collection.members(of: candidates)
            }
        }
        return out
    }

    private nonisolated static func books(
        _ entries: [LibraryEntry], _ statuses: [UUID: ReadingStatus], _ years: [UUID: Int]
    ) -> [SmartCondition.Book] {
        entries.map {
            .init(entry: $0, status: statuses[$0.id] ?? .unread, year: years[$0.id])
        }
    }

    /// Look up the years that aren't known yet. Opens every new book once,
    /// so it only happens when a collection asks.
    private func findYears() {
        guard yearSearch == nil else { return }
        let books = entries.filter { !$0.isPDF }.map { (id: $0.id, epubURL: $0.epubURL) }
        let years = years
        yearSearch = Task {
            let found = await Task.detached(priority: .utility) {
                years.find(for: books) { left in
                    Task { @MainActor in self.yearsLeft = left }
                }
            }.value
            yearsLeft = 0
            yearSearch = nil
            if found { update() }
        }
    }
}

extension LibraryEntry {
    /// Where the user is in the book. `keys` are the books that have a
    /// position, if known, to save looking for the rest.
    func readingPosition(
        in store: ReadingStore = .shared, among keys: Set<String>? = nil
    ) -> ReadingPosition? {
        guard let hash = epubContentHash else { return nil }
        // Kept under the book's identity, so that it survives saving in the
        // editor. Books not opened since that began have it under the hash.
        let key = AnnotationKey.resolve(bookID: epubBookID, contentHash: hash)
        for key in [key, hash] where keys?.contains(key) ?? true {
            if let position = store.position(for: key) { return position }
        }
        return nil
    }
}
