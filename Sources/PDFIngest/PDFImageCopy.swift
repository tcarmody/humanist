import Foundation
import CoreGraphics
import PDFKit

/// Writes some pages of a PDF to a new PDF that holds only pictures of
/// those pages.
///
/// Measuring OCR on a PDF with a text layer needs this: even with OCR
/// forced on, the pipeline fills lines the OCR missed from the text
/// layer, so an engine's mistakes would be hidden.
public enum PDFImageCopy {

    public static func write(
        pages: Range<Int>,
        of source: URL,
        to destination: URL,
        dpi: CGFloat = 400
    ) throws {
        let pdf = try PDFLoader().load(source)
        guard let context = CGContext(
            destination as CFURL, mediaBox: nil, nil
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let renderer = PDFRenderer(dpi: dpi)
        for index in pages {
            try autoreleasepool {
                let image = try renderer.renderPage(at: index, of: pdf)
                var box = CGRect(
                    x: 0, y: 0,
                    width: CGFloat(image.width) * 72 / dpi,
                    height: CGFloat(image.height) * 72 / dpi
                )
                context.beginPage(mediaBox: &box)
                context.draw(image, in: box)
                context.endPage()
            }
        }
        context.closePDF()
    }
}
