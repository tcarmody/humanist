import XCTest
import AI
import Document
import EPUB
import LibraryIndexing
@testable import Humanist

/// Indexing the library leaves out paragraphs that library chat ranks last;
/// a book's own chat adds them.
final class ScrapEmbeddingTests: XCTestCase {

    private struct OnesBackend: EmbeddingBackend {
        var identifier: String { "ones.test" }
        var dimension: Int { 3 }
        func embed(_ texts: [String]) async throws -> [[Float]] {
            texts.map { [Float($0.count), 1, 1] }
        }
    }

    private let long = "A paragraph that says something about its subject, at a length that is worth finding."
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scrap-embedding-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func book(_ paragraphs: [String]) throws -> URL {
        let url = tempDir.appendingPathComponent("\(UUID().uuidString).epub")
        try EPUBBuilder().write(
            book: Book(title: "Test", author: "Author", language: .en, chapters: [
                Chapter(title: "One", blocks: paragraphs.map { .paragraph(runs: [InlineRun($0)]) })
            ]),
            to: url
        )
        return url
    }

    private func index(_ url: URL, id: UUID, force: Bool = false) async throws -> EmbeddingsSidecar {
        let store = EmbeddingsSidecarStore(baseDirectory: tempDir.appendingPathComponent("store"))
        _ = try await BookSidecarBuilder.buildIfNeeded(
            epubURL: url, libraryID: id, backend: OnesBackend(), store: store, forceRebuild: force
        )
        return try XCTUnwrap(store.read(for: url, libraryID: id))
    }

    func test_indexing_leaves_scraps_out_and_keeps_positions() async throws {
        let url = try book(["Index line, 12", long, "Another, 40", long + " Again."])
        let sidecar = try await index(url, id: UUID())
        let all = ParagraphExtractor.extract(from: try EPUBBook.open(epubURL: url))

        XCTAssertEqual(sidecar.paragraphs.map(\.text), [long, long + " Again."])
        for entry in sidecar.paragraphs {
            XCTAssertEqual(entry.vector.first, Float(entry.text?.count ?? 0))
            XCTAssertTrue(all.contains {
                $0.chapterIdx == entry.chapterIdx && $0.paragraphIdx == entry.paragraphIdx
                    && $0.text == entry.text
            })
        }
    }

    func test_book_of_short_paragraphs_keeps_them() async throws {
        let sidecar = try await index(try book(["First line", "Second line"]), id: UUID())
        let texts = sidecar.paragraphs.compactMap(\.text)
        XCTAssertTrue(texts.contains("First line") && texts.contains("Second line"))
    }

    func test_opening_the_book_adds_its_scraps() async throws {
        let url = try book(["Index line, 12", long])
        var sidecar = try await index(url, id: UUID())
        XCTAssertEqual(sidecar.paragraphs.count, 1)

        let opened = try await BookEmbeddingIndex.build(
            for: try EPUBBook.open(epubURL: url), backend: OnesBackend(), cache: &sidecar
        )
        XCTAssertTrue(opened.paragraphs.contains { $0.text == "Index line, 12" })
        XCTAssertEqual(sidecar.paragraphs.count, opened.paragraphs.count)
    }
}
