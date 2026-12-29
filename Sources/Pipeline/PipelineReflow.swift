import Foundation
import Document
import OCR
import PDFIngest

extension PDFToEPUBPipeline {

    public struct ReflowOutput: Sendable, Equatable {
        public let blocks: [Block]
        public let footnotes: [Footnote]
        public let pageAnchors: [PageAnchor]
        public let figureAssets: [FigureAsset]
        public init(
            blocks: [Block],
            footnotes: [Footnote],
            pageAnchors: [PageAnchor] = [],
            figureAssets: [FigureAsset] = []
        ) {
            self.blocks = blocks
            self.footnotes = footnotes
            self.pageAnchors = pageAnchors
            self.figureAssets = figureAssets
        }
    }

    /// The id of the marker at the start of a page. The editor and the
    /// facing-page links find pages by it, so it must not change.
    static func anchorId(forPageIndex pageIndex: Int) -> String {
        "hu-page-\(pageIndex)"
    }

    /// Turn each page's lines into paragraphs, tables and pictures, with
    /// a marker where each page starts, and join the paragraphs that run
    /// over a page.
    ///
    /// - Parameter dropsRunningHeads: False for a page read by itself,
    ///   where repeats on other pages can't be seen.
    static func reflow(
        pageResults: [PageObservations],
        figureExtractions: [Int: [FigureExtractor.ExtractedFigure]] = [:],
        dropsRunningHeads: Bool = true,
        debugLogURL: URL? = nil,
        extractorDiagnostics: [Int: EmbeddedTextExtractor.Diagnostics] = [:],
        qualityScores: [Int: EmbeddedTextQualityScorer.Score] = [:],
        ocrErrors: [Int: String] = [:]
    ) -> ReflowOutput {
        let classification = HeaderFooterClassifier()
            .classifyWithReasons(dropsRunningHeads ? pageResults : [])
        let drop = classification.dropSet
        let figures = FigureAssets(extractions: figureExtractions)
        var blocks: [Block] = []
        var footnotes: [Footnote] = []
        var pageAnchors: [PageAnchor] = []
        var unlinked: [String: [Block]] = [:]
        for page in pageResults {
            let anchor = anchorId(forPageIndex: page.pageIndex)
            blocks.append(.anchor(id: anchor, label: "Page \(page.pageIndex + 1)"))
            pageAnchors.append(PageAnchor(pdfPage: page.pageIndex, anchorId: anchor))
            let kept = page.observations.enumerated().compactMap { (idx, obs) -> TextObservation? in
                let key = ObservationKey(pageIndex: page.pageIndex, observationIndex: idx)
                return drop.contains(key) ? nil : obs
            }
            let pageNotes = PageNotes(
                PageTable.prose(in: kept, tables: page.tables), tables: page.tables
            )
            let linked = pageNotes.link(
                in: PageTable.reflow(
                    pageNotes.body, tables: page.tables,
                    figures: figures.blocks(onPage: page.pageIndex)
                ),
                pageIndex: page.pageIndex
            )
            blocks += linked.blocks
            footnotes += linked.footnotes
            // The paragraph above may go on over the page. An anchor
            // doesn't stop the two halves being joined, so it holds the
            // place until then.
            if !linked.unlinked.isEmpty {
                let place = "unlinked-notes-p\(page.pageIndex)"
                unlinked[place] = linked.unlinked
                blocks.append(.anchor(id: place, label: ""))
            }
        }
        let merged = Self.bridgeBoundaries(blocks).flatMap { block -> [Block] in
            guard case .anchor(let id, _) = block else { return [block] }
            return unlinked[id] ?? [block]
        }

        if let debugLogURL {
            try? writeDebugLog(
                pages: pageResults,
                classification: classification,
                blocks: merged,
                extractorDiagnostics: extractorDiagnostics,
                qualityScores: qualityScores,
                ocrErrors: ocrErrors,
                footnotes: footnotes,
                to: debugLogURL
            )
        }
        return ReflowOutput(
            blocks: merged,
            footnotes: footnotes,
            pageAnchors: pageAnchors,
            figureAssets: figures.assets
        )
    }
}
