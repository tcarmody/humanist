import XCTest
@testable import Writing

final class SpacesTests: XCTestCase {

    /// A space between an italic and a bold word stands alone in the file.
    private let blocks = [
        DraftBlock(.paragraph, [
            DraftSpan("One", .italic), DraftSpan(" "), DraftSpan("two", .bold),
            DraftSpan("  "), DraftSpan("three", link: "https://example.org"),
            .note([[DraftSpan("Ong", .italic), DraftSpan(" "), DraftSpan("1982", .bold)]]),
        ]),
    ]

    func test_spacesBetweenLooksAreStored() throws {
        let page = Data(DraftXHTML.page(blocks, title: "One").utf8)
        XCTAssertEqual(try DraftXHTML.blocks(in: DraftXHTML.document(page)), blocks)
    }

    func test_spacesBetweenLooksGoThroughWord() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).docx")
        defer { try? FileManager.default.removeItem(at: file) }
        try WordWriter.write(blocks, title: "", author: "", to: file)
        XCTAssertEqual(try WordReader.read(file).blocks.suffix(1), blocks[...])
    }
}
