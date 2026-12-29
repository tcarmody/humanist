import Foundation
import AI
import Document
import OCR

/// One way of reading a page, isolated so its accuracy can be measured
/// on its own. Used by `humanist-cli compare-corpus --mode`.
///
/// Each mode reads every page from its image and turns off the passes
/// that add to the text afterwards. The scores compare engines, not the
/// full conversion a user gets.
public enum OCRBenchmarkMode: String, Sendable, CaseIterable {
    /// Standard reading on this Mac: Apple Vision, or Tesseract for the
    /// languages it reads better.
    case local
    /// Apple Vision alone, with no other engine behind it.
    case vision
    /// Apple's document reader alone, line by line.
    case appleDocument = "apple-document"
    /// Whole pages read by Surya 2.5.
    case surya2 = "surya-2.5"
    /// Whole pages read by Claude Sonnet.
    case claude
    /// Whole pages read by Gemini 3.5 Flash-Lite.
    case geminiFlashLite = "gemini-flash-lite"
    /// Claude Sonnet with the prompt for 15th–18th-century print.
    case earlyPrint = "early-print"
    /// Claude Opus with the handwriting prompt.
    case manuscript

    public enum Key: String, Sendable, CaseIterable {
        case anthropic, gemini
    }

    /// The API key this mode can't run without. Nil for on-device modes.
    /// Callers must check it: the pipeline quietly falls back to another
    /// engine when a key is missing, which would score the wrong one.
    public var requiredKey: Key? {
        switch self {
        case .local, .vision, .appleDocument, .surya2: return nil
        case .claude, .earlyPrint, .manuscript: return .anthropic
        case .geminiFlashLite: return .gemini
        }
    }

    /// Rough API cost of one page in USD; 0 for on-device modes.
    public var estimatedCostPerPage: Double {
        switch self {
        case .local, .vision, .appleDocument, .surya2:
            return 0
        case .claude, .earlyPrint:
            return CostEstimator.costPerPage(.sonnet5_5)
        case .geminiFlashLite:
            return CostEstimator.costPerPage(.gemini35FlashLite)
        case .manuscript:
            return CostEstimator.costPerPage(.opus5_6)
        }
    }

    /// A pipeline with the engines this mode scores. The single-engine
    /// modes leave the others out so they can't fill in.
    public func makePipeline() -> PDFToEPUBPipeline {
        let engine: any OCREngine
        switch self {
        case .vision: engine = VisionOCREngine()
        case .appleDocument: engine = AppleDocumentOCREngine()
        default: return PDFToEPUBPipeline()
        }
        return PDFToEPUBPipeline(
            visionEngine: engine, tesseractEngine: nil,
            tableReader: nil
        )
    }

    /// Pipeline options for this mode. `keys` holds only the keys the
    /// caller has.
    public func options(
        languages: [BCP47],
        keys: [Key: String],
        pageCount: Int
    ) -> PDFToEPUBPipeline.Options {
        let required = requiredKey
        let key = required.flatMap { keys[$0] }
        return PDFToEPUBPipeline.Options(
            languages: languages,
            forceOCR: true,
            processingMode: required == nil ? .privateLocal : .cloud,
            // Well above the likely cost, so that no page is left to
            // another engine.
            spendingLimit: 5 + 5 * estimatedCostPerPage * Double(pageCount),
            organizeBooks: false,
            readsFrontMatter: false,
            // Only the mode's own key is passed on, so a mode can't fall
            // back to a different paid provider.
            anthropicAPIKeyProvider: { required == .anthropic ? key : nil },
            geminiAPIKeyProvider: { required == .gemini ? key : nil },
            pageOCRProvider: self == .geminiFlashLite
                ? .gemini35FlashLite : .claude,
            useWholePageOCR: self == .claude || self == .geminiFlashLite,
            useSurya2: self == .surya2,
            useManuscriptMode: self == .manuscript,
            useEarlyPrintMode: self == .earlyPrint,
            emitSiblingTextOutputs: false
        )
    }
}
