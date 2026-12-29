import Foundation
import AI
import Document

/// One way of reading a page, isolated so its accuracy can be measured
/// on its own. Used by `humanist-cli compare-corpus --mode`.
///
/// Each mode reads every page from its image and turns off the passes
/// that rewrite or restructure text afterwards (cleanup, coherence,
/// table and math extraction). The scores compare engines, not the
/// full conversion a user gets with those passes on.
public enum OCRBenchmarkMode: String, Sendable, CaseIterable {
    /// The on-device cascade: Apple Vision first, then Tesseract and
    /// Surya where installed.
    case local
    /// Surya on every page (the app's high-accuracy option).
    case surya
    /// `local`, with Claude Sonnet reading only the hard regions.
    case cascade
    /// Whole pages read by Claude Sonnet.
    case claude
    /// Whole pages read by Gemini 3.5 Flash-Lite.
    case geminiFlashLite = "gemini-flash-lite"
    /// Whole pages read by Gemini 3 Flash preview.
    case gemini3Flash = "gemini-3-flash"
    /// Whole pages read by Gemini 3.5 Flash.
    case gemini35Flash = "gemini-3.5-flash"
    /// Whole pages read by LandingAI.
    case landingAI = "landingai"
    /// Claude Sonnet with the prompt for 15th–18th-century print.
    case earlyPrint = "early-print"
    /// Claude Opus with the handwriting prompt.
    case manuscript

    public enum Key: String, Sendable, CaseIterable {
        case anthropic, gemini, landingAI
    }

    /// The API key this mode can't run without. Nil for on-device modes.
    /// Callers must check it: the pipeline quietly falls back to another
    /// engine when a key is missing, which would score the wrong one.
    public var requiredKey: Key? {
        switch self {
        case .local, .surya: return nil
        case .cascade, .claude, .earlyPrint, .manuscript: return .anthropic
        case .geminiFlashLite, .gemini3Flash, .gemini35Flash: return .gemini
        case .landingAI: return .landingAI
        }
    }

    /// Rough API cost of one page in USD; 0 for on-device modes.
    public var estimatedCostPerPage: Double {
        switch self {
        case .local, .surya:
            return 0
        case .cascade:
            return CostEstimator.regionsPerPageEstimate
                * CostEstimator.hardRegionOCRRateScan
                * CostEstimator.costPerCall(.hardRegionOCR)
        case .claude, .earlyPrint:
            return CostEstimator.costPerCall(.pageOCR)
        case .geminiFlashLite:
            return CostEstimator.costPerCall(.pageOCRGemini)
        case .gemini3Flash:
            return CostEstimator.costPerCall(.pageOCRGemini3Preview)
        case .gemini35Flash:
            return CostEstimator.costPerCall(.pageOCRGemini35)
        case .landingAI:
            return CostEstimator.costPerCall(.landingAIPageOCR)
        case .manuscript:
            // The Sonnet page figures at Opus rates.
            return CloudModel.opus5_5.pricing.cost(for: Usage(
                inputTokens: 7200, outputTokens: 2600
            ))
        }
    }

    /// Pipeline options for this mode. `keys` holds only the keys the
    /// caller has; `pageCount` sizes the call limit so it can't cut a
    /// long book short.
    public func options(
        languages: [BCP47],
        keys: [Key: String],
        pageCount: Int
    ) -> PDFToEPUBPipeline.Options {
        let isCloud = requiredKey != nil
        let key = requiredKey.flatMap { keys[$0] }
        let required = requiredKey
        let provider: PageOCRProvider
        switch self {
        case .geminiFlashLite: provider = .gemini35FlashLite
        case .gemini3Flash: provider = .gemini3FlashPreview
        case .gemini35Flash: provider = .gemini35Flash
        case .landingAI: provider = .landingAI
        case .local, .surya, .cascade, .claude, .earlyPrint, .manuscript:
            provider = .claude
        }
        let wholePage: Bool
        switch self {
        case .claude, .geminiFlashLite, .gemini3Flash, .gemini35Flash,
             .landingAI:
            wholePage = true
        case .local, .surya, .cascade, .earlyPrint, .manuscript:
            wholePage = false
        }
        return PDFToEPUBPipeline.Options(
            languages: languages,
            useHighAccuracyOCR: self == .surya,
            forceOCR: true,
            processingMode: isCloud ? .cloud : .privateLocal,
            cloudFeatures: AISettings.CloudFeatures(
                hardRegionOCR: isCloud,
                googleDocumentOCRInCascade: false,
                tableExtraction: false,
                mathExtraction: false,
                metadataExtraction: false,
                coherencePass: false,
                adaptivePageRouting: false
            ),
            localFeatures: AISettings.LocalFeatures(
                localChapterClassification: false,
                localMetadataExtraction: false,
                localCoherencePass: false,
                localPostOCRCleanup: false
            ),
            perBookCallCap: max(200, pageCount * 20),
            // Only the mode's own key is passed on, so a mode can't fall
            // back to a different paid provider.
            anthropicAPIKeyProvider: { required == .anthropic ? key : nil },
            geminiAPIKeyProvider: { required == .gemini ? key : nil },
            landingAIAPIKeyProvider: { required == .landingAI ? key : nil },
            pageOCRProvider: provider,
            useWholePageOCR: wholePage,
            useManuscriptMode: self == .manuscript,
            useEarlyPrintMode: self == .earlyPrint,
            emitSiblingTextOutputs: false
        )
    }
}
