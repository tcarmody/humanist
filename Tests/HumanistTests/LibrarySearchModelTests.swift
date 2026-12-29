import XCTest
import Document
import EPUB
import LibraryIndexing
@testable import Humanist

@MainActor
final class LibrarySearchModelTests: XCTestCase {

    private var tempDir: URL!
    private var library: LibraryStore!
    private var search: LibrarySearchModel!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibrarySearchModelTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempDir, withIntermediateDirectories: true
        )
        library = LibraryStore(storeURL: tempDir.appendingPathComponent("library.json"))
        search = LibrarySearchModel(
            indexURL: tempDir.appendingPathComponent("Search/passages.sqlite"),
            // Tests call update() themselves.
            delay: .seconds(3600)
        )
        search.start(library: library)
    }

    override func tearDown() async throws {
        search = nil
        library = nil
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    private func addBook(_ name: String, _ text: String) throws -> UUID {
        let url = tempDir.appendingPathComponent("\(name).epub")
        try EPUBBuilder().write(
            book: Book(
                title: name, author: "A", language: .en,
                chapters: [Chapter(title: "One", blocks: [
                    .paragraph(runs: [InlineRun(text)]),
                ])]
            ),
            to: url
        )
        library.recordConversion(epubURL: url, title: name, languages: ["en"])
        return try XCTUnwrap(library.entries.first { $0.title == name }).id
    }

    private func booksMatching(_ text: String) async throws -> [UUID] {
        let query = try XCTUnwrap(FullTextQuery(text))
        return try await search.results(
            for: query, among: Set(library.entries.map(\.id)), limit: 10
        ).books.map(\.id)
    }

    func test_indexFollowsTheLibrary() async throws {
        let kept = try addBook("kept", "A white whale.")
        let removed = try addBook("removed", "Another whale.")
        await search.update()
        let both = try await booksMatching("whale")
        XCTAssertEqual(Set(both), [kept, removed])
        XCTAssertEqual(search.revision, 1)
        XCTAssertNil(search.progress)

        library.remove(removed)
        await search.update()
        let one = try await booksMatching("whale")
        XCTAssertEqual(one, [kept])
        XCTAssertEqual(search.revision, 2)

        await search.update()
        XCTAssertEqual(search.revision, 2, "Nothing changed")
    }

    func test_resultsRespectFiltersAndCountEverything() async throws {
        let a = try addBook("a", "whale")
        _ = try addBook("b", "whale")
        await search.update()
        let query = try XCTUnwrap(FullTextQuery("whale"))
        let filtered = try await search.results(for: query, among: [a], limit: 10)
        XCTAssertEqual(filtered.books.map(\.id), [a])
        XCTAssertEqual(filtered.bookCount, 1)
        let limited = try await search.results(
            for: query, among: Set(library.entries.map(\.id)), limit: 1
        )
        XCTAssertEqual(limited.books.count, 1)
        XCTAssertEqual(limited.bookCount, 2)
        XCTAssertEqual(limited.passageCount, 2)
    }

    func test_unreadableBooksAreReportedAsUncovered() async throws {
        let broken = tempDir.appendingPathComponent("broken.epub")
        try Data("not a zip".utf8).write(to: broken)
        library.recordConversion(epubURL: broken, title: "broken", languages: [])
        await search.update()
        XCTAssertEqual(search.uncoveredCount, 1)
        XCTAssertNil(search.failure)
    }

    func test_queuedJumpIsTakenOnce() {
        let url = tempDir.appendingPathComponent("book.epub")
        let jump = OpenRouter.PassageJump(
            chapterIdx: 2, paragraphIdx: 5, highlights: ["whale"]
        )
        OpenRouter.queueJump(jump, for: url)
        XCTAssertEqual(OpenRouter.takeJump(for: url), jump)
        XCTAssertNil(OpenRouter.takeJump(for: url))
    }
}
