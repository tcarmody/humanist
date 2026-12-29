import XCTest
@testable import OCR

/// Vision runs twice; the second, more permissive pass only adds lines
/// the first one missed.
final class VisionMergeTests: XCTestCase {
    private func line(_ text: String, x: CGFloat, width: CGFloat) -> TextObservation {
        TextObservation(
            text: text, confidence: 0.9,
            box: CGRect(x: x, y: 0.5, width: width, height: 0.02)
        )
    }

    func test_line_missed_in_one_column_is_kept() {
        let left = line("left column", x: 0.08, width: 0.38)
        let right = line("right column", x: 0.54, width: 0.38)
        XCTAssertEqual(
            VisionOCREngine.merge(primary: [left], secondary: [right]), [left, right]
        )
    }

    func test_second_reading_of_the_same_line_is_dropped() {
        let first = line("first reading", x: 0.08, width: 0.38)
        let again = line("second reading", x: 0.09, width: 0.36)
        let fragment = line("reading", x: 0.30, width: 0.10)
        XCTAssertEqual(
            VisionOCREngine.merge(primary: [first], secondary: [again, fragment]),
            [first]
        )
    }
}
