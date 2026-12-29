import XCTest
import Document
import Layout
import OCR
import PDFIngest
@testable import Pipeline

/// Pictures on pages that have no layout regions, which is every page
/// when the older Surya isn't installed.
final class FiguresWithoutLayoutTests: XCTestCase {

    func test_pictureGoesBetweenTheParagraphsAroundIt() {
        let out = reflow(figures: [figure(y: 0.4)])
        XCTAssertEqual(summary(out.blocks), [
            "The harbour as it stood.", "fig-00000: figure", "Boats came in at noon.",
        ])
        XCTAssertEqual(out.figureAssets.map(\.id), ["fig-00000"])
    }

    func test_descriptionReachesTheBook() {
        let key = CaptionAssociator.PageRegionKey(pageIndex: 0, regionIndex: 0)
        let out = reflow(figures: [figure(y: 0.4)], diagrams: [
            key: DiagramExtractionResult(altText: "A harbour wall"),
        ])
        XCTAssertTrue(summary(out.blocks).contains("fig-00000: A harbour wall"))
        XCTAssertEqual(out.figureMetadata["fig-00000"]?.altText, "A harbour wall")
    }

    func test_pictureOfATableIsLeftOut() {
        let table = PageTable(
            box: CGRect(x: 0.1, y: 0.38, width: 0.8, height: 0.24),
            rows: [[TableCell(runs: [InlineRun("1")]), TableCell(runs: [InlineRun("2")])]]
        )
        let out = reflow(figures: [figure(y: 0.4)], tables: [table])
        XCTAssertEqual(summary(out.blocks), [
            "The harbour as it stood.", "table", "Boats came in at noon.",
        ])
    }

    // MARK: - Pictures placed by the PDF

    func test_placedPictureIsFoundOnAPageWithTrustedText() throws {
        let pdf = try load([CGRect(x: 100, y: 300, width: 200, height: 200)])
        let figures = try PDFToEPUBPipeline(suryaConnection: nil)
            .trustedPageFigures(pdf: pdf, pageIndex: 0, options: .init(dpi: 72))
        XCTAssertEqual(figures.count, 1)
        XCTAssertEqual(figures[0].regionBox.midY, 400.0 / 792, accuracy: 0.01)
    }

    func test_scanStoredInStripsIsNotAPageOfPictures() throws {
        let strips = (0..<6).map {
            CGRect(x: 0, y: CGFloat($0) * 132, width: 612, height: 132)
        }
        XCTAssertTrue(
            PDFToEPUBPipeline(suryaConnection: nil)
                .placedPictures(in: try load(strips), pageIndex: 0).isEmpty
        )
    }

    // MARK: - Helpers

    private func reflow(
        figures: [FigureExtractor.ExtractedFigure],
        diagrams: [CaptionAssociator.PageRegionKey: DiagramExtractionResult] = [:],
        tables: [PageTable] = []
    ) -> PDFToEPUBPipeline.ReflowOutput {
        PDFToEPUBPipeline.reflow(
            pageResults: [PageObservations(
                pageIndex: 0, pageBounds: CGSize(width: 612, height: 792),
                observations: [
                    line("The harbour as it stood.", y: 0.8),
                    line("Boats came in at noon.", y: 0.25),
                ],
                tables: tables
            )],
            figureExtractions: [0: figures], diagramExtractions: diagrams
        )
    }

    private func line(_ text: String, y: CGFloat) -> TextObservation {
        TextObservation(
            text: text, confidence: 0.95,
            box: CGRect(x: 0.1, y: y, width: 0.8, height: 0.02)
        )
    }

    private func figure(y: CGFloat) -> FigureExtractor.ExtractedFigure {
        .init(
            pageIndex: 0, regionIndex: 0, data: Data([1]), mediaType: "image/png",
            intrinsicSize: CGSize(width: 10, height: 10),
            regionBox: CGRect(x: 0.2, y: y, width: 0.6, height: 0.2),
            regionKind: .picture
        )
    }

    private func summary(_ blocks: [Block]) -> [String] {
        blocks.map { block in
            switch block {
            case .paragraph(let runs): return runs.map(\.text).joined()
            case .figure(let id, let alt, _): return "\(id): \(alt)"
            case .table: return "table"
            default: return "other"
            }
        }
    }

    /// A page with one picture in each box.
    private func load(_ boxes: [CGRect]) throws -> LoadedPDF {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("placed-pictures-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &page, nil))
        let bitmap = try XCTUnwrap(CGContext(
            data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let image = try XCTUnwrap(bitmap.makeImage())
        context.beginPDFPage(nil)
        for box in boxes { context.draw(image, in: box) }
        context.endPDFPage()
        context.closePDF()
        return try PDFLoader().load(url)
    }
}
