import Foundation
import CoreGraphics
import PDFKit

/// Maps between a PDF page's stored coordinates and the way the page
/// is displayed.
///
/// A PDF page can carry a `/Rotate` value: the content is stored
/// sideways and viewers turn it upright. PDFKit's `bounds(for:)`,
/// text-selection rects and content-stream coordinates are all in the
/// stored (unrotated) space, while OCR needs an upright image. Every
/// normalized box in the pipeline is relative to the *displayed* page,
/// so anything read in stored space goes through here first.
public struct PDFPageGeometry: Sendable, Equatable {
    /// Media box in stored page coordinates.
    public let mediaBox: CGRect
    /// Clockwise display rotation: 0, 90, 180 or 270.
    public let rotation: Int

    public init(mediaBox: CGRect, rotation: Int) {
        self.mediaBox = mediaBox
        // /Rotate may be negative or above 360 in malformed files.
        let wrapped = ((rotation % 360) + 360) % 360
        self.rotation = wrapped % 90 == 0 ? wrapped : 0
    }

    public init(page: PDFPage) {
        self.init(mediaBox: page.bounds(for: .mediaBox), rotation: page.rotation)
    }

    public init(page: CGPDFPage) {
        self.init(
            mediaBox: page.getBoxRect(.mediaBox),
            rotation: Int(page.rotationAngle)
        )
    }

    /// Page size as a viewer shows it.
    public var displaySize: CGSize {
        rotation == 90 || rotation == 270
            ? CGSize(width: mediaBox.height, height: mediaBox.width)
            : mediaBox.size
    }

    /// Stored page coordinates → displayed page coordinates (origin
    /// bottom-left at 0,0; extent `displaySize`).
    public var toDisplay: CGAffineTransform {
        let w = mediaBox.width
        let h = mediaBox.height
        let turn: CGAffineTransform
        switch rotation {
        case 90:  turn = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        case 180: turn = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 270: turn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        default:  turn = .identity
        }
        return CGAffineTransform(
            translationX: -mediaBox.minX, y: -mediaBox.minY
        ).concatenating(turn)
    }

    /// Draw `page` upright into `ctx`, whose coordinates are display
    /// coordinates (see `toDisplay`).
    public func drawUpright(_ page: PDFPage, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.concatenate(toDisplay)
        guard rotation != 0, let flat = page.copy() as? PDFPage else {
            page.draw(with: .mediaBox, to: ctx)
            return
        }
        // Clear the rotation on a copy so PDFKit draws in stored
        // coordinates and `toDisplay` is the only turn applied.
        flat.rotation = 0
        flat.draw(with: .mediaBox, to: ctx)
    }
}
