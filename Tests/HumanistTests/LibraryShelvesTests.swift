import LibraryIndexing
import Pipeline
import XCTest
@testable import Humanist

@MainActor
final class LibraryShelvesTests: XCTestCase {

    private var folder: URL!
    private var store: ReadingStore!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Shelves-\(UUID().uuidString)")
        store = ReadingStore(directory: folder.appendingPathComponent("A"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func book(
        _ title: String, author: String? = nil, genre: BookGenre? = nil,
        languages: [String] = ["en"], file: String = "epub", hash: String? = nil,
        added: Date = Date()
    ) -> LibraryEntry {
        LibraryEntry(
            epubURL: URL(fileURLWithPath: "/tmp/\(title).\(file)"), title: title,
            languages: languages, addedAt: added, conversionType: file == "pdf" ? nil : .digital,
            author: author, genre: genre, epubContentHash: hash
        )
    }

    // MARK: - Status

    func test_readingOnChangesAStatusUnlessTheBookIsFinished() {
        let chosenAt = Date(timeIntervalSince1970: 1_000)
        func status(_ chosen: ReadingStatus?, place: Double?, at time: Double) -> ReadingStatus {
            .of(
                chosen: chosen.map { .init(bookID: UUID(), status: $0, updatedAt: chosenAt) },
                position: place.map {
                    ReadingPosition(
                        contentHash: "x", spineIndex: 0, scrollFraction: $0,
                        updatedAt: Date(timeIntervalSince1970: time)
                    )
                }
            )
        }
        XCTAssertEqual(status(nil, place: nil, at: 0), .unread)
        XCTAssertEqual(status(nil, place: 0, at: 5_000), .unread, "Only opened.")
        XCTAssertEqual(status(nil, place: 0.5, at: 5_000), .reading)
        XCTAssertEqual(status(.wantToRead, place: 0.5, at: 500), .wantToRead)
        XCTAssertEqual(status(.wantToRead, place: 0.5, at: 5_000), .reading)
        XCTAssertEqual(status(.unread, place: 0.5, at: 500), .unread)
        XCTAssertEqual(status(.finished, place: 0.5, at: 5_000), .finished)
    }

    func test_statusesAreKeptAndCounted() async {
        let read = book("Read"), started = book("Started", hash: "h1"), new = book("New")
        store.savePosition(.init(contentHash: "h1", spineIndex: 3))
        store.save(ReadingStatusRecord(bookID: read.id, status: .finished))
        let years = BookYears(file: folder.appendingPathComponent("years.json"))
        let contents = await LibraryShelves.contents(
            of: [read, started, new], in: store, years: years
        )
        XCTAssertEqual(contents.statuses, [read.id: .finished, started.id: .reading])
        XCTAssertEqual(contents.counts, [.finished: 1, .reading: 1, .unread: 1])
    }

    // MARK: - Conditions

    private func meets(
        _ entry: LibraryEntry, _ field: SmartCondition.Field,
        _ comparison: SmartCondition.Comparison, _ value: String,
        status: ReadingStatus = .unread, year: Int? = nil
    ) -> Bool {
        SmartCondition(field: field, comparison: comparison, value: value)
            .matches(.init(entry: entry, status: status, year: year))
    }

    func test_conditions() {
        let kant = book(
            "Kritik der Urteilskraft", author: "Immanuel Kant",
            genre: .philosophyEarlyModern, languages: ["ger"],
            added: Date(timeIntervalSinceNow: -40 * 86_400)
        )
        XCTAssertTrue(meets(kant, .genre, .equal, "family:Philosophy"))
        XCTAssertTrue(meets(kant, .genre, .equal, "philosophyEarlyModern"))
        XCTAssertTrue(meets(kant, .genre, .notEqual, "philosophyModern"))
        XCTAssertFalse(meets(book("No genre"), .genre, .equal, "family:Philosophy"))
        XCTAssertTrue(meets(kant, .language, .equal, "de"))
        XCTAssertTrue(meets(kant, .author, .contains, "kant"))
        XCTAssertFalse(meets(kant, .author, .excludes, "kant"))
        XCTAssertFalse(meets(kant, .title, .contains, " "))
        XCTAssertTrue(meets(kant, .year, .before, "1950", year: 1790))
        XCTAssertFalse(meets(kant, .year, .before, "1950"), "The year isn't known.")
        XCTAssertFalse(meets(kant, .added, .withinDays, "30"))
        XCTAssertTrue(meets(kant, .added, .beforeDays, "30"))
        XCTAssertTrue(meets(book("Scan", file: "pdf"), .type, .equal, SmartCondition.pdf))
        XCTAssertTrue(meets(kant, .status, .notEqual, "finished", status: .reading))
        XCTAssertFalse(SmartCondition(field: .year, comparison: .before, value: "soon").isComplete)
    }

    func test_smartCollectionsFillThemselves() async throws {
        let old = book("Old", genre: .philosophyModern)
        let read = book("Read", genre: .philosophyModern)
        let novel = book("Novel", genre: .fictionMystery)
        store.save(ReadingStatusRecord(bookID: read.id, status: .finished))
        var smart = SmartCollection(name: "To read", conditions: [
            .init(field: .status, comparison: .equal, value: "unread"),
            .init(field: .genre, comparison: .equal, value: "family:Philosophy"),
        ])
        store.save(smart)
        let years = BookYears(file: folder.appendingPathComponent("years.json"))
        let all = [old, read, novel]
        var contents = await LibraryShelves.contents(of: all, in: store, years: years)
        XCTAssertEqual(contents.members[smart.id], [old.id])
        smart.matchesAll = false
        store.save(smart)
        contents = await LibraryShelves.contents(of: all, in: store, years: years)
        XCTAssertEqual(contents.members[smart.id], all.map(\.id))
        smart.isDeleted = true
        store.save(smart)
        contents = await LibraryShelves.contents(of: all, in: store, years: years)
        XCTAssertEqual(contents.smartCollections, [])
    }

    func test_genreChoicesNameFamiliesOnce() {
        let values = SmartCondition.genreChoices.map(\.value)
        XCTAssertEqual(Set(values).count, values.count)
        XCTAssertTrue(values.contains("family:Philosophy"))
        XCTAssertFalse(values.contains("family:Poetry"))
        XCTAssertFalse(values.contains(BookGenre.philosophy.rawValue))
    }

    // MARK: - Two Macs

    func test_statusesAndSmartCollectionsReachTheOtherMac() async {
        let shared = folder.appendingPathComponent("Shared")
        let other = ReadingStore(directory: folder.appendingPathComponent("B"))
        let a = ReadingSync(store: store, mac: "a", folder: { shared })
        let b = ReadingSync(store: other, mac: "b", folder: { shared })
        let status = ReadingStatusRecord(bookID: UUID(), status: .wantToRead)
        var smart = SmartCollection(name: "Recent", conditions: [
            .init(field: .added, comparison: .withinDays, value: "30"),
        ])
        store.save(status)
        store.save(smart)
        await a.sync()
        await b.sync()
        XCTAssertEqual(other.record(ReadingStatusRecord.self, for: status.key)?.status, .wantToRead)
        XCTAssertEqual(other.records(SmartCollection.self).map(\.name), ["Recent"])

        other.save(ReadingStatusRecord(bookID: status.bookID, status: .finished))
        b.changed(status.key)
        smart.isDeleted = true
        other.save(smart)
        b.changed(smart.key)
        await b.sync()
        await a.sync()
        XCTAssertEqual(store.record(ReadingStatusRecord.self, for: status.key)?.status, .finished)
        XCTAssertEqual(store.record(SmartCollection.self, for: smart.key)?.isDeleted, true)
    }
}
