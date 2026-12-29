import Foundation
import CoreGraphics
import OCR

/// Finds pictures on scanned pages. Used when the PDF doesn't place any
/// pictures itself.
public struct ScanPictureDetector: Sendable {

    public init() {}

    /// Largest share of the page's text that may lie inside a picture.
    /// Labels are a small part of it; an area with more is a text block.
    static let maxFractionOfPageTextInside: CGFloat = 0.3

    /// Picture boxes on `pageImage`, normalized to [0,1] from the bottom
    /// left. `textObservations` are the lines recognized on the page.
    public func detect(
        pageImage: CGImage, textObservations: [OCR.TextObservation]
    ) async -> [CGRect] {
        guard let page = GrayPage(pageImage) else { return [] }
        return InkPictureFinder(
            page: page, text: textObservations.map(\.box)
        ).pictures()
    }

    // MARK: - Telling a picture from a piece of text

    /// Side of the longest edge, in pixels, that pages are measured at.
    static let measuringSize = 1000
    /// A mark is ink when it is darker than this share of the paper.
    static let inkLevel = 0.7
    /// Least part of a picture's area that must be ink outside the text.
    static let minPictureInk = 0.02
    /// Least share of a region's ink that must lie outside the text.
    static let minPictureShareOfInk = 0.5

    /// True when `box` holds a drawing or photo: enough of its ink lies
    /// outside the lines of text.
    static func holdsPicture(
        _ box: CGRect, page: GrayPage, text: [CGRect]
    ) -> Bool {
        let columns = page.columns(box), rows = page.rows(box)
        guard !columns.isEmpty, !rows.isEmpty else { return false }
        let lines = text.map(roomy).filter { $0.intersects(box) }
            .map { (columns: page.columns($0), rows: page.rows($0)) }
        var ink = 0, pictureInk = 0
        for y in rows {
            let here = lines.filter { $0.rows.contains(y) }
            for x in columns where page.isInk(x: x, y: y) {
                ink += 1
                if !here.contains(where: { $0.columns.contains(x) }) {
                    pictureInk += 1
                }
            }
        }
        let area = Double(columns.count * rows.count)
        return Double(pictureInk) >= area * minPictureInk
            && Double(pictureInk) >= Double(ink) * minPictureShareOfInk
    }

    /// A line's box with room for a tilted line, because recognized boxes
    /// hug the letters.
    static func roomy(_ line: CGRect) -> CGRect {
        line.insetBy(dx: -0.01, dy: -max(0.003, line.height * 0.25))
    }

    /// A small gray copy of a page, top row first.
    struct GrayPage {
        let width: Int
        let height: Int
        let pixels: [UInt8]
        private let inkLimit: UInt8

        init(width: Int, height: Int, pixels: [UInt8]) {
            self.width = width
            self.height = height
            self.pixels = pixels
            // The paper is the brightness most of the lighter half shares.
            var counts = [Int](repeating: 0, count: 256)
            for pixel in pixels { counts[Int(pixel)] += 1 }
            let paper = (128...255).max { counts[$0] < counts[$1] } ?? 255
            inkLimit = UInt8(Double(paper) * ScanPictureDetector.inkLevel)
        }

        init?(_ image: CGImage) {
            let scale = min(1, CGFloat(ScanPictureDetector.measuringSize)
                / CGFloat(max(image.width, image.height, 1)))
            let width = max(1, Int(CGFloat(image.width) * scale))
            let height = max(1, Int(CGFloat(image.height) * scale))
            var pixels = [UInt8](repeating: 255, count: width * height)
            let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                ) else { return false }
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(
                    x: 0, y: 0, width: width, height: height
                ))
                return true
            }
            guard drawn else { return nil }
            self.init(width: width, height: height, pixels: pixels)
        }

        func isInk(x: Int, y: Int) -> Bool { pixels[y * width + x] < inkLimit }

        /// Pixel columns and rows of a box in Vision's coordinates.
        func columns(_ box: CGRect) -> Range<Int> {
            Self.span(box.minX, box.maxX, of: width)
        }
        func rows(_ box: CGRect) -> Range<Int> {
            Self.span(1 - box.maxY, 1 - box.minY, of: height)
        }
        private static func span(
            _ from: CGFloat, _ to: CGFloat, of count: Int
        ) -> Range<Int> {
            let low = Int((max(0, min(1, from)) * CGFloat(count)).rounded(.down))
            let high = Int((max(0, min(1, to)) * CGFloat(count)).rounded(.up))
            return low..<max(low, high)
        }
    }
}
