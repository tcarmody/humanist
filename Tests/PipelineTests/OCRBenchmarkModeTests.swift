import XCTest
import AI
import CoreText
import PDFKit
import PDFIngest
@testable import Pipeline

final class OCRBenchmarkModeTests: XCTestCase {

    private let allKeys: [OCRBenchmarkMode.Key: String] = [
        .anthropic: "a", .gemini: "g", .landingAI: "l",
    ]

    private func pageEngine(
        _ mode: OCRBenchmarkMode, keys: [OCRBenchmarkMode.Key: String]
    ) -> (any PageOCREngine)? {
        PDFToEPUBPipeline.makeActivePageOCREngine(
            options: mode.options(languages: [.en], keys: keys, pageCount: 10),
            budget: CloudCallBudget(cap: 1)
        )
    }

    func test_each_mode_uses_its_own_engine() {
        for mode in OCRBenchmarkMode.allCases {
            let engine = pageEngine(mode, keys: allKeys)
            switch mode {
            case .local, .vision, .appleDocument, .surya, .surya2, .cascade:
                XCTAssertNil(engine, mode.rawValue)
            case .claude, .earlyPrint, .manuscript:
                XCTAssertTrue(engine is ClaudePageOCREngine, mode.rawValue)
            case .geminiFlashLite, .gemini3Flash, .geminiHelium:
                XCTAssertTrue(engine is GeminiPageOCREngine, mode.rawValue)
            case .landingAI:
                XCTAssertTrue(engine is LandingAIPageOCREngine, mode.rawValue)
            }
        }
    }

    /// With only another provider's key, a mode must not switch to it.
    func test_missing_key_never_falls_back_to_another_provider() {
        XCTAssertNil(pageEngine(.geminiFlashLite, keys: [.anthropic: "a"]))
        XCTAssertNil(pageEngine(.landingAI, keys: [.anthropic: "a"]))
        XCTAssertNil(pageEngine(.claude, keys: [.gemini: "g"]))
    }

    func test_on_device_modes_are_free_and_stay_private() {
        for mode in OCRBenchmarkMode.allCases {
            let options = mode.options(
                languages: [.en], keys: allKeys, pageCount: 10
            )
            XCTAssertTrue(options.forceOCR)
            if mode.requiredKey == nil {
                XCTAssertEqual(mode.estimatedCostPerPage, 0)
                XCTAssertEqual(options.processingMode, .privateLocal)
                XCTAssertNil(options.anthropicAPIKeyProvider())
                XCTAssertNil(options.geminiAPIKeyProvider())
                XCTAssertNil(options.landingAIAPIKeyProvider())
            } else {
                XCTAssertGreaterThan(mode.estimatedCostPerPage, 0)
                XCTAssertEqual(options.processingMode, .cloud)
            }
        }
    }

    func test_call_limit_covers_long_books() {
        let options = OCRBenchmarkMode.claude.options(
            languages: [.en], keys: allKeys, pageCount: 600
        )
        XCTAssertGreaterThanOrEqual(options.perBookCallCap, 600)
    }

    // MARK: - Image-only copy

    func test_image_copy_keeps_chosen_pages_and_drops_text() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("image-copy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("source.pdf")
        let copy = folder.appendingPathComponent("copy.pdf")

        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try XCTUnwrap(CGContext(source as CFURL, mediaBox: &box, nil))
        for page in 1...4 {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: "Page number \(page)",
                attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 24, nil)]
            ))
            context.textPosition = CGPoint(x: 40, y: 200)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        XCTAssertEqual(
            PDFDocument(url: source)?.page(at: 1)?.string?.contains("number 2"), true
        )

        try PDFImageCopy.write(pages: 1..<3, of: source, to: copy, dpi: 144)

        let result = try XCTUnwrap(PDFDocument(url: copy))
        XCTAssertEqual(result.pageCount, 2)
        let page = try XCTUnwrap(result.page(at: 0))
        XCTAssertEqual(page.bounds(for: .mediaBox).width, 300, accuracy: 1)
        XCTAssertEqual(page.bounds(for: .mediaBox).height, 400, accuracy: 1)
        XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", "")

        // The picture itself must have survived.
        let image = try PDFRenderer(dpi: 72).renderPage(
            at: 0, of: PDFLoader().load(copy)
        )
        let bytes = try XCTUnwrap(image.dataProvider?.data as Data?)
        XCTAssertTrue(bytes.contains { $0 < 100 }, "expected dark pixels")
    }
}
