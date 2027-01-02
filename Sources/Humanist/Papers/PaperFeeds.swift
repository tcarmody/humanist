import Foundation
import Observation

/// Adds the new papers of the lists that are switched on, while Humanist is
/// open.
@MainActor
@Observable
final class PaperFeeds {

    static let shared = PaperFeeds(
        lists: .shared, adder: .shared, shelf: .shared, store: .shared, sync: .shared
    )

    private(set) var feeds: [PaperSource: PaperFeed] = [:]
    private(set) var isRunning = false

    @ObservationIgnored private let lists: PaperLists
    @ObservationIgnored private let adder: PaperAdder
    @ObservationIgnored private let shelf: PaperShelf
    @ObservationIgnored private let store: ReadingStore
    @ObservationIgnored private let sync: ReadingSync?
    @ObservationIgnored private let mac: String
    @ObservationIgnored private weak var library: LibraryStore?
    /// What a list has is being passed over, so nothing may be added yet.
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var observer: (any NSObjectProtocol)?

    init(
        lists: PaperLists, adder: PaperAdder, shelf: PaperShelf, store: ReadingStore,
        sync: ReadingSync?, mac: String = ReadingSync.thisMac()
    ) {
        self.lists = lists
        self.adder = adder
        self.shelf = shelf
        self.store = store
        self.sync = sync
        self.mac = mac
        readFeeds()
    }

    /// Looks twice an hour whether a list is due. The first time waits until
    /// the library and another Mac's choices are there.
    func start(_ library: LibraryStore) {
        self.library = library
        observer = NotificationCenter.default.addObserver(
            forName: .humanistReadingDataSynced, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.readFeeds() } }
        clock = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            while !Task.isCancelled {
                await self?.run()
                try? await Task.sleep(for: .seconds(1800))
            }
        }
    }

    func feed(_ source: PaperSource) -> PaperFeed { feeds[source] ?? PaperFeed(source: source) }
    func isOnHere(_ source: PaperSource) -> Bool { feed(source).mac == mac }

    // MARK: - What the user chooses

    /// On a Mac that isn't the one doing it, this takes over.
    func switchOn(_ source: PaperSource) async {
        guard !isStarting else { return }
        isStarting = true
        var feed = feed(source)
        let isNew = feed.mac == nil
        feed.mac = mac
        feed.macName = Host.current().localizedName
        feed.checkedAt = nil
        save(feed)
        if lists.groups(source).isEmpty { await lists.check(source) }
        if isNew {
            var feed = self.feed(source)
            feed.begin(with: lists.groups(source), now: Date())
            save(feed)
        }
        isStarting = false
        await run()
    }

    func switchOff(_ source: PaperSource) {
        var feed = feed(source)
        feed.mac = nil
        feed.macName = nil
        save(feed)
    }

    func set(_ source: PaperSource, count: Int? = nil, words: [String]? = nil) {
        let old = feed(source)
        var feed = old
        if let count { feed.count = count }
        if let words { feed.words = words }
        guard feed != old else { return }
        // So that the next look takes the change into account.
        feed.checkedAt = nil
        save(feed)
    }

    private func save(_ feed: PaperFeed) {
        feeds[feed.source] = feed
        if store.save(feed) { sync?.changed(feed.key) }
    }

    private func readFeeds() {
        feeds = Dictionary(
            store.records(PaperFeed.self).map { ($0.source, $0) }, uniquingKeysWith: { first, _ in first }
        )
    }

    // MARK: - Adding

    /// Adds what is new on the lists that are due.
    func run(now: Date = Date()) async {
        // Without the library and its papers, everything would look new.
        guard !isRunning, !isStarting, let library, library.loadState == .loaded, shelf.isReady else { return }
        isRunning = true
        defer { isRunning = false }
        // Those that came while the model for search wasn't running.
        adder.queueForIndex(library.entries.filter { shelf.newIDs.contains($0.id) })
        await adder.index()
        for source in PaperSource.allCases where isOnHere(source) && feed(source).isDue(at: now) {
            await lists.check(source, now: now)
            // Without a connection, look again in half an hour.
            guard lists.lists[source]?.checkedAt == now else { continue }
            let papers = feed(source).picks(
                from: lists.groups(source), inLibrary: Set(shelf.files.keys), now: now
            )
            adder.add(papers, to: library, from: source)
            await adder.finish()
            guard isOnHere(source) else { continue }
            var feed = feed(source)
            let added = papers.compactMap(\.arxivID).filter { shelf.files[$0] != nil }
            feed.remember(added)
            // One that failed is tried again as long as the list has it, and
            // what was over the limit comes next time.
            let isDone = added.count == papers.count && papers.count < PaperFeed.most
                && lists.problems[source] == nil
            feed.checkedAt = now
            feed.retryAt = isDone ? nil : now.addingTimeInterval(PaperFeed.pause / 4)
            save(feed)
        }
    }
}
