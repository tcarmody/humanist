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

    // MARK: - Chat's find_text tool

    private func findText(
        _ json: String, scope: Set<URL>? = nil, excluded: Set<URL> = [],
        registry: LibraryChatTools.TurnBookRegistry = .init()
    ) async throws -> (text: String, hits: [LibraryEmbeddingIndex.Hit]) {
        try await LibraryChatTools.findText(
            inputJSON: Data(json.utf8), entries: library.entries,
            scope: scope, excluded: excluded, registry: registry,
            search: search, maxParaChars: 4_000
        )
    }

    func test_findTextReturnsCitablePassages() async throws {
        _ = try addBook("other", "An act of speech.")
        let id = try addBook("austin", "Every speech act counts.")
        await search.update()
        let registry = LibraryChatTools.TurnBookRegistry()
        _ = registry.index(
            for: URL(fileURLWithPath: "/tmp/earlier.epub"), title: "Earlier", author: nil
        )
        let found = try await findText(#"{"query": "\"speech act\""}"#, registry: registry)
        let hit = try XCTUnwrap(found.hits.first)
        XCTAssertEqual(found.hits.count, 1)
        XCTAssertEqual(hit.epubURL, library.entries.first { $0.id == id }?.epubURL)
        XCTAssertEqual(hit.text, "Every speech act counts.")
        XCTAssertTrue(found.text.contains(
            "[book:1 chapter:\(hit.chapterIdx) para:\(hit.paragraphIdx)]"
        ), found.text)
        XCTAssertTrue(found.text.contains("matches 1 paragraphs in 1 books"), found.text)
    }

    func test_findTextMatchesWholeWordsOnly() async throws {
        _ = try addBook("a", "An introduction.")
        await search.update()
        let found = try await findText(#"{"query": "intro"}"#)
        XCTAssertTrue(found.hits.isEmpty)
    }

    func test_findTextHonoursScopeExclusionsAndBook() async throws {
        let a = try addBook("a", "whale")
        let b = try addBook("b", "whale")
        await search.update()
        func url(_ id: UUID) -> URL { library.entries.first { $0.id == id }!.epubURL }

        let scoped = try await findText(#"{"query": "whale"}"#, scope: [url(a)])
        XCTAssertEqual(scoped.hits.map(\.bookTitle), ["a"])
        let excluding = try await findText(#"{"query": "whale"}"#, excluded: [url(a)])
        XCTAssertEqual(excluding.hits.map(\.bookTitle), ["b"])

        let registry = LibraryChatTools.TurnBookRegistry()
        _ = registry.index(for: url(b), title: "b", author: nil)
        let one = try await findText(#"{"query": "whale", "book": 0}"#, registry: registry)
        XCTAssertEqual(one.hits.map(\.bookTitle), ["b"])
        let past = try await findText(
            #"{"query": "whale", "book": 0, "offset": 1}"#, registry: registry
        )
        XCTAssertTrue(past.hits.isEmpty)
        do {
            _ = try await findText(#"{"query": "whale", "book": 7}"#, registry: registry)
            XCTFail("Unknown book should be an error the model can read")
        } catch {}
    }

    func test_findTextSaysWhenTheIndexHasntBeenCheckedYet() async throws {
        _ = try addBook("a", "whale")
        let early = try await findText(#"{"query": "whale"}"#)
        XCTAssertTrue(early.text.contains("may be missing matches"), early.text)
        await search.update()
        let later = try await findText(#"{"query": "whale"}"#)
        XCTAssertFalse(later.text.contains("Note:"), later.text)
    }

    func test_findTextSaysWhenBooksWerentCovered() async throws {
        let broken = tempDir.appendingPathComponent("broken.epub")
        try Data("not a zip".utf8).write(to: broken)
        library.recordConversion(epubURL: broken, title: "broken", languages: [])
        await search.update()
        let found = try await findText(#"{"query": "whale"}"#)
        XCTAssertTrue(found.text.contains("found no matching paragraphs"))
        XCTAssertTrue(found.text.contains("1 books in the library couldn't be searched"), found.text)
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
