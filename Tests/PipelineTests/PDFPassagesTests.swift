import XCTest
@testable import PDFIngest

final class PDFPassagesTests: XCTestCase {

    private func texts(_ page: String) -> [String] {
        PDFPassages.split(page).map(\.text)
    }

    func test_shortSentenceEndEndsAPassage() {
        let page = """
            The whale swam north through the cold and
            silent water until dusk.
            The crew watched it from the rail and did
            not say a word.
            """
        XCTAssertEqual(texts(page), [
            "The whale swam north through the cold and silent water until dusk.",
            "The crew watched it from the rail and did not say a word.",
        ])
    }

    func test_blankLineEndsAPassageAndEmptyPageHasNone() {
        XCTAssertEqual(texts("Chapter One\n\nIt began"), ["Chapter One", "It began"])
        XCTAssertEqual(texts(" \n\n"), [])
    }

    func test_brokenWordsAreRejoined() {
        XCTAssertEqual(texts("a full under-\nstanding of it"), ["a full understanding of it"])
        XCTAssertEqual(texts("under\u{00AD}\nstanding"), ["understanding"])
        XCTAssertEqual(texts("Franco-\nPrussian"), ["Franco- Prussian"])
    }

    func test_rangesPointBackIntoThePage() {
        let page = "First one.\n\nSecond café one."
        let second = PDFPassages.split(page)[1]
        XCTAssertEqual((page as NSString).substring(with: second.range), "Second café one.")
    }

    func test_longRunsAreDivided() {
        let page = Array(repeating: "This line is a sentence of its own.", count: 100)
            .joined(separator: "\n")
        XCTAssertGreaterThan(texts(page).count, 2)
    }

    // MARK: - Finding

    private func found(_ query: String, in page: String, wholeWords: Bool = false) -> [String] {
        PDFPageText(page).ranges(of: query, wholeWords: wholeWords)
            .map { (page as NSString).substring(with: $0) }
    }

    func test_findIgnoresCapitalsAccentsAndTypography() {
        XCTAssertEqual(found("CAFE", in: "a café"), ["café"])
        XCTAssertEqual(found("μηνις", in: "ἄειδε μῆνιν, Μῆνις"), ["Μῆνις"])
        XCTAssertEqual(found("find", in: "to \u{FB01}nd"), ["\u{FB01}nd"])
        XCTAssertEqual(found("don't", in: "I don\u{2019}t"), ["don\u{2019}t"])
    }

    func test_findCrossesLineEnds() {
        XCTAssertEqual(found("white whale", in: "the white\nwhale"), ["white\nwhale"])
        XCTAssertEqual(found("understanding", in: "an under-\nstanding"), ["under-\nstanding"])
    }

    func test_findCountsFromTheRightPlaceAfterEmoji() {
        XCTAssertEqual(found("whale", in: "😀 whale, whale"), ["whale", "whale"])
    }

    func test_wholeWords() {
        XCTAssertEqual(found("art", in: "part art arts"), ["art", "art", "art"])
        XCTAssertEqual(found("art", in: "part art arts", wholeWords: true), ["art"])
    }

    func test_emptyQueryFindsNothing() {
        XCTAssertEqual(found("  ", in: "a b"), [])
        XCTAssertTrue(PDFPageText("").isEmpty)
    }

    func test_softwareTitlesAreIgnored() {
        XCTAssertEqual(PDFFile.title(embedded: "Moby-Dick", filename: "scan1"), "Moby-Dick")
        for junk in [nil, "", "123", "Microsoft Word - ch1.doc", "Untitled", "layout.indd"] {
            XCTAssertEqual(PDFFile.title(embedded: junk, filename: "scan1"), "scan1")
        }
    }
}
