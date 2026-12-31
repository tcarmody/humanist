import LibraryIndexing
import XCTest
@testable import Humanist

@MainActor
final class LibraryNotesLookupTests: XCTestCase {
    private var folder: URL!
    private var store: ReadingStore!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("NotesLookup-\(UUID().uuidString)")
        store = ReadingStore(directory: folder)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func add(_ texts: [(text: String, note: String?)], to hash: String) {
        store.changeMarks(for: hash) { history in
            for (number, item) in texts.enumerated() {
                let date = Date(timeIntervalSince1970: Double(1000 + number))
                history.add(Annotation(
                    chapterIdx: 2, selectedText: item.text, note: item.note,
                    kind: item.note == nil ? .highlight : .passage,
                    createdAt: date, updatedAt: date
                ))
            }
        }
    }

    private func entry(_ title: String, hash: String) -> LibraryEntry {
        LibraryEntry(
            epubURL: folder.appendingPathComponent("\(title).epub"), title: title,
            addedAt: Date(), epubContentHash: hash
        )
    }

    private func search(
        _ args: LibraryChatTools.SearchNotesArgs, _ entries: [LibraryEntry],
        vectors: [String: [Float]] = [:]
    ) async throws -> (text: String, hits: [LibraryEmbeddingIndex.Hit]) {
        try await LibraryChatTools.searchNotes(
            args, entries: entries, scope: nil, excluded: [], registry: .init(), search: nil,
            store: store, maxParaChars: 500, queryVector: vectors.isEmpty ? nil : [1, 0],
            embed: { $0.map { vectors[$0] ?? [0, 1] } }
        )
    }

    func test_fewMarksAreAllGivenLatestFirst() async throws {
        add([("Memory is a duty.", nil), ("Time heals.", "Does it?")], to: "h")
        let found = try await search(.init(query: "memory"), [entry("Book", hash: "h")])
        XCTAssertTrue(found.text.contains("2 in 1 books"), found.text)
        XCTAssertTrue(found.text.contains("• The user's note: Does it?"))
        XCTAssertEqual(found.hits.map(\.text), ["Time heals.", "Memory is a duty."])
        XCTAssertTrue(found.text.contains("[book:0 chapter:2] marked 1970-01-01"))
        let notes = try await search(.init(notesOnly: true), [entry("Book", hash: "h")])
        XCTAssertEqual(notes.hits.map(\.text), ["Time heals."])
    }

    func test_manyMarksAreRankedByMeaningThenWords() async throws {
        add([("Recollection fades.", nil), ("A note on memory.", nil)]
            + (0..<30).map { ("Other \($0)", nil) }, to: "h")
        let book = entry("Book", hash: "h")
        let byMeaning = try await search(
            .init(query: "memory", limit: 1), [book], vectors: ["Recollection fades.": [1, 0]]
        )
        XCTAssertEqual(byMeaning.hits.map(\.text), ["Recollection fades."])
        let byWords = try await search(.init(query: "memory", limit: 1), [book])
        XCTAssertEqual(byWords.hits.map(\.text), ["A note on memory."])
    }

    func test_noMarks() async throws {
        let found = try await search(.init(), [entry("Book", hash: "h")])
        XCTAssertTrue(found.hits.isEmpty)
    }

    func test_questionsAboutTheUsersNotes() {
        for question in [
            "What have I marked about memory?", "Summarize my notes on ritual",
            "which passages did I highlight in Arendt?", "Show the notes that I wrote on time",
            "What are my own highlights?",
        ] {
            XCTAssertTrue(LibraryChatTools.asksAboutNotes(question), question)
        }
        for question in [
            "What does Mark Twain say about memory?", "Which of my books discuss memory?",
            "Is there a note on the text in Being and Time?",
        ] {
            XCTAssertFalse(LibraryChatTools.asksAboutNotes(question), question)
        }
    }
}
