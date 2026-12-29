import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Document

/// Crops the pictures out of a rendered page and encodes them as PNG for
/// the EPUB.
public struct FigureExtractor: Sendable {
    public init() {}

    /// One extracted picture. The caller assigns final asset ids.
    public struct ExtractedFigure: Sendable, Codable {
        public let pageIndex: Int
        public let data: Data
        public let mediaType: String
        public let intrinsicSize: CGSize
        /// Where the picture is on the page, in [0,1] from the bottom left.
        public let regionBox: CGRect
    }

    /// The part of `pageImage` inside each of `boxes`, in the same order.
    /// A box that can't be cropped is left out.
    public func extract(
        pageIndex: Int, boxes: [CGRect], pageImage: CGImage
    ) -> [ExtractedFigure] {
        boxes.compactMap { box in
            guard let cropped = Self.cropImage(pageImage, to: box),
                  let png = Self.encodePNG(cropped) else { return nil }
            return ExtractedFigure(
                pageIndex: pageIndex,
                data: png,
                mediaType: "image/png",
                intrinsicSize: CGSize(width: cropped.width, height: cropped.height),
                regionBox: box
            )
        }
    }

    /// Border kept around a crop, as a fraction of the page.
    static let cropMargin: CGFloat = 0.02

    /// Crop `image` to the region's normalized bbox, with `cropMargin`
    /// on each side. Returns the cropped CGImage or nil if the result
    /// would be degenerate.
    static func cropImage(_ image: CGImage, to normalizedRegionBox: CGRect) -> CGImage? {
        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        guard imgW > 0, imgH > 0 else { return nil }

        let inflated = normalizedRegionBox.insetBy(dx: -cropMargin, dy: -cropMargin)
        // Clamp to [0,1].
        let nx = max(0, min(1, inflated.minX))
        let ny = max(0, min(1, inflated.minY))
        let nMaxX = max(0, min(1, inflated.maxX))
        let nMaxY = max(0, min(1, inflated.maxY))
        let nw = nMaxX - nx
        let nh = nMaxY - ny
        guard nw > 0.001, nh > 0.001 else { return nil }

        // Convert normalized bottom-left to pixel top-left.
        let pixelX = nx * imgW
        let pixelY = (1 - nMaxY) * imgH
        let pixelW = nw * imgW
        let pixelH = nh * imgH
        let cropRect = CGRect(x: pixelX, y: pixelY, width: pixelW, height: pixelH).integral
        return image.cropping(to: cropRect)
    }

    /// PNG-encode a CGImage to in-memory Data. Returns nil on
    /// `CGImageDestination` failure (rare; would indicate a corrupt
    /// crop).
    static func encodePNG(_ image: CGImage) -> Data? {
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            buffer as CFMutableData,
            UTType.png.identifier as CFString,
            1, nil
        ) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return buffer as Data
    }
}
