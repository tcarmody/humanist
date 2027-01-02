import LibraryIndexing
import Writing
import XCTest
@testable import Humanist

@MainActor
final class EditionsTests: XCTestCase {

    private func entry(_ title: String, by author: String? = "James Joyce", _ paragraphs: [String] = []) throws -> LibraryEntry {
        var project = WritingProject(title: title, by: "a")
        project.setForm(.book, by: "a")
        let chapter = project.add("One", by: "a")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        if !paragraphs.isEmpty {
            addTeardownBlock { try? FileManager.default.removeItem(at: file) }
            try BookWriter.write(project.manuscript(
                texts: [chapter: paragraphs.map { DraftBlock(.paragraph, $0) }], unwritten: .leaveOut
            ), to: file)
        }
        return LibraryEntry(epubURL: file, title: title, addedAt: Date(), author: author, sourceContentHashes: [])
    }

    private let texts = [
        "The ferryman Anselm untied his boat before dawn.",
        "Nobody in Harrowgate had paid him since Michaelmas.",
        "He counted eleven coins, and then the river took them.",
        "By noon the millstream had swallowed the orchard wall.",
    ]

    func test_matchingByHandIsKept() async throws {
        let store = ReadingStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let left = try entry("Ferry", texts), right = try entry("Ferry, Revised", texts)
        func open(_ left: LibraryEntry, _ right: LibraryEntry) async -> EditionsModel {
            let model = EditionsModel(left: left, right: right, store: store, changed: { _ in })
            await model.load()
            return model
        }
        let model = await open(left, right)
        let books = try XCTUnwrap(model.books)
        XCTAssertNil(model.failure)
        XCTAssertTrue(books.isOneWork)
        XCTAssertEqual(store.records(EditionPair.self).map(\.key), [EditionPair(right.id, left.id).key])

        let at = try XCTUnwrap(books.leftTexts.firstIndex(of: texts[1]))
        model.select(.init(side: .left, at: at))
        XCTAssertEqual(model.passages().map(\.text), [texts[1], texts[1]])
        XCTAssertTrue(model.passages()[1].citation.plain.contains("Ferry, Revised"))
        model.startPicking()
        await model.join(.init(side: .right, at: at + 1))
        XCTAssertFalse(model.isPicking)
        XCTAssertEqual(model.selectedPoint, .init(left: at, right: at + 1))
        XCTAssertTrue(try XCTUnwrap(model.selectedRow).left.contains(at))

        // The other way round, and later.
        let again = await open(right, left)
        XCTAssertEqual(again.books?.points, [.init(left: at + 1, right: at)])
        again.select(.init(side: .left, at: at + 1))
        await again.removeMatch()
        XCTAssertEqual(again.books?.points, [])
        XCTAssertEqual(store.records(EditionPair.self).first?.matches, [])
    }

    func test_aMatchFindsItsParagraphsAgain() {
        let one = UUID(), other = UUID()
        var pair = EditionPair(one, other)
        pair.set([.init(left: 1, right: 2)], left: one, texts, texts)
        XCTAssertEqual(pair.points(left: one, ["New", "Front"] + texts, texts), [.init(left: 3, right: 2)])
        XCTAssertEqual(pair.points(left: other, texts, texts), [.init(left: 2, right: 1)])
        XCTAssertEqual(pair.points(left: one, ["Nothing of it"], texts), [])
        XCTAssertFalse(pair.key.contains("."))
        XCTAssertEqual(pair.partner(of: other), one)
    }

    func test_suggestions() throws {
        let book = try entry("Ulysses")
        let same = try entry("Ulysses: The 1922 Text", by: "Joyce, James"), other = try entry("Dubliners")
        let stranger = try entry("Ulysses in Progress", by: "M. Groden"), compared = try entry("Odyssey", by: "Homer")
        let found = EditionFinder.candidates(
            for: book, in: [other, stranger, compared, same, book], compared: [compared.id]
        )
        XCTAssertEqual(found.compared.map(\.id), [compared.id])
        XCTAssertEqual(found.sameTitle.map(\.id), [same.id])
        XCTAssertEqual(found.sameAuthor.map(\.id), [other.id])
    }

    func test_editionsAreNoDuplicates() throws {
        let a = try entry("Ulysses"), b = try entry("Ulysses"), c = try entry("Ulysses")
        func group(_ tier: DuplicateDetector.Tier, _ entries: [LibraryEntry]) -> DuplicateDetector.Group {
            .init(tier: tier, entries: entries, suggestedCanonicalID: entries[0].id)
        }
        let model = DuplicateReviewModel()
        let same = group(.identicalEPUBs, [a, b]), three = group(.identicalTitleAuthor, [a, b, c])
        model.keepEditions(in: [same, group(.identicalTitleAuthor, [a, b]), three], pairs: [EditionPair(a.id, b.id)])
        XCTAssertEqual(model.groups, [same, three])
        XCTAssertEqual(model.keepBothPerEntry, [a.id, b.id])
    }
}
