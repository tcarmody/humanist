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

    func test_ordinarySpacing_isNoHole() {
        let page = column(x: 0.08, from: 0.9, count: 10) + column(x: 0.08, from: 0.67, count: 10)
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
}
