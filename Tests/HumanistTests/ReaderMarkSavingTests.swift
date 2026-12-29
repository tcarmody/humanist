import Document
import EPUB
import XCTest
@testable import Humanist

/// The EPUB reader never drops a mark without saying so.
@MainActor
final class ReaderMarkSavingTests: XCTestCase {

    private var tempDir: URL!

    override func setUp() async throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderMarkSavingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempDir, withIntermediateDirectories: true
        )
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: tempDir)
    }

    private func makeBook() throws -> URL {
        let url = tempDir.appendingPathComponent("book.epub")
        try EPUBBuilder().write(
            book: Book(title: "Book", author: "A", language: .en, chapters: [
                Chapter(title: "One", blocks: [.paragraph(runs: [InlineRun("Text")])]),
            ]),
            to: url
        )
        return url
    }

    private func waitUntilIdentified(_ model: ReaderViewModel) async throws {
        for _ in 0..<500 where model.contentHash == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(model.contentHash)
        // The marks are loaded shortly after.
        try await Task.sleep(for: .milliseconds(300))
    }

    func test_marksMadeWhileTheBookOpensAreSaved() async throws {
        let url = try makeBook()
        let model = ReaderViewModel(epubURL: url)
        XCTAssertNil(model.contentHash)
        let mark = try XCTUnwrap(model.addHighlight(
            chapterIdx: 0, paragraphAnchorId: nil, selectedText: "Text",
            selectionRange: nil
        ))
        model.updateNote(on: mark, note: "early")
        try await waitUntilIdentified(model)
        XCTAssertEqual(model.annotations.map(\.note), ["early"])
        XCTAssertFalse(model.marksNotSaved)

        let again = ReaderViewModel(epubURL: url)
        try await waitUntilIdentified(again)
        XCTAssertEqual(again.annotations.map(\.id), [mark.id])
        XCTAssertEqual(again.annotations.map(\.note), ["early"])
    }
}
