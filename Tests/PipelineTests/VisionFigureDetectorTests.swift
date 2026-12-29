import CoreGraphics
import XCTest
@testable import Layout

/// A salient region counts as a picture only when its ink is not text.
final class VisionFigureDetectorTests: XCTestCase {

    private let region = CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
    private let lines = (0..<6).map {
        CGRect(x: 0.1, y: 0.22 + CGFloat($0) * 0.1, width: 0.8, height: 0.04)
    }

    func test_cropOfTextIsNotAPicture() {
        XCTAssertFalse(holdsPicture(ink: lines, text: lines))
    }

    func test_blankPaperIsNotAPicture() {
        XCTAssertFalse(holdsPicture(ink: [], text: []))
    }

    func test_drawingWithALabelIsAPicture() {
        let drawing = CGRect(x: 0.25, y: 0.35, width: 0.5, height: 0.4)
        XCTAssertTrue(holdsPicture(ink: [drawing, lines[0]], text: [lines[0]]))
    }

    func test_inkIsJudgedAgainstYellowedPaper() {
        XCTAssertFalse(holdsPicture(ink: lines, text: lines, paper: 190))
        XCTAssertFalse(holdsPicture(ink: [], text: [], paper: 190))
    }

    private func holdsPicture(
        ink: [CGRect], text: [CGRect], paper: UInt8 = 250
    ) -> Bool {
        let side = 200
        var pixels = [UInt8](repeating: paper, count: side * side)
        for y in 0..<side {
            for x in 0..<side {
                let point = CGPoint(
                    x: (CGFloat(x) + 0.5) / CGFloat(side),
                    y: 1 - (CGFloat(y) + 0.5) / CGFloat(side)
                )
                if ink.contains(where: { $0.contains(point) }) {
                    pixels[y * side + x] = 30
                }
            }
        }
        return VisionFigureDetector.holdsPicture(
            region, page: .init(width: side, height: side, pixels: pixels),
            text: text
        )
    }
}
