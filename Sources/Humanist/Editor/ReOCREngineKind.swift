import CoreGraphics
import Document
import Foundation
import Layout
import OCR
import Pipeline

/// The readers offered by the editor's Re-OCR commands.
enum ReOCREngineKind: String, CaseIterable, Identifiable {
    case vision, tesseract, surya2

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .vision:    return "Apple Vision"
        case .tesseract: return "Tesseract"
        case .surya2:    return "Surya 2.5"
        }
    }

    /// `true` when the engine is installed on this machine. Vision is
    /// always present (system framework).
    var isAvailable: Bool {
        switch self {
        case .vision:    return true
        case .tesseract: return TesseractOCREngine.detect() != nil
        case .surya2:    return Surya2Installation.detect() != nil
        }
    }

    /// The line reader behind this choice. Nil when it isn't installed,
    /// and for Surya 2.5, which reads whole pages.
    private var lineEngine: (any OCREngine)? {
        switch self {
        case .vision:    return VisionOCREngine()
        case .tesseract: return TesseractOCREngine.detect()
        case .surya2:    return nil
        }
    }

    func readPage(
        _ pageIndex: Int, of pdfURL: URL, languages: [BCP47],
        with pipeline: PDFToEPUBPipeline = PDFToEPUBPipeline()
    ) async throws -> PDFToEPUBPipeline.SinglePageResult {
        if self == .surya2 {
            return try await pipeline.reOCRSinglePageWithSurya2(
                pdfURL: pdfURL, pageIndex: pageIndex, languages: languages
            )
        }
        guard let engine = lineEngine else {
            throw EditorViewModel.ReOCRError.engineUnavailable(self)
        }
        return try await pipeline.reOCRSinglePage(
            pdfURL: pdfURL, pageIndex: pageIndex, engine: engine, languages: languages
        )
    }

    /// The text in a picture of part of a page.
    func readText(in image: CGImage, languages: [BCP47]) async throws -> String {
        if self == .surya2 {
            let page = try await PDFToEPUBPipeline().readWithSurya2(
                image, pageIndex: 0, languages: languages
            )
            let notes = page.footnotes.map {
                Block.paragraph(runs: [InlineRun("\($0.marker) ")] + $0.runs)
            }
            return EditorViewModel.plainText(page.blocks + notes)
        }
        guard let engine = lineEngine else {
            throw EditorViewModel.ReOCRError.engineUnavailable(self)
        }
        let result = try await engine.recognize(
            image: image, hints: OCRHints(languages: languages, quality: .accurate)
        )
        return EditorViewModel.formatObservations(result.observations)
    }
}
