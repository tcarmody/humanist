import CoreGraphics
import XCTest
@testable import Layout

/// Pictures are the large marks on a page that aren't lines of text.
final class ScanPictureDetectorTests: XCTestCase {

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

    func test_looseMarksOfADrawingAreOnePicture() {
        let marks = stride(from: 0.2, to: 0.8, by: 0.06).flatMap { x in
            stride(from: 0.5, to: 0.86, by: 0.06).map { y in
                CGRect(x: x, y: y, width: 0.045, height: 0.045)
            }
        }
        assertFinds([CGRect(x: 0.2, y: 0.5, width: 0.585, height: 0.345)],
                    ink: marks + prose, text: prose)
    }

    func test_drawingsWithOnlyLabelsBetweenThemAreOnePicture() {
        let left = CGRect(x: 0.2, y: 0.5, width: 0.2, height: 0.3)
        let right = CGRect(x: 0.5, y: 0.5, width: 0.2, height: 0.3)
        let label = CGRect(x: 0.44, y: 0.6, width: 0.02, height: 0.02)
        assertFinds([left.union(right)], ink: [left, right, label] + prose,
                    text: prose + [label])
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

    func test_columnRuleIsNotPartOfThePictureBesideIt() {
        let rule = CGRect(x: 0.798, y: 0.02, width: 0.003, height: 0.96)
        assertFinds([photo], ink: [photo, rule] + prose, text: prose)
    }

    func test_unreadTableIsNotAPicture() {
        // Rules broken into strokes too short to be taken for rules.
        let grid = (0..<5).flatMap { row in
            (0..<8).flatMap { column -> [CGRect] in
                let x = 0.1 + CGFloat(column) * 0.09, y = 0.5 + CGFloat(row) * 0.08
                return [
                    CGRect(x: x, y: y, width: 0.07, height: 0.002),
                    CGRect(x: x + 0.03, y: y - 0.03, width: 0.002, height: 0.06),
                    CGRect(x: x + 0.045, y: y + 0.03, width: 0.03, height: 0.01),
                ]
            }
        }
        XCTAssertEqual(find(ink: prose + grid, text: prose), [])
    }

    func test_looseBoxOfSidewaysTypeHidesNothing() {
        let sideways = CGRect(x: 0.15, y: 0.48, width: 0.3, height: 0.44)
        assertFinds([photo], ink: [photo] + prose, text: prose + [sideways])
    }

    func test_frameAroundAPaleSkyBelongsToThePicture() {
        let ground = CGRect(x: 0.2, y: 0.5, width: 0.6, height: 0.28)
        let frame = [
            CGRect(x: 0.2, y: 0.5, width: 0.003, height: 0.4),
            CGRect(x: 0.797, y: 0.5, width: 0.003, height: 0.4),
            CGRect(x: 0.2, y: 0.897, width: 0.6, height: 0.003),
        ]
        assertFinds([photo], ink: [ground] + frame + prose, text: prose)
    }

    func test_paleGroundBelongsToThePicture() {
        let portrait = photo.insetBy(dx: 0.08, dy: 0.08)
        let page = page(ink: [portrait] + prose, side: 1000, pale: photo)
        assertFinds([photo], in: page, text: prose)
    }

    private func assertFinds(
        _ expected: [CGRect], ink: [CGRect], text: [CGRect],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        assertFinds(expected, in: page(ink: ink, side: 1000), text: text,
                    file: file, line: line)
    }

    private func assertFinds(
        _ expected: [CGRect], in page: ScanPictureDetector.GrayPage, text: [CGRect],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let found = InkPictureFinder(page: page, text: text).pictures()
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

    /// A square page with dark boxes, and one a little darker than paper.
    private func page(
        ink: [CGRect], side: Int, pale: CGRect? = nil
    ) -> ScanPictureDetector.GrayPage {
        var pixels = [UInt8](repeating: 225, count: side * side)
        func fill(_ box: CGRect, with tone: UInt8) {
            func pixel(_ value: CGFloat) -> Int {
                min(side, max(0, Int((value * CGFloat(side)).rounded())))
            }
            for y in pixel(1 - box.maxY)..<pixel(1 - box.minY) {
                for x in pixel(box.minX)..<pixel(box.maxX) {
                    pixels[y * side + x] = tone
                }
            }
        }
        if let pale { fill(pale, with: 210) }
        for box in ink { fill(box, with: 30) }
        return .init(width: side, height: side, pixels: pixels)
    }
}
