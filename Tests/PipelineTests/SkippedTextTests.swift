import XCTest
@testable import OCR

/// Vision sometimes skips a block of small print inside a column.
final class SkippedTextTests: XCTestCase {
    private func line(
        _ text: String = "some words of the text", y: CGFloat, x: CGFloat = 0.08,
        width: CGFloat = 0.38, height: CGFloat = 0.015
    ) -> TextObservation {
        TextObservation(
            text: text, confidence: 0.9,
            box: CGRect(x: x, y: y, width: width, height: height)
        )
    }

    /// Lines 0.02 apart, top one first.
    private func column(x: CGFloat, from top: CGFloat, count: Int) -> [TextObservation] {
        (0..<count).map { line(y: top - CGFloat($0) * 0.02, x: x) }
    }

    func test_holeInOneColumn_isFoundBesideAFullOne() {
        let page = column(x: 0.08, from: 0.9, count: 10) + column(x: 0.08, from: 0.4, count: 10)
            + column(x: 0.54, from: 0.9, count: 35)
        let holes = SkippedText.holes(in: page)
        XCTAssertEqual(holes.count, 1)
        XCTAssertEqual(holes.first?.minY ?? 0, 0.415, accuracy: 0.001)
        XCTAssertEqual(holes.first?.maxY ?? 0, 0.72, accuracy: 0.001)
        XCTAssertEqual(holes.first?.maxX ?? 0, 0.46, accuracy: 0.001)
    }

    /// One line left empty, as above a heading.
    func test_ordinarySpacing_isNoHole() {
        let page = column(x: 0.08, from: 0.9, count: 10) + column(x: 0.08, from: 0.68, count: 10)
        XCTAssertEqual(SkippedText.holes(in: page), [])
    }

    func test_smallPrintThatFillsTheHole_isKept() {
        let page = column(x: 0.08, from: 0.9, count: 10) + column(x: 0.08, from: 0.6, count: 10)
        let hole = SkippedText.holes(in: page)[0]
        let small = (0..<6).map { line(y: 0.7 - CGFloat($0) * 0.013, height: 0.011) }
        XCTAssertEqual(SkippedText.passage(small, in: hole, among: page), small)
    }

    func test_labelsAndFigures_areNotAPassage() {
        let page = column(x: 0.08, from: 0.9, count: 10) + column(x: 0.08, from: 0.6, count: 10)
        let hole = SkippedText.holes(in: page)[0]
        let labels = [line("Fig. 1", y: 0.7, width: 0.05), line("a", y: 0.66, width: 0.02)]
        XCTAssertEqual(SkippedText.passage(labels, in: hole, among: page), [])
        let figures = (0..<6).map { line("1,204 38 77", y: 0.7 - CGFloat($0) * 0.013) }
        XCTAssertEqual(SkippedText.passage(figures, in: hole, among: page), [])
    }

    func test_threeLinesOfSmallPrint_areAHole() {
        let page = column(x: 0.08, from: 0.9, count: 10) + column(x: 0.08, from: 0.665, count: 10)
        XCTAssertEqual(SkippedText.holes(in: page).count, 1)
    }

    func test_lineOnTheEdgeOfTheHole_isKept_unlessCut() {
        let page = column(x: 0.08, from: 0.9, count: 10) + column(x: 0.08, from: 0.6, count: 10)
        let hole = SkippedText.holes(in: page)[0]
        let small = (0..<7).map { line(y: 0.698 - CGFloat($0) * 0.013, height: 0.011) }
        let last = line(y: hole.minY - 0.0065, height: 0.011)
        let cut = line(y: hole.minY - 0.004, height: 0.006)
        let others = Array(page.prefix(10))
        XCTAssertEqual(SkippedText.passage(small + [last], in: hole, among: others), small + [last])
        XCTAssertEqual(SkippedText.passage(small + [cut], in: hole, among: others), small)
    }

    func test_firstColumnOfATable_isNotAPassage() {
        let page = column(x: 0.08, from: 0.9, count: 10) + column(x: 0.08, from: 0.6, count: 10)
        let hole = CGRect(x: 0.08, y: 0.615, width: 0.1, height: 0.1)
        let names = (0..<7).map { line("Norway", y: 0.7 - CGFloat($0) * 0.012, width: 0.065, height: 0.01) }
        XCTAssertEqual(SkippedText.passage(names, in: hole, among: page), [])
    }

    func test_listOfBooks_isKept() {
        let page = column(x: 0.08, from: 0.9, count: 10) + column(x: 0.08, from: 0.6, count: 10)
        let hole = SkippedText.holes(in: page)[0]
        let books = (0..<6).map {
            line("Birdwood, Records of the Company 1599-1603 (1886), pp. 26, 123;", y: 0.7 - CGFloat($0) * 0.013, height: 0.011)
        }
        XCTAssertEqual(SkippedText.passage(books, in: hole, among: page), books)
    }

    func test_highLine_isReadAgain_butAPictureLabelIsNot() {
        let nonsense = line("The done ta Long chat nice", y: 0.7, height: 0.034)
        let label = line("A", y: 0.6, x: 0.6, width: 0.04, height: 0.04)
        let page = column(x: 0.08, from: 0.9, count: 9) + [nonsense, label]
        XCTAssertEqual(SkippedText.squeezed(in: page), [nonsense])
    }

    func test_headingReadAlone_isNotAPassage() {
        let heading = line("THE STORY OF THE SEA", y: 0.7, height: 0.034)
        let page = column(x: 0.08, from: 0.9, count: 9)
        let again = line("THE STORY OF THE SEA", y: 0.703, height: 0.024)
        XCTAssertEqual(SkippedText.passage([again], in: heading.box, among: page), [])
    }
}
