import Foundation
import CoreGraphics
import Document
import OCR
import PDFIngest

/// Standard reading of one page: use the PDF's own text when it's good,
/// and recognize the page on this Mac when it isn't.
extension PDFToEPUBPipeline {

    struct CascadePageOutcome: Sendable {
        let pageObservations: PageObservations
        let verdict: EmbeddedTextQualityScorer.Verdict
        let figures: [FigureExtractor.ExtractedFigure]
        let qualityScore: EmbeddedTextQualityScorer.Score
        let extractorDiagnostics: EmbeddedTextExtractor.Diagnostics
        /// What went wrong, and what was done instead.
        let ocrError: String?
        let confidenceForProgress: Double
    }

    func processCascadePage(
        pageIndex i: Int,
        pdf: LoadedPDF,
        options: Options,
        stagingDir: URL,
        renderer: PDFRenderer,
        pagePreprocessor: PageImagePreprocessor?,
        hints: OCRHints
    ) async throws -> CascadePageOutcome {
        let (extracted, quality) = embeddedText(
            of: pdf, pageIndex: i, options: options
        )
        // The score is still reported for a page that is recognized
        // because the user asked for it.
        let verdict: EmbeddedTextQualityScorer.Verdict =
            options.shouldForceOCR(forPageIndex: i) ? .reocr : quality.verdict

        let page: PageObservations
        let figures: [FigureExtractor.ExtractedFigure]
        var ocrError: String?
        let confidence: Double
        switch verdict {
        case .trust:
            page = PageObservations(
                pageIndex: i,
                pageBounds: Self.displaySize(of: pdf, pageIndex: i),
                observations: extracted.lines.map {
                    TextObservation($0, confidence: 0.95)
                }
            )
            figures = try trustedPageFigures(pdf: pdf, pageIndex: i, options: options)
            confidence = 1

        case .reocr:
            // The render is the largest allocation of the loop. The pool
            // frees what Core Graphics and ImageIO autorelease on the way.
            let image: CGImage = try autoreleasepool {
                let raw = try renderer.renderPage(at: i, of: pdf)
                let cleaned = pagePreprocessor?.process(raw) ?? raw
                if options.emitDebugLog {
                    Self.savePNG(cleaned, to: stagingDir
                        .appendingPathComponent("page-\(i).png"))
                }
                return cleaned
            }
            let (result, trail) = try await ocrPageWithFallback(
                image: image, pdf: pdf, pageIndex: i,
                initialDPI: options.dpi,
                primaryEngine: localEngine(for: hints.languages).engine,
                hints: hints
            )
            ocrError = trail
            let observations = gapFiller.fill(
                visionObservations: result.observations,
                embeddedLines: extracted.lines
            )
            figures = await scannedPageFigures(
                pdf: pdf, pageIndex: i, pageImage: image,
                textObservations: observations
            )
            let marked = await markingNotes(
                observations,
                tables: await readTables(
                    in: image, languages: options.languages,
                    observations: observations
                ),
                in: image, engine: localEngine(for: hints.languages).engine,
                hints: hints
            )
            page = PageObservations(
                pageIndex: i,
                pageBounds: CGSize(width: image.width, height: image.height),
                observations: marked.observations,
                tables: marked.tables
            )
            confidence = result.meanConfidence
        }

        return CascadePageOutcome(
            pageObservations: page,
            verdict: verdict,
            figures: figures,
            qualityScore: quality,
            extractorDiagnostics: extracted.diagnostics,
            ocrError: ocrError,
            confidenceForProgress: confidence
        )
    }

    /// The text a page already carries, and whether it can be used. Text
    /// in a language other than the expected ones counts as bad, because
    /// it is usually left over from an earlier failed OCR.
    nonisolated func embeddedText(
        of pdf: LoadedPDF, pageIndex: Int, options: Options
    ) -> (
        text: (lines: [EmbeddedTextExtractor.Line], diagnostics: EmbeddedTextExtractor.Diagnostics),
        quality: EmbeddedTextQualityScorer.Score
    ) {
        autoreleasepool {
            let text = embeddedExtractor.extract(from: pdf, pageIndex: pageIndex)
            let quality = qualityScorer.score(
                lines: text.lines,
                expectedLanguages: options.languages.map(\.rawValue)
            )
            return (text, quality)
        }
    }

    nonisolated static func displaySize(
        of pdf: LoadedPDF, pageIndex: Int
    ) -> CGSize {
        autoreleasepool {
            pdf.document.page(at: pageIndex)
                .map { PDFPageGeometry(page: $0).displaySize } ?? .zero
        }
    }
}
