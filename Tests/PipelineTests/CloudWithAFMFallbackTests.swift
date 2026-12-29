import XCTest
@testable import Pipeline

/// Apple's model fills in the book details when the cloud can't.
final class CloudWithAFMFallbackTests: XCTestCase {

    actor MockMetadataExtractor: BookMetadataExtractor {
        private let stubbed: ClaudeMetadataExtractor.Result?
        private(set) var callCount = 0
        init(_ stubbed: ClaudeMetadataExtractor.Result?) {
            self.stubbed = stubbed
        }
        func extract(
            frontMatterText: String
        ) async -> ClaudeMetadataExtractor.Result? {
            callCount += 1
            return stubbed
        }
        func calls() -> Int { callCount }
    }

    func test_metadata_primary_nil_falls_back_to_AFM() async {
        let primary = MockMetadataExtractor(nil)
        let fallback = MockMetadataExtractor(.init(
            title: "AFM Title", author: nil, year: nil,
            publisher: nil, isbn: nil
        ))
        let wrapped = FallbackBookMetadataExtractor(
            primary: primary, fallback: fallback
        )
        let result = await wrapped.extract(frontMatterText: "x")
        XCTAssertEqual(result?.title, "AFM Title")
        let f = await fallback.calls()
        XCTAssertEqual(f, 1)
    }
}
