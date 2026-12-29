import CoreGraphics
import XCTest
@testable import Layout

/// Pictures are the large inked areas that the lines of text don't explain.
final class ScanPictureDetectorTests: XCTestCase {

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

    // MARK: - Finding whole pictures

    private let prose = (0..<8).map {
        CGRect(x: 0.1, y: 0.05 + CGFloat($0) * 0.04, width: 0.8, height: 0.02)
    }
    private let photo = CGRect(x: 0.2, y: 0.5, width: 0.6, height: 0.4)

    func test_wholePictureIsFoundAboveTheText() {
        assertFinds([photo], ink: [photo] + prose, text: prose)
    }

    func test_plainTextHoldsNoPicture() {
        XCTAssertEqual(find(ink: prose, text: prose), [])
    }

    func test_loosePartsOfADrawingAreOnePicture() {
        let parts = stride(from: 0.2, to: 0.8, by: 0.05).flatMap { x in
            stride(from: 0.5, to: 0.9, by: 0.05).map { y in
                CGRect(x: x, y: y, width: 0.035, height: 0.035)
            }
        }
        assertFinds([CGRect(x: 0.2, y: 0.5, width: 0.585, height: 0.385)],
                    ink: parts + prose, text: prose)
    }

    func test_picturesWithACaptionBetweenThemStayApart() {
        let upper = CGRect(x: 0.2, y: 0.72, width: 0.6, height: 0.2)
        let lower = CGRect(x: 0.2, y: 0.45, width: 0.6, height: 0.2)
        let caption = CGRect(x: 0.3, y: 0.675, width: 0.4, height: 0.02)
        let text = prose + [caption]
        assertFinds([upper, lower], ink: [upper, lower] + text, text: text)
    }

    func test_labelIsKeptInsideThePicture() {
        let label = CGRect(x: 0.7, y: 0.6, width: 0.15, height: 0.02)
        let found = find(ink: [photo] + prose, text: prose + [label])
        XCTAssertEqual(found.count, 1)
        XCTAssertGreaterThanOrEqual(found.first?.maxX ?? 0, 0.84)
    }

    func test_linesTheRecognizerMissedAreNotAPicture() {
        let missed = (0..<8).map {
            CGRect(x: 0.1, y: 0.5 + CGFloat($0) * 0.04, width: 0.8, height: 0.02)
        }
        XCTAssertEqual(find(ink: prose + missed, text: prose), [])
    }

    func test_rulesAndEdgeShadowsAreNotPictures() {
        let frame = [
            CGRect(x: 0.1, y: 0.5, width: 0.8, height: 0.002),
            CGRect(x: 0.1, y: 0.9, width: 0.8, height: 0.002),
            CGRect(x: 0.5, y: 0.5, width: 0.002, height: 0.4),
        ]
        let shadow = CGRect(x: 0, y: 0, width: 0.04, height: 1)
        XCTAssertEqual(find(ink: prose + frame + [shadow], text: prose), [])
    }

    private func assertFinds(
        _ expected: [CGRect], ink: [CGRect], text: [CGRect],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let found = find(ink: ink, text: text)
        XCTAssertEqual(found.count, expected.count, file: file, line: line)
        for (a, b) in zip(found, expected) {
            for (x, y) in [(a.minX, b.minX), (a.minY, b.minY),
                           (a.maxX, b.maxX), (a.maxY, b.maxY)] {
                XCTAssertEqual(x, y, accuracy: 0.02, file: file, line: line)
            }
        }
    }

    private func find(ink: [CGRect], text: [CGRect]) -> [CGRect] {
        InkPictureFinder(page: page(ink: ink, side: 1000), text: text).pictures()
    }

    private func holdsPicture(
        ink: [CGRect], text: [CGRect], paper: UInt8 = 250
    ) -> Bool {
        ScanPictureDetector.holdsPicture(
            region, page: page(ink: ink, side: 200, paper: paper), text: text
        )
    }

    private func page(
        ink: [CGRect], side: Int, paper: UInt8 = 250
    ) -> ScanPictureDetector.GrayPage {
        var pixels = [UInt8](repeating: paper, count: side * side)
        for box in ink {
            func pixel(_ value: CGFloat) -> Int {
                min(side, max(0, Int((value * CGFloat(side)).rounded())))
            }
            for y in pixel(1 - box.maxY)..<pixel(1 - box.minY) {
                for x in pixel(box.minX)..<pixel(box.maxX) {
                    pixels[y * side + x] = 30
                }
            }
        }
        return .init(width: side, height: side, pixels: pixels)
    }
}
