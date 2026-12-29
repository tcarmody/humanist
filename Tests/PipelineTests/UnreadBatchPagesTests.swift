import XCTest
import AI
import CoreText
import ZIPFoundation
@testable import Pipeline

/// Half-price batches must not leave pages blank when the call limit is
/// smaller than the book.
final class UnreadBatchPagesTests: XCTestCase {

    func test_reserveCalls_grantsWhatIsLeft() async {
        let budget = CloudCallBudget(cap: 3)
        let first = await PDFToEPUBPipeline.reserveCalls(for: 2, from: budget)
        let second = await PDFToEPUBPipeline.reserveCalls(for: 5, from: budget)
        XCTAssertEqual(first, 2)
        XCTAssertEqual(second, 1)
    }

    /// With a limit of zero nothing may be sent, so this needs no network.
    func test_pagesOverTheLimit_areReadOnThisMac() async throws {
        for provider in [PageOCRProvider.claude, .gemini35FlashLite] {
            let text = try await convert(provider: provider)
            XCTAssertTrue(text.contains("quick brown fox"), "\(provider): \(text)")
        }
    }

    private func convert(provider: PageOCRProvider) async throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("unread-batch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pdf = dir.appendingPathComponent("in.pdf")
        let epub = dir.appendingPathComponent("out.epub")
        try writePDF(to: pdf)

        var features = AISettings.CloudFeatures(adaptivePageRouting: false)
        features.useBatchAPI = true
        try await PDFToEPUBPipeline(suryaConnection: nil).convert(
            pdfURL: pdf, outputURL: epub,
            options: .init(
                dpi: 200, processingMode: .cloud, cloudFeatures: features,
                localFeatures: .init(
                    localChapterClassification: false,
                    localMetadataExtraction: false,
                    localCoherencePass: false,
                    localPostOCRCleanup: false
                ),
                perBookCallCap: 0,
                anthropicAPIKeyProvider: { "sk-test" },
                geminiAPIKeyProvider: { "test" },
                pageOCRProvider: provider, useWholePageOCR: true
            )
        )
        let archive = try Archive(url: epub, accessMode: .read)
        var text = ""
        for entry in archive where entry.path.hasPrefix("OEBPS/text/") {
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            text += String(decoding: data, as: UTF8.self)
        }
        return text
    }

    private func writePDF(to url: URL) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(
            nil, "The quick brown fox jumps over the lazy dog" as CFString,
            [kCTFontAttributeName: CTFontCreateWithName("Times New Roman" as CFString, 22, nil)]
                as CFDictionary
        ))
        context.textPosition = CGPoint(x: 60, y: 600)
        CTLineDraw(line, context)
        context.endPDFPage()
        context.closePDF()
    }
}
