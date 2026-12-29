import XCTest
@testable import EPUB

final class PageTextTests: XCTestCase {

    private let chapter = """
        <html><body><span id="hu-page-4"></span>
        <p>First page.</p><p>Runs over the break.</p>
        <span id="hu-page-5"></span>
        <p>Second page.</p>
        <section epub:type="footnotes"><aside id="fn-p4-1"><p>On four.</p></aside>\
        <aside id="fn-p5-1"><p>On five.</p></aside></section></body></html>
        """

    private func text(_ range: NSRange) -> String {
        (chapter as NSString).substring(with: range)
    }

    func test_a_page_has_its_text_its_notes_and_the_paragraph_before() throws {
        let page = try XCTUnwrap(PageText(anchorId: "hu-page-5", pageIndex: 5, in: chapter))
        XCTAssertEqual(page.own.count, 2)
        XCTAssertTrue(text(page.own[0]).contains("Second page."))
        XCTAssertFalse(text(page.own[0]).contains("On four."))
        XCTAssertTrue(text(page.own[1]).contains("On five."))
        XCTAssertEqual(page.carriedOver.map(text), "<p>Runs over the break.</p>")
    }

    func test_the_first_page_has_nothing_before_it() throws {
        let page = try XCTUnwrap(PageText(anchorId: "hu-page-4", pageIndex: 4, in: chapter))
        XCTAssertNil(page.carriedOver)
        XCTAssertTrue(text(page.own[0]).contains("Runs over"))
    }

    func test_a_heading_ends_the_paragraph_before() throws {
        let chapter = """
            <body><span id="hu-page-1"></span><p>Done.</p><h2>Next</h2>\
            <span id="hu-page-2"></span><p>Text.</p></body>
            """
        XCTAssertNil(PageText(anchorId: "hu-page-2", pageIndex: 2, in: chapter)?.carriedOver)
    }

    func test_an_unknown_marker_gives_nothing() {
        XCTAssertNil(PageText(anchorId: "hu-page-9", pageIndex: 9, in: chapter))
    }

    func test_a_checked_page_counts_until_its_text_changes() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("proofread-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var pages = ProofreadPages()
        pages.markChecked("hu-page-5", in: chapter)
        try pages.write(workingDirectory: folder)
        let read = ProofreadPages.read(workingDirectory: folder)
        XCTAssertTrue(read.isChecked("hu-page-5", in: chapter))
        XCTAssertFalse(read.isChecked("hu-page-4", in: chapter))
        XCTAssertFalse(read.isChecked(
            "hu-page-5", in: chapter.replacingOccurrences(of: "Second", with: "Third")
        ))
    }
}
