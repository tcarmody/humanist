import XCTest
@testable import LibraryIndexing

final class BookFinderTests: XCTestCase {
    private func text(_ body: String) -> String {
        String(decoding: BookFinder.text(of: "<html><head><title>whale</title></head><body>\(body)</body></html>"), as: UTF16.self)
    }

    private func count(_ query: String, in body: String) -> Int {
        BookFinder(chapters: ["<body>\(body)</body>"]).counts(of: BookFinder.needle(query))[0]
    }

    func test_reads_what_the_page_shows() {
        XCTAssertEqual(
            text("<p title='a > b'>A <em>b</em>c&amp;d&#160;\n e<br/>f</p><!-- <p>no</p> --><script>no</script><ul><li>g</li></ul>"),
            "\na bc&d e f\ng\n"
        )
        XCTAssertEqual(text("<script src='x'/><p><![CDATA[1<2]]></p>"), "\n1<2\n")
    }

    func test_ignores_case_accents_quotes_and_soft_hyphens() {
        XCTAssertEqual(count("Whale", in: "<p>The WHALE, a wha\u{AD}le and w<i>ha</i>les.</p>"), 3)
        XCTAssertEqual(count("cafe", in: "<p>café caf&eacute; cafe\u{301}</p>"), 3)
        XCTAssertEqual(count("μηνιν", in: "<p>μῆνιν ἄειδε</p>"), 1)
        XCTAssertEqual(count("λογοσ", in: "<p>λόγος</p>"), 1)
        XCTAssertEqual(count("don't \"go\"", in: "<p>don’t “go”</p>"), 1)
    }

    func test_matches_stay_inside_a_block() {
        XCTAssertEqual(count("end start", in: "<p>end</p>\n<p>start</p>"), 0)
        XCTAssertEqual(count("end start", in: "<p>end\n   start</p>"), 1)
    }

    func test_counts_each_chapter() {
        let finder = BookFinder(chapters: ["<body>aaaa</body>", nil, "<body>b a</body>"])
        XCTAssertEqual(finder.counts(of: "aa"), [2, 0, 0])
        XCTAssertEqual(finder.counts(of: "a"), [4, 0, 1])
        XCTAssertEqual(finder.counts(of: BookFinder.needle("  ")), [0, 0, 0])
    }
}
