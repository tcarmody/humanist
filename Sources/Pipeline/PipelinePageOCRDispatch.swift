import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import AI
import Document
import OCR
import PDFIngest

/// Reading whole pages with a model: one call per page, or all pages in a
/// half-price batch.
extension PDFToEPUBPipeline {

    /// One page of a book that a whole-page reader is reading.
    struct PendingPageOCR: Sendable {
        let pageIndex: Int
        let pageBounds: CGSize
        var blocks: [Block] = []
        var footnotes: [Footnote] = []
        var figures: [FigureExtractor.ExtractedFigure] = []
        let verdict: EmbeddedTextQualityScorer.Verdict
        /// Nil when the page's own text wasn't looked at.
        var qualityScore: EmbeddedTextQualityScorer.Score?
        var extractorDiagnostics: EmbeddedTextExtractor.Diagnostics?
        /// What the reader did with the page.
        var pageOCRStatus: ProviderStatus
        /// Empty for a page that was read by an earlier conversion.
        var providerId = ""
        /// The engine on this Mac, "vision" or "tesseract", that read the
        /// page after the reader failed. Empty when none did.
        var localFallbackEngineId = ""

        var usedLocalFallback: Bool { !localFallbackEngineId.isEmpty }
        var wasRead: Bool { pageOCRStatus == .succeeded }
    }

    /// Pages read, or prepared for a batch, at the same time.
    static let concurrentPages = 4

    /// Reads `indices` and puts the results in `pendingByIndex`. Only
    /// cancellation is thrown. A page the reader fails on is read by
    /// Vision or Tesseract instead.
    func readWholePages(
        _ indices: [Int],
        engine: any PageOCREngine,
        pdf: LoadedPDF,
        options: Options,
        stagingDir: URL,
        totalPages: Int,
        progress: ProgressHandler?,
        pendingByIndex: inout [Int: PendingPageOCR]
    ) async throws {
        guard !indices.isEmpty else { return }
        func logURL(_ name: String) -> URL? {
            options.emitDebugLog ? stagingDir.appendingPathComponent(name) : nil
        }
        if options.useBatchAPI, let claude = engine as? ClaudePageOCREngine,
           let key = options.anthropicAPIKeyProvider(), !key.isEmpty {
            let log = logURL("claude-batch.txt")
            try await dispatchPageOCRViaBatch(
                freshIndices: indices, pdf: pdf, options: options,
                pageEngine: claude, apiKey: key, progress: progress,
                totalPages: totalPages, debugLogURL: log,
                pendingByIndex: &pendingByIndex
            )
            await claude.budget.release()
            try await readPagesLeftByBatch(
                pdf: pdf, options: options, debugLogURL: log,
                pendingByIndex: &pendingByIndex
            )
            return
        }
        if options.useBatchAPI, let gemini = engine as? GeminiPageOCREngine,
           let key = options.geminiAPIKeyProvider(), !key.isEmpty {
            let log = logURL("gemini-batch.txt")
            try await dispatchGeminiPageOCRViaBatch(
                freshIndices: indices, pdf: pdf, options: options,
                pageEngine: gemini, apiKey: key, progress: progress,
                totalPages: totalPages, debugLogURL: log,
                pendingByIndex: &pendingByIndex
            )
            await gemini.budget.release()
            try await readPagesLeftByBatch(
                pdf: pdf, options: options, debugLogURL: log,
                pendingByIndex: &pendingByIndex
            )
            return
        }
        let read = self.runPageOCRPage
        try await Self.forEachPage(
            indices, atOnce: engine.concurrentPages ?? Self.concurrentPages
        ) { i in
            try await read(i, pdf, options, engine)
        } each: { page in
            pendingByIndex[page.pageIndex] = page
            progress?(Progress(
                totalPages: totalPages,
                completedPages: pendingByIndex.count,
                currentPageMeanConfidence: 1.0
            ))
        }
    }

    /// Runs `work` on each page, `atOnce` at a time, and hands over each
    /// result as it comes in.
    private static func forEachPage<Result: Sendable>(
        _ indices: [Int], atOnce: Int,
        work: @escaping @Sendable (Int) async throws -> Result,
        each: (Result) -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Result.self) { group in
            var remaining = indices[...]
            for i in remaining.prefix(max(1, atOnce)) {
                group.addTask { try await work(i) }
            }
            remaining = remaining.dropFirst(max(1, atOnce))
            while let result = try await group.next() {
                each(result)
                if let i = remaining.popFirst() {
                    group.addTask { try await work(i) }
                }
            }
        }
    }

    /// Everything about a page but its reading. `image` is nil when the
    /// page's own text is good, and then `page` is finished.
    nonisolated func preparePage(
        _ i: Int, pdf: LoadedPDF, options: Options, engine: any PageOCREngine
    ) throws -> (page: PendingPageOCR, image: CGImage?) {
        try Task.checkCancellation()
        var score: EmbeddedTextQualityScorer.Score?
        var diagnostics: EmbeddedTextExtractor.Diagnostics?
        if !options.shouldForceOCR(forPageIndex: i) {
            let (text, quality) = embeddedText(
                of: pdf, pageIndex: i, options: options
            )
            score = quality
            diagnostics = text.diagnostics
            if quality.verdict == .trust {
                return (PendingPageOCR(
                    pageIndex: i,
                    pageBounds: Self.displaySize(of: pdf, pageIndex: i),
                    blocks: ParagraphReflow().reflow(text.lines.map {
                        TextObservation($0, confidence: 0.95)
                    }),
                    figures: try trustedPageFigures(
                        pdf: pdf, pageIndex: i, options: options
                    ),
                    verdict: .trust,
                    qualityScore: quality,
                    extractorDiagnostics: text.diagnostics,
                    pageOCRStatus: .skippedTrustRouted,
                    providerId: engine.providerId
                ), nil)
            }
        }
        let image = try PDFRenderer(dpi: options.dpi).renderPage(at: i, of: pdf)
        return (PendingPageOCR(
            pageIndex: i,
            pageBounds: CGSize(width: image.width, height: image.height),
            figures: engine.findsPictures ? [] : FigureExtractor().extract(
                pageIndex: i,
                boxes: placedPictures(in: pdf, pageIndex: i),
                pageImage: image
            ),
            verdict: .reocr,
            qualityScore: score,
            extractorDiagnostics: diagnostics,
            pageOCRStatus: .empty,
            providerId: engine.providerId
        ), image)
    }

    /// Reads one page with one call.
    nonisolated func runPageOCRPage(
        _ i: Int, pdf: LoadedPDF, options: Options, engine: any PageOCREngine
    ) async throws -> PendingPageOCR {
        var (page, image) = try preparePage(
            i, pdf: pdf, options: options, engine: engine
        )
        guard let image else { return page }
        do {
            let result = try await engine.recognize(
                pageImage: image, pageIndex: i, languages: options.languages
            )
            page.blocks = result.blocks
            page.footnotes = result.footnotes
            page.pageOCRStatus = .succeeded
            if engine.findsPictures {
                page.figures = FigureExtractor().extract(
                    pageIndex: i, boxes: result.pictures, pageImage: image
                )
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            page.pageOCRStatus = engine.classify(error: error)
            try await readLocally(&page, image: image, options: options)
        }
        return page
    }

    /// Reads a page that the model gave no text for with Vision or
    /// Tesseract. Its status stays, so that the figures on refusals are
    /// right. If this fails too, the page stays empty.
    nonisolated func readLocally(
        _ page: inout PendingPageOCR, image: CGImage, options: Options
    ) async throws {
        let (engine, id) = localEngine(for: options.languages)
        do {
            let result = try await engine.recognize(
                image: image,
                hints: OCRHints(
                    languages: options.languages, quality: options.ocrQuality
                )
            )
            let blocks = ParagraphReflow().reflow(result.observations)
            guard !blocks.isEmpty else { return }
            page.blocks = blocks
            page.localFallbackEngineId = id
        } catch is CancellationError {
            throw CancellationError()
        } catch {}
    }

    /// The book's blocks from its pages, in order. Pictures go at the end
    /// of their page, because the readers don't say where they belong.
    static func assemblePages(_ pages: [PendingPageOCR]) -> ReflowOutput {
        let figures = FigureAssets(extractions: Dictionary(
            uniqueKeysWithValues: pages.map { ($0.pageIndex, $0.figures) }
        ))
        var blocks: [Block] = []
        for page in pages {
            blocks.append(.anchor(
                id: anchorId(forPageIndex: page.pageIndex),
                label: "Page \(page.pageIndex + 1)"
            ))
            blocks += page.blocks
            blocks += figures.blocks(onPage: page.pageIndex).map(\.block)
        }
        return ReflowOutput(
            blocks: blocks,
            footnotes: pages.flatMap(\.footnotes),
            pageAnchors: pages.map {
                PageAnchor(
                    pdfPage: $0.pageIndex,
                    anchorId: anchorId(forPageIndex: $0.pageIndex)
                )
            },
            figureAssets: figures.assets
        )
    }

    // MARK: - Batches

    /// Prepares pages for a batch and sets aside what they may cost.
    ///
    /// Every page goes into `pendingByIndex`, still empty when it needs
    /// reading, so a batch that fails at any step leaves pages for
    /// `readPagesLeftByBatch` and none is lost. Pages past the spending
    /// limit are left out of the returned requests.
    private func prepareBatch<Request: Sendable>(
        _ indices: [Int], pdf: LoadedPDF, options: Options,
        engine: any PageOCREngine, budget: CloudBudget, estimate: Double,
        totalPages: Int, progress: ProgressHandler?, debugLogURL: URL?,
        pendingByIndex: inout [Int: PendingPageOCR],
        request: @escaping @Sendable (CGImage, Int) -> Request?
    ) async throws -> [(pageIndex: Int, request: Request)] {
        var requests: [Int: Request] = [:]
        try await Self.forEachPage(indices, atOnce: Self.concurrentPages) { i in
            let (page, image) = try self.preparePage(
                i, pdf: pdf, options: options, engine: engine
            )
            return (page, image.flatMap { request($0, i) })
        } each: { (page: PendingPageOCR, request: Request?) in
            pendingByIndex[page.pageIndex] = page
            requests[page.pageIndex] = request
            progress?(Progress(
                totalPages: totalPages,
                completedPages: pendingByIndex.count,
                currentPageMeanConfidence: 1.0
            ))
        }
        let ordered = requests.sorted { $0.key < $1.key }
        let granted = await budget.reserve(estimate, count: ordered.count)
        for (i, _) in ordered.dropFirst(granted) {
            pendingByIndex[i]?.pageOCRStatus = .budgetExhausted
        }
        Self.batchLog(
            "\(indices.count) pages prepared, \(ordered.count) need reading, "
                + "\(granted) within the spending limit",
            to: debugLogURL
        )
        guard granted > 0 else { return [] }
        // The queue shows a spinner while the batch runs.
        progress?(Progress(
            totalPages: totalPages,
            completedPages: pendingByIndex.count,
            currentPageMeanConfidence: 1.0,
            phase: .batchWaiting
        ))
        return ordered.prefix(granted).map { ($0.key, $0.value) }
    }

    /// Reads pages with Anthropic's Message Batches API.
    func dispatchPageOCRViaBatch(
        freshIndices: [Int],
        pdf: LoadedPDF,
        options: Options,
        pageEngine: ClaudePageOCREngine,
        apiKey: String,
        progress: ProgressHandler?,
        totalPages: Int,
        debugLogURL: URL?,
        pendingByIndex: inout [Int: PendingPageOCR]
    ) async throws {
        let languages = options.languages
        let requests = try await prepareBatch(
            freshIndices, pdf: pdf, options: options, engine: pageEngine,
            budget: pageEngine.budget,
            estimate: CostEstimator.costPerPage(pageEngine.model) / 2,
            totalPages: totalPages, progress: progress,
            debugLogURL: debugLogURL, pendingByIndex: &pendingByIndex
        ) { image, _ in
            pageEngine.buildBatchRequest(pageImage: image, languages: languages)
        }
        guard !requests.isEmpty else { return }

        // The API takes at most 256 MB per batch, which a long scanned
        // book passes (277 pages came to about 295 MB). 180 MB leaves
        // room for the JSON around the images.
        let chunks = Self.chunkBatchRequestsBySize(
            requests.map {
                AnthropicBatchSubmitRequest.Request(
                    customId: String(format: "page-%05d", $0.pageIndex),
                    params: $0.request
                )
            },
            maxBodyBytes: 180_000_000
        )
        let client = AnthropicBatchAPIClient(
            apiKeyProvider: { apiKey }, debugLogURL: debugLogURL
        )
        let outcomes = await withTaskGroup(of: ChunkOutcome.self) { group in
            for chunk in chunks {
                group.addTask {
                    await Self.runChunk(
                        chunk, client: client, debugLogURL: debugLogURL
                    )
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }

        var answered: Set<Int> = []
        for outcome in outcomes {
            guard case .success(let lines) = outcome else {
                if case .failed(let ids, let reason) = outcome {
                    Self.batchLog(
                        "chunk of \(ids.count) pages failed: \(reason)",
                        to: debugLogURL
                    )
                }
                continue
            }
            for line in lines {
                guard let i = Self.pageIndexFromCustomId(line.customId),
                      pendingByIndex[i] != nil else { continue }
                answered.insert(i)
                var status = ProviderStatus.apiError
                var detail = ""
                switch line.result {
                case .succeeded(let message):
                    await pageEngine.settleBatchPage(message.usage)
                    let outcome = pageEngine.parseBatchMessageOutcome(
                        message, pageIndex: i
                    )
                    status = outcome.result == nil ? outcome.status : .succeeded
                    pendingByIndex[i]?.blocks = outcome.result?.blocks ?? []
                    pendingByIndex[i]?.footnotes = outcome.result?.footnotes ?? []
                case .refused(let message):
                    await pageEngine.settleBatchPage(message.usage)
                    status = .refused
                case .errored(let message): detail = message
                case .canceled: detail = "canceled"
                case .expired: detail = "expired"
                }
                pendingByIndex[i]?.pageOCRStatus = status
                if status != .succeeded {
                    Self.batchLog("page \(i): \(status) \(detail)", to: debugLogURL)
                }
            }
        }
        Self.logUnanswered(
            requests.map(\.pageIndex), answered: answered, to: debugLogURL
        )
        progress?(Progress(
            totalPages: totalPages,
            completedPages: pendingByIndex.count,
            currentPageMeanConfidence: 1.0
        ))
    }

    private static func logUnanswered(
        _ sent: [Int], answered: Set<Int>, to url: URL?
    ) {
        let missing = sent.filter { !answered.contains($0) }
        batchLog(
            "\(answered.count) of \(sent.count) pages answered"
                + (missing.isEmpty ? "" : ", no answer for \(missing)"),
            to: url
        )
    }

    /// `"page-00042"` → `42`. Returns nil if the custom_id
    /// isn't in our format (defensive — we always produce
    /// matching ids on submit).
    static func pageIndexFromCustomId(_ customId: String) -> Int? {
        guard customId.hasPrefix("page-") else { return nil }
        return Int(customId.dropFirst("page-".count))
    }

    // MARK: - Sub-batch chunking (Anthropic 256 MB cap)

    /// Outcome of one chunk's submit → await → fetch pipeline.
    enum ChunkOutcome: Sendable {
        case success([AnthropicBatchResultLine])
        case failed(customIds: [String], reason: String)
    }

    /// Greedy bin-packing partitioner. Iterates `requests` in input
    /// order; each chunk accumulates requests until adding the next
    /// would exceed `maxBodyBytes`, then opens a new chunk. A single
    /// oversized request (larger than the cap on its own) gets its
    /// own chunk regardless — Anthropic will reject it, but that's
    /// strictly better than refusing to submit anything.
    ///
    /// Size estimate per request = sum of base64-encoded image
    /// payloads + a small per-request constant for JSON envelope +
    /// prompt + metadata. Base64 strings dominate the body weight
    /// (the user's failed Habermas batch was ~95% image data), so
    /// the estimate is accurate to within a percent or two.
    static func chunkBatchRequestsBySize(
        _ requests: [AnthropicBatchSubmitRequest.Request],
        maxBodyBytes: Int
    ) -> [[AnthropicBatchSubmitRequest.Request]] {
        var chunks: [[AnthropicBatchSubmitRequest.Request]] = []
        var current: [AnthropicBatchSubmitRequest.Request] = []
        var currentBytes = 0
        for request in requests {
            let size = estimateRequestBodyBytes(request)
            if !current.isEmpty,
               currentBytes + size > maxBodyBytes {
                chunks.append(current)
                current = []
                currentBytes = 0
            }
            current.append(request)
            currentBytes += size
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// Per-request size estimate. Sums base64 character counts
    /// across every image block in every message; adds 8 KB for
    /// the JSON envelope (system prompt + structured-output
    /// schema + per-block metadata).
    private static func estimateRequestBodyBytes(
        _ request: AnthropicBatchSubmitRequest.Request
    ) -> Int {
        var bytes = 8_192
        for message in request.params.messages {
            if case .blocks(let blocks) = message.content {
                for block in blocks {
                    if case .image(_, let data, _) = block {
                        bytes += data.utf8.count
                    } else if case .text(let s, _) = block {
                        bytes += s.utf8.count
                    }
                }
            }
        }
        return bytes
    }

    /// One chunk's submit → await → fetch cycle. Wraps each step
    /// in a do/catch so a thrown error converts to a `.failed`
    /// outcome carrying the chunk's custom_ids, and the other chunks
    /// still count.
    static func runChunk(
        _ chunk: [AnthropicBatchSubmitRequest.Request],
        client: AnthropicBatchAPIClient,
        debugLogURL: URL?
    ) async -> ChunkOutcome {
        let customIds = chunk.map(\.customId)
        let submitted: AnthropicBatchSubmitResponse
        do {
            submitted = try await client.submit(
                AnthropicBatchSubmitRequest(requests: chunk)
            )
        } catch {
            return .failed(customIds: customIds, reason: "submit: \(error)")
        }
        let final: AnthropicBatchStatusResponse
        do {
            final = try await client.awaitCompletion(batchId: submitted.id)
        } catch {
            return .failed(customIds: customIds, reason: "awaitCompletion: \(error)")
        }
        guard let resultsURL = final.resultsUrl else {
            return .failed(customIds: customIds, reason: "no results_url")
        }
        do {
            let lines = try await client.fetchResults(from: resultsURL)
            Self.batchLog(
                "chunk \(submitted.id) returned \(lines.count) results",
                to: debugLogURL
            )
            return .success(lines)
        } catch {
            return .failed(customIds: customIds, reason: "fetchResults: \(error)")
        }
    }

    /// Adds a line to a batch's debug log. Does nothing without a URL.
    private static func batchLog(_ message: String, to url: URL?) {
        guard let url else { return }
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] [dispatch] \(message)\n"
        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Reads on this Mac every page a batch left without text: past the
    /// spending limit, refused, or lost to a failed upload, submission or
    /// download. Pages whose own text was used are left alone.
    func readPagesLeftByBatch(
        pdf: LoadedPDF,
        options: Options,
        debugLogURL: URL?,
        pendingByIndex: inout [Int: PendingPageOCR]
    ) async throws {
        let left = pendingByIndex.values.filter {
            !$0.wasRead && $0.pageOCRStatus != .skippedTrustRouted
                && $0.blocks.isEmpty
        }.map(\.pageIndex).sorted()
        guard !left.isEmpty else { return }
        Self.batchLog("reading on this Mac: \(left)", to: debugLogURL)
        let renderer = PDFRenderer(dpi: options.dpi)
        for i in left {
            try Task.checkCancellation()
            guard var page = pendingByIndex[i],
                  let image = try? renderer.renderPage(at: i, of: pdf)
            else { continue }
            try await readLocally(&page, image: image, options: options)
            pendingByIndex[i] = page
        }
    }

    /// Reads pages with Google's Batch API. The pages go up as one JSONL
    /// file, because requests with images pass the 20 MB limit for
    /// sending them inline.
    func dispatchGeminiPageOCRViaBatch(
        freshIndices: [Int],
        pdf: LoadedPDF,
        options: Options,
        pageEngine: GeminiPageOCREngine,
        apiKey: String,
        progress: ProgressHandler?,
        totalPages: Int,
        debugLogURL: URL?,
        pendingByIndex: inout [Int: PendingPageOCR]
    ) async throws {
        let languages = options.languages
        let requests = try await prepareBatch(
            freshIndices, pdf: pdf, options: options, engine: pageEngine,
            budget: pageEngine.budget,
            estimate: CostEstimator.costPerPage(
                CloudModel(rawValue: pageEngine.model)
            ) / 2,
            totalPages: totalPages, progress: progress,
            debugLogURL: debugLogURL, pendingByIndex: &pendingByIndex
        ) { image, i in
            pageEngine.buildBatchEntryData(
                pageImage: image, languages: languages, pageIndex: i
            )
        }
        guard !requests.isEmpty else { return }
        var jsonl = Data()
        for (_, line) in requests {
            jsonl.append(line)
            jsonl.append(0x0A)
        }

        let client = GeminiBatchAPIClient(
            apiKeyProvider: { apiKey }, debugLogURL: debugLogURL
        )
        // Google deletes the files by itself after a while, so a failed
        // delete does no harm.
        var files: [String] = []
        let results: [GeminiBatchResultLine]
        do {
            let input = try await client.uploadJSONL(
                jsonl, displayName: "humanist-batch-input.jsonl"
            )
            files.append(input)
            let submitted = try await client.submit(
                model: pageEngine.model,
                request: GeminiBatchSubmitRequest(
                    displayName: "humanist-page-batch", inputFileName: input
                )
            )
            let final = try await client.awaitCompletion(name: submitted.name)
            if final.state == .succeeded, let output = final.resultsFileName {
                files.append(output)
                results = try await client.fetchResults(fileName: output)
            } else {
                Self.batchLog(
                    "ended as \(final.state.rawValue): \(final.errorMessage ?? "no message")",
                    to: debugLogURL
                )
                results = []
            }
        } catch {
            Self.batchLog("failed: \(error)", to: debugLogURL)
            results = []
        }

        var answered: Set<Int> = []
        for line in results {
            guard let i = Self.pageIndexFromCustomId(line.key),
                  pendingByIndex[i] != nil else { continue }
            answered.insert(i)
            var status = ProviderStatus.apiError
            var detail = ""
            switch line.result {
            case .succeeded(let raw):
                let outcome = await pageEngine.parseBatchResponseOutcome(
                    rawJSON: raw, pageIndex: i
                )
                status = outcome.result == nil ? outcome.status : .succeeded
                pendingByIndex[i]?.blocks = outcome.result?.blocks ?? []
                pendingByIndex[i]?.footnotes = outcome.result?.footnotes ?? []
            case .errored(let message): detail = message
            }
            pendingByIndex[i]?.pageOCRStatus = status
            if status != .succeeded {
                Self.batchLog("page \(i): \(status) \(detail)", to: debugLogURL)
            }
        }
        Self.logUnanswered(
            requests.map(\.pageIndex), answered: answered, to: debugLogURL
        )
        for file in files { try? await client.deleteFile(name: file) }
        progress?(Progress(
            totalPages: totalPages,
            completedPages: pendingByIndex.count,
            currentPageMeanConfidence: 1.0
        ))
    }

    // MARK: - Debug files

    /// Save a CGImage as PNG to the given URL. Used by the debug-log
    /// path so we can visually inspect what Vision was actually fed.
    /// Silently no-ops on failure — debug aid, not load-bearing.
    static func savePNG(_ image: CGImage, to url: URL) {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1, nil
        ) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        _ = CGImageDestinationFinalize(dest)
    }

    /// Dump the chapter-promotion + chapter-split decision summary
    /// to `chapters.txt` in the debug staging dir. Sits next to the
    /// existing `log.txt` (reflow / observation-level) and
    /// `claude-pages.txt` (raw Sonnet XHTML). The three together
    /// give a full forensic trail from page observations → final
    /// chapter shape.
    static func writeChapterDecisionLog(
        promoter: ChapterHeadingPromoter.Diagnostics,
        splitter: ChapterSplitter.Diagnostics,
        tocDriven: TOCDrivenSplitter.Diagnostics?,
        outline: PDFOutlineSplitter.Diagnostics?,
        chapters: [Chapter],
        to url: URL
    ) throws {
        var out = "Chapter shape decision log\n"
        out += "==========================\n\n"

        out += "PROMOTER (pattern-based pre-splitter pass)\n"
        out += "paragraphs scanned: \(promoter.paragraphsScanned)\n"
        out += "promotions: \(promoter.promotions.count)\n"
        if promoter.promotions.isEmpty {
            out += "  (no chapter-marker paragraphs matched)\n"
        } else {
            for p in promoter.promotions {
                if let fused = p.fusedTitle {
                    out += "  + \(p.marker) ⇒ '\(p.headingText)' (fused: '\(fused)')\n"
                } else {
                    out += "  + \(p.marker) ⇒ '\(p.headingText)'\n"
                }
            }
        }
        out += "\n"

        if let outline {
            out += "SPLITTER (PDF outline path)\n"
            out += "outline entries: \(outline.entriesSeen)\n"
            out += "resolved to block index: \(outline.resolvedEntries)\n"
            out += "unresolved: \(outline.unresolvedEntries)\n\n"
            out += "FINAL CHAPTERS (\(chapters.count))\n"
            for (i, ch) in chapters.enumerated() {
                let title = ch.title ?? "(untitled)"
                out += "  \(i + 1). \(title) — \(ch.blocks.count) blocks\n"
            }
            try out.write(to: url, atomically: true, encoding: .utf8)
            return
        }

        if let toc = tocDriven {
            out += "SPLITTER (TOC-driven path, strategy: \(toc.matchStrategy.rawValue))\n"
            out += "entries seen: \(toc.entriesSeen)\n"
            out += "arabic entries: \(toc.arabicEntries)\n"
            switch toc.matchStrategy {
            case .titleMatch:
                out += "boundaries: matched by heading text (offset learning skipped)\n"
            case .pageOffset:
                if let offset = toc.inferredOffset {
                    out += "inferred offset: \(offset) (pdf_index = display_page + \(offset) - 1)\n"
                } else {
                    out += "inferred offset: (offset learning failed)\n"
                }
            }
            out += "resolved to block index: \(toc.resolvedEntries)\n"
            out += "unresolved: \(toc.unresolvedEntries)\n\n"
            out += "FINAL CHAPTERS (\(chapters.count))\n"
            for (i, ch) in chapters.enumerated() {
                let title = ch.title ?? "(untitled)"
                out += "  \(i + 1). \(title) — \(ch.blocks.count) blocks\n"
            }
            try out.write(to: url, atomically: true, encoding: .utf8)
            return
        }

        out += "SPLITTER\n"
        out += "headings seen: \(splitter.headingsSeen)\n"
        if !splitter.headingCountsByLevel.isEmpty {
            let levels = splitter.headingCountsByLevel.keys.sorted()
            let summary = levels.map { lvl in
                "H\(lvl)=\(splitter.headingCountsByLevel[lvl] ?? 0)"
            }.joined(separator: " ")
            out += "by level: \(summary)\n"
        }
        out += "detected chapter level: H\(splitter.detectedChapterLevel)\n"
        if let from = splitter.levelOverriddenFrom {
            out += "(ratio override fired: first-pass picked H\(from), promoted to H\(splitter.detectedChapterLevel))\n"
        }
        out += "eligible breaks: \(splitter.eligibleBreakCount)\n"
        out += "degenerate fallback used: \(splitter.degenerateFallbackUsed ? "yes" : "no")\n"
        if !splitter.filtered.isEmpty {
            out += "filtered headings (\(splitter.filtered.count)):\n"
            var byReason: [ChapterSplitter.Diagnostics.FilterReason: [ChapterSplitter.Diagnostics.Filtered]] = [:]
            for f in splitter.filtered {
                byReason[f.reason, default: []].append(f)
            }
            for reason in [
                ChapterSplitter.Diagnostics.FilterReason.runningHead,
                .tooShort, .startsLowercase, .midSentenceTerminator
            ] {
                guard let items = byReason[reason], !items.isEmpty else { continue }
                out += "  [\(reason.rawValue)] \(items.count)\n"
                for item in items.prefix(10) {
                    let preview = String(item.text.prefix(80))
                    out += "    - H\(item.level): \(preview)\n"
                }
                if items.count > 10 {
                    out += "    ... and \(items.count - 10) more\n"
                }
            }
        }
        out += "\n"

        out += "FINAL CHAPTERS (\(chapters.count))\n"
        for (i, ch) in chapters.enumerated() {
            let title = ch.title ?? "(untitled)"
            out += "  \(i + 1). \(title) — \(ch.blocks.count) blocks\n"
        }

        try out.write(to: url, atomically: true, encoding: .utf8)
    }

    static func writeClaudePageResponses(
        _ responses: [ClaudePageOCREngine.CapturedResponse],
        to url: URL
    ) throws {
        // Bucket every response into a single status tag for the
        // header summary. Sentinel-only raw bodies start with "["
        // (e.g. "[REFUSED]", "[REFUSED: SAFETY]", "[EMPTY]",
        // "[FINISH: …]", "[API ERROR…]"); everything else is a
        // model-produced XHTML body.
        var refused: [Int] = []
        var empty: [Int] = []
        var apiError: [Int] = []
        var succeeded = 0
        for r in responses {
            let raw = r.rawXHTML.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.hasPrefix("[REFUSED") {
                refused.append(r.pageIndex)
            } else if raw.hasPrefix("[EMPTY") || raw.hasPrefix("[FINISH") {
                empty.append(r.pageIndex)
            } else if raw.hasPrefix("[API ERROR")
                || raw.hasPrefix("[SEND FAILED")
                || raw.hasPrefix("[DECODE FAILED") {
                apiError.append(r.pageIndex)
            } else {
                succeeded += 1
            }
        }
        refused.sort()
        empty.sort()
        apiError.sort()

        let total = max(1, responses.count)
        let refusalPct = Double(refused.count) / Double(total) * 100
        var out = "Page-OCR raw responses\n"
        out += "======================\n"
        out += "pages captured:  \(responses.count)\n"
        out += "succeeded:       \(succeeded)\n"
        out += String(format: "refused:         %d (%.1f%%)\n",
                      refused.count, refusalPct)
        out += "empty:           \(empty.count)\n"
        out += "api-error:       \(apiError.count)\n"
        out += "parsed-empty:    \(responses.filter(\.parsedBlocksEmpty).count)\n"
        if !refused.isEmpty {
            let preview = refused.prefix(50)
                .map { String($0) }
                .joined(separator: ", ")
            out += "refused pages:   \(preview)"
            if refused.count > 50 {
                out += " (+ \(refused.count - 50) more)"
            }
            out += "\n"
        }
        out += "\n"
        for r in responses.sorted(by: { $0.pageIndex < $1.pageIndex }) {
            let emptyTag = r.parsedBlocksEmpty ? " (parsed-empty: yes)" : ""
            out += "--- page \(r.pageIndex)\(emptyTag) ---\n"
            out += r.rawXHTML
            if !r.rawXHTML.hasSuffix("\n") { out += "\n" }
            out += "\n"
        }
        try out.write(to: url, atomically: true, encoding: .utf8)
    }
}
