import XCTest
import AppKit
import CoreText
import Document
import PDFKit
@testable import PDFIngest
@testable import Pipeline
import OCR

/// Finds code in drawn PDFs. The fonts are named so the tests can draw
/// them; the detector itself only looks at positions.
final class FixedPitchDetectorTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("fixed-pitch-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
    }

    private typealias Piece = (text: String, font: String, size: CGFloat)

    /// One page, one array of pieces per line. An empty array is a blank
    /// line.
    private func pdf(_ lines: [[Piece]], rotation: Int = 0) throws -> LoadedPDF {
        let url = tempDir.appendingPathComponent("\(UUID().uuidString).pdf")
        var box = CGRect(x: 0, y: 0, width: 500, height: 600)
        let ctx = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        ctx.beginPDFPage(nil)
        for (row, pieces) in lines.enumerated() where !pieces.isEmpty {
            let styled = NSMutableAttributedString()
            for piece in pieces {
                styled.append(NSAttributedString(string: piece.text, attributes: [
                    .font: try XCTUnwrap(NSFont(name: piece.font, size: piece.size)),
                ]))
            }
            ctx.textPosition = CGPoint(x: 50, y: 540 - CGFloat(row) * 14)
            CTLineDraw(CTLineCreateWithAttributedString(styled), ctx)
        }
        ctx.endPDFPage()
        ctx.closePDF()
        guard rotation != 0 else { return try PDFLoader().load(url) }
        let doc = try XCTUnwrap(PDFDocument(url: url))
        try XCTUnwrap(doc.page(at: 0)).rotation = rotation
        let turned = tempDir.appendingPathComponent("\(UUID().uuidString).pdf")
        XCTAssertTrue(doc.write(to: turned))
        return try PDFLoader().load(turned)
    }

    private func prose(_ text: String) -> [Piece] { [(text, "Times-Roman", 11)] }
    private func code(_ text: String) -> [Piece] { [(text, "Courier", 9)] }

    private func blocks(_ pdf: LoadedPDF) -> [Block] {
        ParagraphReflow().reflow(
            EmbeddedTextExtractor().extractLines(from: pdf, pageIndex: 0)
                .map { TextObservation($0, confidence: 0.95) }
        )
    }

    private var page: [[Piece]] {
        [
            prose("The little function below will tell you whether it is"),
            [("ready, by way of ", "Times-Roman", 11), ("is_ready(item)", "Courier", 10),
             (" and its kin.", "Times-Roman", 11)],
            [],
            code("def wait(item):"),
            code("    for i in range(10):"),
            code("        if is_ready(item):"),
            code("            return {"),
            code("                'tries': i"),
            code("            }"),
            [],
            code("    raise TimeoutError"),
            [],
            prose("After that the little function is all but finished, and"),
            prose("we can fit it into the rest of the file."),
        ]
    }

    func test_listing_comes_back_as_typed() throws {
        let found = blocks(try pdf(page))
        XCTAssertEqual(found.count, 3, "\(found)")
        XCTAssertEqual(found[1], .code(text: """
        def wait(item):
            for i in range(10):
                if is_ready(item):
                    return {
                        'tries': i
                    }

            raise TimeoutError
        """, language: nil))
        XCTAssertEqual(
            found[0].inlineRuns.filter(\.isCode).map(\.text), ["is_ready(item)"]
        )
        XCTAssertFalse(found[2].inlineRuns.contains(where: \.isCode))
    }

    func test_prose_is_never_code() throws {
        for font in ["Times-Roman", "Helvetica", "Georgia", "Verdana"] {
            let loaded = try pdf([
                [("Minimum of 1,024 items, will fit in it.", font, 11)],
                [("Illicit little tiffs flit within it still.", font, 11)],
                [("WWW MMM 2024", font, 11)],
                [("0000 1111", font, 11)],
                [("open", font, 11)],
            ])
            let lines = EmbeddedTextExtractor().extractLines(from: loaded, pageIndex: 0)
            XCTAssertEqual(lines.count, 5, font)
            XCTAssertTrue(lines.allSatisfy { $0.fixedPitch == nil }, "\(font): \(lines)")
        }
    }

    func test_padding_inside_empty_parentheses_is_allowed() {
        // One book sets "()" with a sixth of a column on each side of
        // the ")".
        func positions(_ text: String, pad: CGFloat) -> [(character: Character, x: CGFloat)] {
            var x: CGFloat = 0
            var out: [(character: Character, x: CGFloat)] = []
            for character in text {
                if character == ")" { x += pad }
                out.append((character, x))
                x += 4
                if character == ")" { x += pad }
            }
            return out
        }
        XCTAssertEqual(
            FixedPitchDetector.classify(positions("void setup() {", pad: 0.67)),
            .fixed(advance: 4, text: "void setup() {")
        )
        XCTAssertEqual(
            FixedPitchDetector.classify(positions("void setup(int) {", pad: 0.67)),
            .proportional
        )
    }

    func test_a_few_equally_wide_letters_are_not_code() {
        // Measured in a book set in a proportional font.
        let pitch = FixedPitchDetector.classify(
            [("r", 368.82), ("s", 372.56), ("t", 376.29)]
        )
        guard case .unclear = pitch else { return XCTFail("\(pitch)") }
    }

    func test_invisible_text_layer_is_never_code() throws {
        let source = tempDir.appendingPathComponent("source.pdf")
        XCTAssertTrue(try pdf(page).document.write(to: source))
        let output = tempDir.appendingPathComponent("searchable.pdf")
        try SearchablePDFWriter().write(
            sourcePDFURL: source,
            pages: [.init(pageIndex: 0, observations: [TextObservation(
                text: "overlay", confidence: 1,
                box: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.02)
            )])],
            to: output
        )
        let lines = EmbeddedTextExtractor()
            .extractLines(from: try PDFLoader().load(output), pageIndex: 0)
        XCTAssertFalse(lines.isEmpty)
        XCTAssertTrue(lines.allSatisfy { $0.fixedPitch == nil })
    }

    func test_code_does_not_count_against_text_quality() {
        let listing = (0..<20).map { row in
            EmbeddedTextExtractor.Line(
                text: "for (i = 0; i < n; i++) { x = y * \(row) ; }",
                box: CGRect(x: 0, y: 0, width: 1, height: 0.01),
                fixedPitch: .line(columnWidth: 0.01)
            )
        }
        let scorer = EmbeddedTextQualityScorer()
        XCTAssertEqual(scorer.score(lines: listing, expectedLanguages: ["en"]).verdict, .trust)
        let unmarked = listing.map { EmbeddedTextExtractor.Line(text: $0.text, box: $0.box) }
        XCTAssertEqual(scorer.score(lines: unmarked, expectedLanguages: ["en"]).verdict, .reocr)
        let broken = listing.map {
            EmbeddedTextExtractor.Line(
                text: "\u{FFFD}\u{FFFD}" + $0.text, box: $0.box, fixedPitch: $0.fixedPitch
            )
        } + [EmbeddedTextExtractor.Line(
            text: String(repeating: "\u{FFFD}", count: 80), box: .zero
        )]
        XCTAssertEqual(scorer.score(lines: broken, expectedLanguages: ["en"]).verdict, .reocr)
    }

    func test_typescript_is_prose() throws {
        let loaded = try pdf((0..<20).map { _ in
            [("The quick brown fox jumps over it all.", "Courier", 12)]
        })
        XCTAssertTrue(loaded.isTypescript)
        XCTAssertTrue(
            EmbeddedTextExtractor().extractLines(from: loaded, pageIndex: 0)
                .allSatisfy { $0.fixedPitch == nil }
        )
    }

    func test_sideways_pages_work_too() throws {
        // Stored sideways, so its text runs down the displayed page and
        // nothing can be read from it as lines. It must not crash or
        // report code.
        let lines = EmbeddedTextExtractor()
            .extractLines(from: try pdf(page, rotation: 90), pageIndex: 0)
        XCTAssertTrue(lines.allSatisfy { $0.fixedPitch == nil })
    }
}
