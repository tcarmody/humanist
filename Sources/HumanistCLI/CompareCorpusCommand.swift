import Foundation
import ArgumentParser
import AI
import Document
import EPUB
import PDFIngest
import Pipeline

/// `humanist-cli compare-corpus <dir>` — walk a directory of paired
/// PDFs + reference EPUBs (publisher-edited; e.g. an O'Reilly PDF
/// next to the matching O'Reilly EPUB), convert each PDF through
/// the full conversion pipeline, and diff the result against the
/// reference. Emits a per-book + aggregate quality report that
/// surfaces regressions before tagging a release.
///
/// `--mode` scores one or more OCR engines side by side on the same
/// pages, read as images. Modes that call a paid API run only when
/// `--max-cost` is set.
///
/// Pairing is by filename stem with version-suffix stripping —
/// `low-codeai_V4.pdf` matches `low-codeai.epub`. Unpaired files
/// are listed in the report and skipped.
///
/// The corpus harness is intentionally local-only — these are
/// usually copyrighted publisher EPUBs that can't ship in the
/// repo or with the app. The `--dir` argument is required so the
/// developer always picks the path explicitly.
struct CompareCorpusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "compare-corpus",
        abstract: "Convert every PDF in a folder and score the text against matching reference EPUBs or text files."
    )

    @Option(name: [.short, .customLong("dir")],
            help: "Corpus directory. PDFs are paired with an EPUB (or docx, rtf, html, md, txt) of the same name.")
    var directory: String

    @Option(name: .long, help: "Convert at most N PDFs (alphabetical). Useful for iteration on metric tuning.")
    var limit: Int?

    @Option(name: .long, help: "Keep converted output EPUBs in this directory for inspection.")
    var keepOutput: String?

    @Flag(name: .long, help: "Force Private mode: skip every Cloud feature.")
    var `private`: Bool = false

    @Option(name: [.customLong("api-key-env")],
            help: "Environment variable holding the Anthropic API key (default ANTHROPIC_API_KEY).")
    var apiKeyEnv: String = "ANTHROPIC_API_KEY"

    @Flag(name: .long, help: "Emit machine-readable JSON instead of the text table.")
    var json: Bool = false

    @Option(name: .customLong("mode"), parsing: .upToNextOption,
            help: ArgumentHelp(
                "OCR mode(s) to score side by side; repeat or comma-separate. Pages are read as images, ignoring any text layer. Omit to convert once with your saved app settings.",
                discussion: "Modes: \(OCRBenchmarkMode.allCases.map(\.rawValue).joined(separator: ", "))"
            ))
    var modes: [String] = []

    @Option(name: .long, help: "Score only these pages of each book, as one range (1-based, e.g. \"50-59\").")
    var pages: String?

    @Option(name: .long, help: "Score only this many consecutive pages, taken from the middle of each book.")
    var samplePages: Int?

    @Option(name: .long, help: "Most you are willing to spend on paid modes, in USD. Without it, paid runs only print an estimate.")
    var maxCost: Double?

    @Option(name: [.short, .customLong("language")], parsing: .upToNextOption,
            help: "Language code(s) for OCR (BCP-47, e.g. en, grc, la).")
    var languages: [String] = ["en"]

    @Option(name: .long, help: "Environment variable holding the Gemini API key.")
    var geminiKeyEnv: String = "GEMINI_API_KEY"

    @Option(name: .customLong("landingai-key-env"), help: "Environment variable holding the LandingAI API key.")
    var landingAIKeyEnv: String = "VISION_AGENT_API_KEY"

    func validate() throws {
        if pages != nil, samplePages != nil {
            throw ValidationError("Use either --pages or --sample-pages, not both.")
        }
        if let pages, PageRangeParser.parse(pages).count != 1 {
            throw ValidationError("--pages takes one range, e.g. 50-59.")
        }
        if let samplePages, samplePages < 1 {
            throw ValidationError("--sample-pages must be at least 1.")
        }
        if let maxCost, maxCost < 0 {
            throw ValidationError("--max-cost can't be negative.")
        }
        if self.private, try parsedModes().contains(where: { $0.requiredKey != nil }) {
            throw ValidationError("--private can't be combined with a cloud --mode.")
        }
    }

    // MARK: - Run

    /// One PDF with a reference to score it against.
    private struct Book {
        var stem: String
        var pdf: URL
        var reference: URL
        /// Zero-based pages to convert.
        var pages: Range<Int>
        var isSample: Bool
    }

    /// One book converted one way.
    private struct Conversion {
        var mode: String
        var epub: URL
        var words: [String]
        var stats: ConversionStats
    }

    private struct Row {
        var stem: String
        var mode: String
        var accuracy: TextAccuracy
        /// Heading, paragraph and tag counts. Nil for page samples,
        /// where they can't be compared with a whole reference book.
        var structure: CorpusComparison?
        var stats: ConversionStats
    }

    func run() async throws {
        let modes = try parsedModes()
        let (books, orphans) = try findBooks()

        let keys = try readKeys(for: modes)
        guard try spendingAllowed(modes: modes, books: books) else { return }

        let files = FileManager.default
        let workDir = files.temporaryDirectory
            .appendingPathComponent("humanist-corpus-\(UUID().uuidString)")
        try files.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: workDir) }
        let outputDir = keepOutput.map {
            URL(fileURLWithPath: $0).standardizedFileURL
        } ?? workDir
        try files.createDirectory(at: outputDir, withIntermediateDirectories: true)

        var rows: [Row] = []
        var failures: [String] = []
        var spent = 0.0
        for (index, book) in books.enumerated() {
            Self.log("[\(index + 1)/\(books.count)] \(book.pdf.lastPathComponent)")
            do {
                let referenceEPUB = try Self.epub(forReference: book.reference, in: workDir)
                let referenceWords = try ComparableText.words(inEPUB: referenceEPUB)

                // Work on a copy per mode. The pipeline resumes from files
                // it leaves beside the PDF, so a shared input could hand
                // one mode another mode's pages.
                var conversions: [Conversion] = []
                let runs: [OCRBenchmarkMode?] = modes.isEmpty ? [nil] : modes
                for mode in runs {
                    let name = mode?.rawValue ?? "app settings"
                    let estimate = (mode?.estimatedCostPerPage ?? 0) * Double(book.pages.count)
                    if estimate > 0, let maxCost, spent + estimate > maxCost {
                        failures.append("\(book.stem), \(name): skipped, would pass --max-cost")
                        Self.log("  \(name): skipped, would pass --max-cost")
                        continue
                    }
                    do {
                        let done = try await convert(
                            book, mode: mode, keys: keys,
                            workDir: workDir, outputDir: outputDir
                        )
                        spent += done.stats.estimatedCostUSD
                        conversions.append(done)
                        Self.log(String(
                            format: "  \(name): %d words, %.0f s, ~$%.3f",
                            done.words.count, done.stats.elapsed,
                            done.stats.estimatedCostUSD
                        ))
                    } catch {
                        // Pages may have been billed before the failure.
                        spent += estimate
                        failures.append("\(book.stem), \(name): \(error.localizedDescription)")
                        Self.log("  \(name): failed, \(error.localizedDescription)")
                    }
                }

                var expected = referenceWords
                if book.isSample {
                    let readings = [Self.textLayer(of: book)] + conversions.map(\.words)
                    guard let range = TextAccuracyScorer.sharedRange(
                        of: readings, in: referenceWords
                    ) else {
                        failures.append("\(book.stem): couldn't find these pages in the reference")
                        Self.log("  couldn't find these pages in the reference")
                        continue
                    }
                    expected = Array(referenceWords[range])
                }
                for conversion in conversions {
                    rows.append(Row(
                        stem: book.stem,
                        mode: conversion.mode,
                        accuracy: TextAccuracyScorer.score(
                            actual: conversion.words, reference: expected
                        ),
                        structure: book.isSample ? nil : CorpusComparison(
                            bookStem: book.stem,
                            actual: try CorpusMetricsExtractor.extract(from: conversion.epub),
                            reference: try CorpusMetricsExtractor.extract(from: referenceEPUB)
                        ),
                        stats: conversion.stats
                    ))
                }
            } catch {
                failures.append("\(book.stem): \(error.localizedDescription)")
                Self.log("  failed, \(error.localizedDescription)")
            }
        }

        print(json
            ? Self.jsonReport(rows: rows, orphans: orphans, failures: failures)
            : Self.textReport(rows: rows, orphans: orphans, failures: failures))
    }

    // MARK: - Setup

    private func parsedModes() throws -> [OCRBenchmarkMode] {
        var out: [OCRBenchmarkMode] = []
        for name in modes.flatMap({ $0.split(separator: ",") }) {
            let name = name.trimmingCharacters(in: .whitespaces)
            guard let mode = OCRBenchmarkMode(rawValue: name) else {
                throw ValidationError(
                    "Unknown mode: \(name). Valid: "
                    + OCRBenchmarkMode.allCases.map(\.rawValue).joined(separator: ", ")
                )
            }
            if !out.contains(mode) { out.append(mode) }
        }
        return out
    }

    /// Pair every PDF with a reference of the same name, and pick the
    /// pages to score. Returns the PDFs that have no reference too.
    private func findBooks() throws -> (books: [Book], orphans: [String]) {
        let root = URL(fileURLWithPath: directory).standardizedFileURL
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw ValidationError("Corpus directory not found: \(directory)")
        }
        // iCloud-safe enumeration. `FileManager.skipsHiddenFiles` on
        // iCloud Drive paths returns empty arrays because the
        // parent's dot-prefixed metadata + iCloud xattrs trip a
        // bug in FileManager's hidden-file filter — see
        // `feedback_filemanager_icloud_skips_hidden.md`. Pass
        // `[]` and filter by extension manually.
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: []
            )
        } catch {
            throw ValidationError(
                "Couldn't enumerate corpus directory: \(error.localizedDescription)"
            )
        }
        var pdfs = entries
            .filter { $0.pathExtension.lowercased() == "pdf" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !pdfs.isEmpty else {
            throw ValidationError("No PDFs found in corpus directory: \(root.path)")
        }
        if let limit, limit > 0 { pdfs = Array(pdfs.prefix(limit)) }

        // An EPUB wins over a plain-text reference of the same name.
        var references: [String: URL] = [:]
        for type in Self.referenceTypes.reversed() {
            for entry in entries where entry.pathExtension.lowercased() == type {
                references[Self.normalizedStem(of: entry)] = entry
            }
        }

        var books: [Book] = []
        var orphans: [String] = []
        for pdf in pdfs {
            let stem = Self.normalizedStem(of: pdf)
            guard let reference = references[stem] else {
                orphans.append(pdf.lastPathComponent)
                continue
            }
            let count = try PDFLoader().load(pdf).pageCount
            var range = 0..<count
            if let pages, let chosen = PageRangeParser.parse(pages).first {
                guard chosen.upperBound < count else {
                    throw ValidationError(
                        "--pages \(pages) is outside \(pdf.lastPathComponent), which has \(count) pages."
                    )
                }
                range = Range(chosen)
            } else if let samplePages, samplePages < count {
                let start = (count - samplePages) / 2
                range = start..<(start + samplePages)
            }
            books.append(Book(
                stem: stem, pdf: pdf, reference: reference,
                pages: range, isSample: range.count < count
            ))
        }
        return (books, orphans)
    }

    /// Hand-corrected references can be any text format the app imports.
    private static let referenceTypes = [
        "epub", "docx", "rtf", "html", "md", "txt",
    ]

    private func readKeys(
        for modes: [OCRBenchmarkMode]
    ) throws -> [OCRBenchmarkMode.Key: String] {
        let variables: [OCRBenchmarkMode.Key: String] = [
            .anthropic: apiKeyEnv, .gemini: geminiKeyEnv,
            .landingAI: landingAIKeyEnv,
        ]
        let environment = ProcessInfo.processInfo.environment
        let keys = variables.compactMapValues { name in
            environment[name].flatMap { $0.isEmpty ? nil : $0 }
        }
        // Estimates need no keys.
        guard maxCost != nil else { return keys }
        for mode in modes {
            if let key = mode.requiredKey, keys[key] == nil {
                throw ValidationError(
                    "Mode \(mode.rawValue) needs an API key in \(variables[key] ?? "")."
                )
            }
        }
        return keys
    }

    /// Paid modes run only within a limit the user has set.
    private func spendingAllowed(
        modes: [OCRBenchmarkMode], books: [Book]
    ) throws -> Bool {
        let pageCount = books.reduce(0) { $0 + $1.pages.count }
        let paid = modes.filter { $0.requiredKey != nil }
        guard !paid.isEmpty else { return true }
        var total = 0.0
        Self.log("Estimated API cost for \(pageCount) pages from \(books.count) books:")
        for mode in paid {
            let cost = mode.estimatedCostPerPage * Double(pageCount)
            total += cost
            Self.log(String(format: "  \(mode.rawValue): ~$%.2f", cost))
        }
        guard let maxCost else {
            Self.log(String(
                format: "Total ~$%.2f. Nothing was run. Add --max-cost to go ahead.", total
            ))
            return false
        }
        guard total <= maxCost else {
            throw ValidationError(String(
                format: "The estimate, ~$%.2f, is above --max-cost %.2f. Use fewer pages or modes, or raise the limit.",
                total, maxCost
            ))
        }
        return true
    }

    private static func epub(
        forReference reference: URL, in workDir: URL
    ) throws -> URL {
        guard reference.pathExtension.lowercased() != "epub" else { return reference }
        let url = workDir.appendingPathComponent("reference-\(UUID().uuidString).epub")
        try EPUBBuilder().write(
            book: DocumentIngest().ingest(from: reference),
            sourcePDFURL: reference, to: url
        )
        return url
    }

    /// The PDF's own text for the sampled pages. Only used to find those
    /// pages in the reference, never as OCR output.
    private static func textLayer(of book: Book) -> [String] {
        guard let pdf = try? PDFLoader().load(book.pdf) else { return [] }
        return book.pages.flatMap { index in
            ComparableText.words(in: pdf.document.page(at: index)?.string ?? "")
        }
    }

    private static func log(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    // MARK: - Stem matching

    /// Strip filename of common version suffixes (`_V4`, `_V2`,
    /// `_secondedition_V4`) so an O'Reilly EPUB and the PDF that
    /// represents the same edition pair correctly even when the
    /// PDF stem carries a version tag that the EPUB stem doesn't.
    /// Pure-text helper; exposed `internal` so tests can pin it.
    static func normalizedStem(of url: URL) -> String {
        var stem = url.deletingPathExtension().lastPathComponent
        stem = stem.lowercased()
        // Drop trailing `_V<digits>` segments — common in
        // publisher review PDFs.
        let trailingVersion = try? NSRegularExpression(
            pattern: "_v\\d+$", options: []
        )
        if let regex = trailingVersion {
            let ns = stem as NSString
            stem = regex.stringByReplacingMatches(
                in: stem,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            )
        }
        return stem
    }

    // MARK: - Conversion

    private func convert(
        _ book: Book,
        mode: OCRBenchmarkMode?,
        keys: [OCRBenchmarkMode.Key: String],
        workDir: URL,
        outputDir: URL
    ) async throws -> Conversion {
        let name = mode.map { "\(book.stem).\($0.rawValue)" } ?? book.stem
        let output = outputDir.appendingPathComponent("\(name).epub")
        let input = workDir.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: input) }

        let options: PDFToEPUBPipeline.Options
        let pdf: URL
        if let mode {
            try PDFImageCopy.write(pages: book.pages, of: book.pdf, to: input)
            pdf = input
            options = mode.options(
                languages: languages.map { BCP47($0) },
                keys: keys, pageCount: book.pages.count
            )
        } else {
            if book.isSample {
                let chunk = try PDFSplitter.split(
                    url: book.pdf, ranges: [ClosedRange(book.pages)]
                )
                try chunk[0].data.write(to: input)
                pdf = input
            } else {
                pdf = book.pdf
            }
            options = savedSettingsOptions()
        }
        let pipeline = mode?.makePipeline() ?? PDFToEPUBPipeline()
        let stats = try await pipeline.convert(
            pdfURL: pdf, outputURL: output, options: options, progress: nil
        )
        return Conversion(
            mode: mode?.rawValue ?? "app settings",
            epub: output,
            words: try ComparableText.words(inEPUB: output),
            stats: stats
        )
    }

    /// The user's saved AI settings, so features they've enabled in the
    /// app apply here too. `--private` turns every cloud feature off.
    private func savedSettingsOptions() -> PDFToEPUBPipeline.Options {
        let stored = AISettingsStore().load()
        let cloudFeatures = self.private
            ? AISettings.CloudFeatures(
                hardRegionOCR: false,
                tableExtraction: false,
                postOCRCleanup: false,
                postOCRCleanupVisionMode: false,
                semanticClassification: false,
                tocParsing: false,
                metadataExtraction: false,
                coherencePass: false,
                adaptivePageRouting: true,
                useBatchAPI: false,
                parallelPageOCRConcurrency: 1
            )
            : stored.cloudFeatures
        return PDFToEPUBPipeline.Options(
            languages: languages.map { BCP47($0) },
            processingMode: self.private ? .privateLocal : stored.processingMode,
            cloudFeatures: cloudFeatures,
            anthropicAPIKeyProvider: { [apiKeyEnv] in
                ProcessInfo.processInfo.environment[apiKeyEnv]
            },
            emitSiblingTextOutputs: false
        )
    }

    // MARK: - Reporting

    private static func textReport(
        rows: [Row], orphans: [String], failures: [String]
    ) -> String {
        var out = ""
        if !rows.isEmpty {
            out += "\nText accuracy (lower is better, except order)\n"
            out += accuracyHeader
            for row in rows {
                out += accuracyLine(
                    row.stem, row.mode, row.accuracy, stats: [row.stats]
                )
            }
            let totals = pooled(rows)
            if !totals.isEmpty {
                out += String(repeating: "─", count: 118) + "\n"
                for total in totals {
                    out += accuracyLine(
                        "all (\(total.rows.count) books)", total.mode,
                        total.accuracy, stats: total.rows.map(\.stats)
                    )
                }
            }
            out += """

            CER / WER   wrong characters / words, as a share of the reference
            miss, extra words lost or added anywhere, ignoring order
            repeat      words in passages that appear too often
            order       passages in the right order (100% is perfect)
            fallbk      pages the chosen engine failed on, read on-device instead

            """
        }

        let structures = rows.filter { $0.structure != nil }
        for mode in modeNames(structures) {
            out += structureReport(
                structures.filter { $0.mode == mode }.compactMap(\.structure),
                mode: mode
            )
        }
        if !failures.isEmpty {
            out += "\nNot scored:\n"
            for failure in failures { out += "  • \(failure)\n" }
        }
        if !orphans.isEmpty {
            out += "\nPDFs with no matching reference:\n"
            for orphan in orphans { out += "  • \(orphan)\n" }
        }
        return out
    }

    /// Mode names in the order they ran.
    private static func modeNames(_ rows: [Row]) -> [String] {
        rows.reduce(into: []) { names, row in
            if !names.contains(row.mode) { names.append(row.mode) }
        }
    }

    /// Totals per mode, over the books every mode finished. A mode that
    /// failed on a hard book would otherwise look better for it.
    private static func pooled(
        _ rows: [Row]
    ) -> [(mode: String, accuracy: TextAccuracy, rows: [Row])] {
        let modes = modeNames(rows)
        let shared = Dictionary(grouping: rows, by: \.stem)
            .filter { $0.value.count == modes.count }
        guard shared.count > 1 else { return [] }
        return modes.map { mode in
            let chosen = rows.filter { $0.mode == mode && shared[$0.stem] != nil }
            return (mode, chosen.map(\.accuracy).reduce(TextAccuracy(), +), chosen)
        }
    }

    private static var accuracyHeader: String {
        let names = ["CER", "WER", "miss", "extra", "repeat", "order", "fallbk", "cost", "time"]
        return padRight("book", to: 30) + "  " + padRight("mode", to: 17)
            + names.map { padLeft($0, to: 7) }.joined() + "\n"
            + String(repeating: "─", count: 118) + "\n"
    }

    private static func accuracyLine(
        _ stem: String, _ mode: String,
        _ a: TextAccuracy, stats: [ConversionStats]
    ) -> String {
        func percent(_ value: Double?) -> String {
            value.map { String(format: "%.1f%%", $0 * 100) } ?? "—"
        }
        let fallback = stats.reduce(0) { $0 + fallbackPages($1) }
        let cells = [
            percent(a.characterErrorRate), percent(a.wordErrorRate),
            percent(a.missingWordRate), percent(a.extraWordRate),
            percent(a.repeatedWordRate), percent(a.readingOrderScore),
            "\(fallback)",
            String(format: "$%.2f", stats.reduce(0) { $0 + $1.estimatedCostUSD }),
            String(format: "%.0fs", stats.reduce(0) { $0 + $1.elapsed }),
        ]
        return padRight(stem, to: 30) + "  " + padRight(mode, to: 17)
            + cells.map { padLeft($0, to: 7) }.joined() + "\n"
    }

    private static func fallbackPages(_ stats: ConversionStats) -> Int {
        stats.pagesUsingVisionFallback + stats.pagesUsingTesseractFallback
    }

    private static func structureReport(
        _ books: [CorpusComparison], mode: String
    ) -> String {
        var out = "\nStructure, \(mode)\n"
        out += String(repeating: "─", count: 80) + "\n"
        out += padRight("book", to: 50)
            + "  " + padLeft("jacc", to: 5)
            + "  " + padLeft("char%", to: 5)
            + "  " + padLeft("Δpara", to: 6)
            + "  " + padLeft("Δcode", to: 6) + "\n"
        out += String(repeating: "─", count: 80) + "\n"
        for book in books {
            let characters = book.characterCountRatio.map {
                String(format: "%.0f", $0 * 100)
            } ?? "—"
            let code = book.actual.inlineCodeCount - book.reference.inlineCodeCount
            out += padRight(book.bookStem, to: 50)
                + "  " + padLeft(String(format: "%.2f", book.wordSetJaccard), to: 5)
                + "  " + padLeft(characters, to: 5)
                + "  " + padLeft(String(format: "%+d", book.paragraphDelta), to: 6)
                + "  " + padLeft(String(format: "%+d", code), to: 6) + "\n"
        }
        out += String(repeating: "─", count: 80) + "\n"
        let retained: [(String, KeyPath<CorpusMetrics, Int>)] = [
            ("<code>", \.inlineCodeCount), ("<pre>", \.preCount),
            ("callout", \.calloutCount),
            ("<em>", \.inlineEmCount), ("<strong>", \.inlineStrongCount),
        ]
        out += String(
            format: "  median Jaccard word similarity     %.2f\n",
            median(books.map(\.wordSetJaccard))
        )
        out += String(
            format: "  median character-count ratio       %.2f\n",
            median(books.compactMap(\.characterCountRatio))
        )
        for (tag, count) in retained {
            out += padRight("  mean \(tag) retention", to: 37)
                + String(format: "%.2f\n", mean(books.compactMap { $0.retention(count) }))
        }
        return out
    }

    private static func jsonReport(
        rows: [Row], orphans: [String], failures: [String]
    ) -> String {
        func accuracy(_ a: TextAccuracy) -> [String: Any] {
            let rates: [String: Double?] = [
                "cer": a.characterErrorRate, "wer": a.wordErrorRate,
                "missing_words": a.missingWordRate,
                "extra_words": a.extraWordRate,
                "repeated_words": a.repeatedWordRate,
                "reading_order": a.readingOrderScore,
            ]
            var out: [String: Any] = rates.compactMapValues { $0 }
            out["reference_words"] = a.referenceWords
            return out
        }
        let books: [[String: Any]] = rows.map { row in
            var out = accuracy(row.accuracy)
            out["book"] = row.stem
            out["mode"] = row.mode
            out["fallback_pages"] = fallbackPages(row.stats)
            out["cost_usd"] = row.stats.estimatedCostUSD
            out["seconds"] = row.stats.elapsed
            if let r = row.structure {
                out["jaccard"] = r.wordSetJaccard
                out["char_ratio"] = r.characterCountRatio ?? 0
                out["delta_paragraphs"] = r.paragraphDelta
                out["delta_figures"] = r.figureDelta
                out["delta_tables"] = r.tableDelta
                out["code_retention"] = r.retention(\.inlineCodeCount) ?? -1
                out["pre_retention"] = r.retention(\.preCount) ?? -1
                out["callout_retention"] = r.retention(\.calloutCount) ?? -1
                out["em_retention"] = r.retention(\.inlineEmCount) ?? -1
                out["strong_retention"] = r.retention(\.inlineStrongCount) ?? -1
            }
            return out
        }
        let totals: [[String: Any]] = pooled(rows).map { total in
            var out = accuracy(total.accuracy)
            out["mode"] = total.mode
            out["books"] = total.rows.count
            return out
        }
        let payload: [String: Any] = [
            "books": books, "totals": totals,
            "orphans": orphans, "failures": failures,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys]
        ), let s = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return s
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }

    private static func mean(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    /// Pad / truncate a Swift String to a fixed width. Used by the
    /// text report — Swift strings can't be passed to `String(format:)`
    /// `%s` specifiers (that takes a C string, and bridging is
    /// unsafe). Build the table by hand instead.
    static func padRight(_ s: String, to width: Int) -> String {
        if s.count >= width { return String(s.prefix(width)) }
        return s + String(repeating: " ", count: width - s.count)
    }

    static func padLeft(_ s: String, to width: Int) -> String {
        if s.count >= width { return String(s.prefix(width)) }
        return String(repeating: " ", count: width - s.count) + s
    }
}
