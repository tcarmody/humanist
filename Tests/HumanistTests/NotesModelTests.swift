import XCTest
@testable import Humanist

@MainActor
final class NotesModelTests: XCTestCase {

    private var tempDir: URL!
    private var store: ReadingStore!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotesModelTests-\(UUID().uuidString)")
        store = ReadingStore(directory: tempDir)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    private func mark(
        _ text: String?, note: String? = nil, color: HighlightColor? = nil,
        chapter: Int = 0, at time: TimeInterval = 1000
    ) -> Annotation {
        Annotation(
            chapterIdx: chapter, selectedText: text, note: note,
            kind: text == nil ? .bookmark : note == nil ? .highlight : .passage,
            createdAt: Date(timeIntervalSince1970: time),
            updatedAt: Date(timeIntervalSince1970: time), color: color
        )
    }

    private func entry(_ title: String, hash: String?, bookID: String? = nil) -> LibraryEntry {
        LibraryEntry(
            epubURL: tempDir.appendingPathComponent("\(title).epub"), title: title, addedAt: Date(),
            epubContentHash: hash, epubBookID: bookID
        )
    }

    private func read(_ entries: [LibraryEntry]) async -> [NotesModel.Book] {
        await NotesModel.read(entries.compactMap(NotesModel.Source.init), from: store)
    }

    func test_groupsByBookLatestFirstInReadingOrder() async {
        store.changeMarks(for: "h1") {
            $0.add(mark("late", chapter: 5, at: 1000))
            $0.add(mark("early", chapter: 1, at: 1100))
        }
        store.changeMarks(for: "h2") { $0.add(mark("other", at: 2000)) }
        let books = await read([
            entry("One", hash: "h1"), entry("Two", hash: "h2"),
            entry("Unmarked", hash: "h3"), entry("Never opened", hash: nil),
        ])
        XCTAssertEqual(books.map(\.title), ["Two", "One"])
        XCTAssertEqual(books[1].marks.map(\.selectedText), ["early", "late"])
    }

    func test_marksUnderAnEarlierKeyAreShownOnceAndDeletedOnesStayAway() async {
        let kept = mark("kept"), deleted = mark("deleted")
        // Left behind by saves in the editor.
        for hash in ["old", "now"] {
            store.changeMarks(for: hash) { $0.add(kept); $0.add(deleted) }
        }
        let key = AnnotationKey.resolve(bookID: "book", contentHash: "now")
        store.adopt(from: "now", into: key)
        store.changeMarks(for: key) { $0.remove(id: deleted.id, shown: nil) }
        let books = await read([entry("Book", hash: "now", bookID: "book")])
        XCTAssertEqual(books.map(\.id), [key])
        XCTAssertEqual(books.first?.marks.map(\.selectedText), ["kept"])
    }

    func test_marksInBooksOutsideTheLibraryAreShown() async {
        store.changeMarks(for: "gone") { $0.add(mark("still here")) }
        let books = await read([])
        XCTAssertEqual(books.first?.marks.map(\.selectedText), ["still here"])
        XCTAssertNil(books.first?.url)
    }

    func test_filters() async {
        store.changeMarks(for: "h1") {
            $0.add(mark("Μῆνιν ἄειδε", color: .green, at: 1))
            $0.add(mark("goddess", note: "the Muse", color: .blue, at: 2))
            $0.add(mark("plain", at: 3))
            $0.add(mark(nil, at: 4))
        }
        let books = await read([entry("Iliad", hash: "h1")])
        func texts(_ change: (inout NotesModel.Filter) -> Void) -> [String?] {
            var filter = NotesModel.Filter()
            change(&filter)
            return filter.apply(to: books).flatMap(\.marks).map(\.selectedText)
        }
        XCTAssertEqual(texts { _ in }.count, 4)
        XCTAssertEqual(texts { $0.text = "μηνιν" }, ["Μῆνιν ἄειδε"])
        XCTAssertEqual(texts { $0.text = "muse" }, ["goddess"])
        XCTAssertEqual(texts { $0.text = "iliad" }.count, 4)
        XCTAssertEqual(texts { $0.text = "odyssey" }, [])
        XCTAssertEqual(texts { $0.kind = .notes }, ["goddess"])
        XCTAssertEqual(texts { $0.kind = .bookmarks }, [nil])
        XCTAssertEqual(texts { $0.kind = .highlights }.count, 3)
        XCTAssertEqual(texts { $0.color = .green }, ["Μῆνιν ἄειδε"])
        // From before there were colors.
        XCTAssertEqual(texts { $0.color = .yellow }, ["plain"])
    }
}
