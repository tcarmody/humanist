import XCTest
import AppKit
import CoreText
import PDFKit
@testable import PDFIngest
@testable import Pipeline
import OCR

/// Pages stored sideways with a `/Rotate` value must reach OCR the way
/// a viewer shows them, with every box relative to that upright page.
///
/// Fixture: a 300×200 page with a black 40-pt square in its stored
/// bottom-left corner and "MARKER" next to it. Turning the page
/// clockwise carries that corner to the top-left (90°), top-right
/// (180°), then bottom-right (270°).
final class RotatedPageTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rotated-page-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempDir, withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    private struct Case {
        let rotation: Int
        let size: CGSize
        /// Whether the marked corner shows on the right / at the top.
        let right: Bool
        let top: Bool
    }

    private let cases = [
        Case(rotation: 0, size: CGSize(width: 300, height: 200), right: false, top: false),
        Case(rotation: 90, size: CGSize(width: 200, height: 300), right: false, top: true),
        Case(rotation: 180, size: CGSize(width: 300, height: 200), right: true, top: true),
        Case(rotation: 270, size: CGSize(width: 200, height: 300), right: true, top: false),
    ]

    func test_render_is_upright_and_uncropped() throws {
        for c in cases {
            let pdf = try PDFLoader().load(writeFixture(rotation: c.rotation))
            let image = try PDFRenderer(dpi: 72).renderPage(at: 0, of: pdf)
            XCTAssertEqual(image.width, Int(c.size.width), "rotation \(c.rotation)")
            XCTAssertEqual(image.height, Int(c.size.height), "rotation \(c.rotation)")

            let bitmap = NSBitmapImageRep(cgImage: image)
            for right in [false, true] {
                for top in [false, true] {
                    // NSBitmapImageRep counts rows from the top.
                    let x = right ? image.width - 20 : 20
                    let y = top ? 20 : image.height - 20
                    let color = try XCTUnwrap(
                        bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB)
                    )
                    let isDark = color.brightnessComponent < 0.5
                    XCTAssertEqual(
                        isDark, right == c.right && top == c.top,
                        "rotation \(c.rotation), right \(right), top \(top)"
                    )
                }
            }
        }
    }

    func test_embedded_text_box_follows_the_displayed_page() throws {
        for c in cases {
            let pdf = try PDFLoader().load(writeFixture(rotation: c.rotation))
            let lines = EmbeddedTextExtractor().extractLines(from: pdf, pageIndex: 0)
            let line = try XCTUnwrap(
                lines.first { $0.text.contains("MARKER") }, "rotation \(c.rotation)"
            )
            XCTAssertEqual(line.box.midX > 0.5, c.right, "rotation \(c.rotation): \(line.box)")
            XCTAssertEqual(line.box.midY > 0.5, c.top, "rotation \(c.rotation): \(line.box)")
        }
    }

    func test_searchable_copy_is_upright_with_text_where_ocr_saw_it() throws {
        for c in cases {
            let source = try writeFixture(rotation: c.rotation)
            let output = tempDir.appendingPathComponent("out-\(c.rotation).pdf")
            // A line OCR found in the top-right quarter of the upright page.
            let box = CGRect(x: 0.55, y: 0.8, width: 0.4, height: 0.06)
            try SearchablePDFWriter().write(
                sourcePDFURL: source,
                pages: [.init(pageIndex: 0, observations: [
                    TextObservation(text: "OVERLAY", confidence: 1, box: box)
                ])],
                to: output
            )
            let doc = try XCTUnwrap(PDFDocument(url: output))
            let page = try XCTUnwrap(doc.page(at: 0))
            XCTAssertEqual(PDFPageGeometry(page: page).displaySize, c.size)
            let hit = try XCTUnwrap(
                doc.findString("OVERLAY", withOptions: []).first, "rotation \(c.rotation)"
            )
            let found = hit.bounds(for: page)
            XCTAssertGreaterThan(found.midX, c.size.width / 2, "rotation \(c.rotation)")
            XCTAssertGreaterThan(found.midY, c.size.height / 2, "rotation \(c.rotation)")
        }
    }

    func test_geometry_handles_offset_boxes_and_odd_rotations() {
        let box = CGRect(x: 10, y: 20, width: 300, height: 200)
        for rotation in [0, 90, 180, 270] {
            let g = PDFPageGeometry(mediaBox: box, rotation: rotation)
            XCTAssertEqual(
                box.applying(g.toDisplay), CGRect(origin: .zero, size: g.displaySize)
            )
        }
        XCTAssertEqual(PDFPageGeometry(mediaBox: box, rotation: -90).rotation, 270)
        XCTAssertEqual(PDFPageGeometry(mediaBox: box, rotation: 450).rotation, 90)
    }

    private func writeFixture(rotation: Int) throws -> URL {
        let flat = tempDir.appendingPathComponent("flat-\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let ctx = try XCTUnwrap(CGContext(flat as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: "MARKER",
            attributes: [.font: NSFont(name: "Helvetica", size: 12)!]
        ))
        ctx.textPosition = CGPoint(x: 50, y: 15)
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()

        let doc = try XCTUnwrap(PDFDocument(url: flat))
        try XCTUnwrap(doc.page(at: 0)).rotation = rotation
        let url = tempDir.appendingPathComponent("rotated-\(UUID().uuidString).pdf")
        XCTAssertTrue(doc.write(to: url))
        return url
    }
}
