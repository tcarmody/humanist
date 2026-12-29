import Foundation
import CoreGraphics
import Vision
import OCR

/// Apple Vision-backed figure detector. Stand-in for Surya's
/// `.picture` region detection when (a) Surya isn't installed and
/// (b) the PDF doesn't carry image XObjects we can extract directly.
/// Uses `VNGenerateObjectnessBasedSaliencyImageRequest`, which returns
/// the bounding boxes of the most object-like regions on a page — a
/// reasonable proxy for "this looks like a figure, not body text" on
/// scanned material.
///
/// Quality bounds: Vision's saliency model wasn't trained on document
/// layouts, so it will:
///   * Miss small figures (decorative spot illustrations) below the
///     saliency threshold.
///   * Trip on drop caps, large page-numbering ornaments, fancy
///     chapter-heading typography.
///   * Provide no `.formula` / `.table` distinction — every
///     detection is treated as a `.picture` region.
///
/// Despite the gaps, "some figures" is better than "no figures" on
/// scanned books with substantial illustrations when Surya isn't
/// available. The pipeline only consults this detector after both
/// the PDF-XObject path and Surya have come back empty.
public struct VisionFigureDetector: Sendable {

    public init() {}

    /// Minimum bbox area (as a fraction of page area) to count as a
    /// figure. Filters drop caps and decorative ornaments at the
    /// expense of small inline illustrations.
    public static let minPageCoverage: CGFloat = 0.02

    /// Maximum fraction of the page's *total text* allowed inside
    /// a candidate figure bbox before we reject it as a false
    /// positive. The saliency model frequently fires on body-text
    /// blocks, and "fraction of bbox covered by text" reads low for
    /// sparse text even when the region IS text. Symmetric check —
    /// "fraction of all page text inside this region" — is more
    /// robust: a real figure with a few text labels still passes
    /// (labels are a small fraction of the page's text), but a
    /// salient region that swallows most of the page's text gets
    /// rejected.
    public static let maxFractionOfPageTextInside: CGFloat = 0.3
    /// Hard cap on number of text observations a candidate figure
    /// bbox may contain. Belt-and-suspenders against the
    /// `maxFractionOfPageTextInside` floor — short pages (very few
    /// observations) can still produce salient regions that pass
    /// the fraction check while clearly containing prose. A figure
    /// with > this many labels is almost certainly text being
    /// misread as a figure.
    public static let maxTextObservationsInside: Int = 8

    /// Run Vision saliency on `pageImage`, filter against
    /// `textObservations`, and return picture-region bboxes in
    /// Vision-normalized coordinates (origin bottom-left, [0,1]).
    /// `kind` is always `.picture` — Vision can't distinguish
    /// pictures from formulas or tables.
    public func detect(
        pageImage: CGImage,
        textObservations: [OCR.TextObservation]
    ) async -> [LayoutRegion] {
        // Vision request + handler aren't Sendable, so we hop to a
        // background queue via a checked continuation rather than
        // `Task.detached`. The request body stays self-contained
        // (no captured non-Sendable state crosses an actor boundary).
        let salientObjects: [VNRectangleObservation] = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNGenerateObjectnessBasedSaliencyImageRequest()
                let handler = VNImageRequestHandler(cgImage: pageImage, options: [:])
                do {
                    try handler.perform([request])
                } catch {
                    cont.resume(returning: [])
                    return
                }
                let objects = request.results?.first?.salientObjects ?? []
                cont.resume(returning: objects)
            }
        }
        guard !salientObjects.isEmpty,
              let page = GrayPage(pageImage) else { return [] }
        let textBoxes = textObservations.map(\.box)

        // Precompute total text area for the "fraction of page text
        // inside this bbox" gate. Zero when the page has no text
        // observations at all (page-OCR mode before saliency runs);
        // the gate then collapses to size + saliency confidence.
        let totalTextArea: CGFloat = textObservations.reduce(0) { sum, obs in
            sum + (obs.box.width * obs.box.height)
        }

        var regions: [LayoutRegion] = []
        // Vision returns boundingBox in normalized image coordinates
        // (origin bottom-left, [0,1]) — same convention the rest of
        // the pipeline uses. No translation needed.
        for (idx, salient) in salientObjects.enumerated() {
            let box = salient.boundingBox
            let coverage = box.width * box.height
            guard coverage >= Self.minPageCoverage else { continue }

            // Reject salient regions that swallow most of the page's
            // text. A genuine figure may have a few label observations
            // inside it; one that contains > 30% of the page's text
            // is body text being misclassified.
            if totalTextArea > 0 {
                let textInside = textObservations.reduce(0.0) { sum, obs in
                    let inter = obs.box.intersection(box)
                    return inter.isNull
                        ? sum
                        : sum + (inter.width * inter.height)
                }
                let fractionOfPageText = textInside / totalTextArea
                guard fractionOfPageText <= Self.maxFractionOfPageTextInside
                else { continue }
            }

            // Hard cap on text-observation count inside the region.
            // Belt-and-suspenders for short pages where the fraction
            // gate above doesn't bite (few small observations whose
            // total area is dwarfed by the bbox).
            let observationsInside = textObservations.filter { obs in
                box.contains(CGPoint(x: obs.box.midX, y: obs.box.midY))
            }.count
            guard observationsInside <= Self.maxTextObservationsInside
            else { continue }

            guard Self.holdsPicture(box, page: page, text: textBoxes)
            else { continue }

            regions.append(LayoutRegion(
                kind: .picture,
                box: box,
                readingOrder: idx,
                confidence: Double(salient.confidence)
            ))
        }
        return regions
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
    /// outside the lines of text. The salient region is often a crop of
    /// ordinary text, cut mid-word, which few line midpoints fall into.
    static func holdsPicture(
        _ box: CGRect, page: GrayPage, text: [CGRect]
    ) -> Bool {
        let columns = page.columns(box), rows = page.rows(box)
        guard !columns.isEmpty, !rows.isEmpty else { return false }
        // Recognized boxes hug the letters, so allow for a tilted line.
        let lines = text.map { line in
            line.insetBy(dx: -0.01, dy: -max(0.003, line.height * 0.25))
        }.filter { $0.intersects(box) }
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
            inkLimit = UInt8(Double(paper) * VisionFigureDetector.inkLevel)
        }

        init?(_ image: CGImage) {
            let scale = min(1, CGFloat(VisionFigureDetector.measuringSize)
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
