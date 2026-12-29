import XCTest
import EPUB
import Pipeline
@testable import Humanist

final class EPUBImporterMetadataTests: XCTestCase {

    func test_onlyBlankDetailsAreFilled() {
        let own = OPFReader.Metadata(
            title: "Walden", author: " ", language: "en",
            publisher: "Ticknor and Fields", source: "file:///walden.pdf", bookID: "urn:x"
        )
        let filled = EPUBImporter.filling(own, with: .init(
            title: "WALDEN; or, Life", author: "Henry D. Thoreau", year: "1854",
            publisher: "Boston"
        ))
        XCTAssertEqual(filled, OPFReader.Metadata(
            title: "Walden", author: "Henry D. Thoreau", language: "en",
            year: "1854", publisher: "Ticknor and Fields",
            source: "file:///walden.pdf", bookID: "urn:x"
        ))
    }

    func test_nothingFound_leavesTheDetailsAlone() {
        let own = OPFReader.Metadata(title: "Walden", author: "")
        XCTAssertEqual(EPUBImporter.filling(own, with: .init()), own)
    }
}
