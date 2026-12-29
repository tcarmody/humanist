import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import Pipeline

/// Crops the pictures on a page out of its image.
final class FigureExtractorTests: XCTestCase {

    /// Build a 800x600 white CGImage with a colored rectangle drawn
    /// in normalized region coordinates (y=0 bottom, y=1 top, mapped
    /// to top-left CGImage coords). Lets us verify the cropper
    /// returns the right region.
    private func makePageImage(
        width: Int = 800, height: Int = 600,
        regionsToFill: [(rect: CGRect, color: CGColor)] = []
    ) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.noneSkipLast.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: info
        )!
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for entry in regionsToFill {
            // Convert normalized bottom-left to pixel top-left for
            // CGContext (which is bottom-left, but our region coords
            // already are too — easy match).
            let pixelRect = CGRect(
                x: entry.rect.minX * CGFloat(width),
                y: entry.rect.minY * CGFloat(height),
                width: entry.rect.width * CGFloat(width),
                height: entry.rect.height * CGFloat(height)
            )
            ctx.setFillColor(entry.color)
            ctx.fill(pixelRect)
        }
        return ctx.makeImage()!
    }

    // MARK: - tests

    func test_eachBoxBecomesAPNG() {
        let pictureBox = CGRect(x: 0.20, y: 0.30, width: 0.60, height: 0.40)
        let other = CGRect(x: 0.1, y: 0.05, width: 0.8, height: 0.1)
        let red = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
        let pageImage = makePageImage(regionsToFill: [(pictureBox, red)])

        let figures = FigureExtractor().extract(
            pageIndex: 5, boxes: [pictureBox, other], pageImage: pageImage
        )
        XCTAssertEqual(figures.map(\.regionBox), [pictureBox, other])
        XCTAssertEqual(figures.map(\.pageIndex), [5, 5])
        let fig = figures[0]
        XCTAssertEqual(fig.mediaType, "image/png")
        XCTAssertGreaterThan(fig.data.count, 0)
        // PNG signature: 89 50 4E 47 0D 0A 1A 0A
        let expected: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        XCTAssertEqual(Array(fig.data.prefix(8)), expected,
                       "Output bytes should be a valid PNG file")
        XCTAssertGreaterThan(fig.intrinsicSize.width, 0)
        XCTAssertGreaterThan(fig.intrinsicSize.height, 0)
    }
}
