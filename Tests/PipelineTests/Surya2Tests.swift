import XCTest
import CoreGraphics
import Document
import OCR
@testable import Layout
@testable import Pipeline

final class Surya2Tests: XCTestCase {

    private func page(_ blocks: [(String, String)]) -> Surya2Page {
        Surya2Page(blocks: blocks.map {
            .init(label: $0.0, box: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.2), html: $0.1)
        })
    }

    private func result(_ blocks: [(String, String)]) -> ClaudePageResult {
        Surya2PageConverter.result(for: page(blocks), pageIndex: 4)
    }

    private func summary(_ blocks: [Block]) -> [String] {
        blocks.map { block in
            switch block {
            case .paragraph(let runs): return runs.map(\.text).joined()
            case .heading(let level, let runs):
                return "h\(level) " + runs.map(\.text).joined()
            case .table(let rows, let caption):
                return "table " + caption.map(\.text).joined() + rows.map { row in
                    "[" + row.map { cell in
                        (cell.isHeader ? "#" : "") + cell.runs.map(\.text).joined()
                    }.joined(separator: "|") + "]"
                }.joined()
            case .code(let text, _): return "code " + text
            default: return "other"
            }
        }
    }

    // MARK: - Blocks

    func test_running_heads_are_left_out_and_headings_kept() {
        let out = result([
            ("PageHeader", "<p>THE HARBOUR 12</p>"),
            ("SectionHeader", "<h1>The Harbour</h1>"),
            ("SectionHeader", "<p>Its history</p>"),
            ("Text", "<p>Built in <i>1820</i> &amp; rebuilt.</p>"),
            ("PageFooter", "<p>12</p>"),
        ])
        XCTAssertEqual(summary(out.blocks), [
            "h1 The Harbour", "h2 Its history", "Built in 1820 & rebuilt.",
        ])
        guard case .paragraph(let runs) = out.blocks[2] else { return XCTFail() }
        XCTAssertEqual(runs.filter(\.isItalic).map(\.text), ["1820"])
    }

    func test_tables_keep_cells_headings_and_caption() {
        let out = result([("Table", """
            <table><caption>Landings</caption><tr><th>Season</th><th>Tons</th></tr>\
            <tr><td>Spring</td><td><math>4\\frac{1}{2}</math></td></tr></table>
            """)])
        XCTAssertEqual(summary(out.blocks), ["table Landings[#Season|#Tons][Spring|41/2]"])
    }

    func test_table_without_marked_headings_gets_none() {
        let out = result([("Table",
            "<table><tr><td>a</td><td>b</td></tr><tr><td>c</td><td>d</td></tr></table>")])
        XCTAssertEqual(summary(out.blocks), ["table [a|b][c|d]"])
    }

    func test_contents_page_becomes_lines() {
        let out = result([("TableOfContents",
            "<table><tr><td>I. The Sea</td><td>1</td></tr><tr><td>II. The Shore</td><td>20</td></tr></table>")])
        XCTAssertEqual(summary(out.blocks), ["I. The Sea 1", "II. The Shore 20"])
    }

    func test_lists_become_marked_paragraphs() {
        let out = result([
            ("ListGroup", "<ul><li>Nets</li><li><p>Boats</p></li></ul>"),
            ("ListGroup", "<ol><li>First</li><li>Second<ul><li>inner</li></ul></li></ol>"),
            ("ListGroup", "<ul><li>1. Marked already</li></ul>"),
        ])
        XCTAssertEqual(summary(out.blocks).map { $0.trimmingCharacters(in: .whitespaces) }, [
            "• Nets", "• Boats", "1. First", "2. Second", "• inner", "1. Marked already",
        ])
    }

    func test_text_outside_paragraphs_is_never_lost() {
        let out = result([
            ("Text", "Bare words with no tag."),
            ("Text", "Loose words at the start. <p>Then a paragraph.</p>"),
        ])
        XCTAssertEqual(summary(out.blocks), [
            "Bare words with no tag.", "Loose words at the start. Then a paragraph.",
        ])
    }

    func test_footnotes_are_linked() throws {
        let out = result([
            ("Text", "<p>The old quay<sup>1</sup> was stone.</p>"),
            ("Footnote", "<p>1. See the survey.</p><p>It has a map.</p><p>2 Never mentioned.</p>"),
        ])
        let note = try XCTUnwrap(out.footnotes.first)
        XCTAssertEqual(out.footnotes.count, 1)
        XCTAssertEqual(note.id, "fn-p4-1")
        XCTAssertEqual(note.runs.map(\.text).joined(), "See the survey. It has a map.")
        guard case .paragraph(let runs) = out.blocks[0] else { return XCTFail() }
        XCTAssertEqual(runs.compactMap(\.noterefId), ["fn-p4-1"])
        // Nothing points to the second note, so it stays in view.
        XCTAssertEqual(summary(out.blocks).last, "2 Never mentioned.")
    }

    func test_pictures_are_reported() {
        XCTAssertEqual(result([("Picture", ""), ("Text", "<p>Below.</p>")]).pictures.count, 1)
    }

    func test_formulas_are_readable() {
        let expected = [
            #"\frac{1}{2}"#: "1/2",
            #"x^{2} + y^2"#: "x² + y²",
            #"\frac{a+b}{\text{total}}"#: "(a+b)/total",
            #"90^{\circ}"#: "90°",
            #"H_2O"#: "H₂O",
            #"^{3}"#: "3",
            #"3 \times 10^{-4}"#: "3 ×10⁻⁴",
            #"\unknown{x}"#: #"\unknown{x}"#,
        ]
        for (latex, text) in expected {
            XCTAssertEqual(LaTeXText.readable(latex), text, latex)
        }
    }

    // MARK: - Pipeline

    private struct StubReader: Surya2PageReading {
        var isInstalled = true
        var page = Surya2Page(blocks: [])
        func prepare() async throws {
            if !isInstalled { throw Surya2Connection.Failure.notInstalled }
        }
        func readPage(imageURL: URL) async throws -> Surya2Page {
            XCTAssertTrue(FileManager.default.fileExists(atPath: imageURL.path))
            return page
        }
    }

    private struct FixedEngine: OCREngine {
        func recognize(image: CGImage, hints: OCRHints) async throws -> OCRResult {
            OCRResult(text: "Fallback", meanConfidence: 0.9, observations: [TextObservation(
                text: "Fallback", confidence: 0.9,
                box: CGRect(x: 0.1, y: 0.5, width: 0.5, height: 0.02)
            )])
        }
    }

    private func convert(_ reader: StubReader) async throws -> (stats: ConversionStats, text: String) {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("surya2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = folder.appendingPathComponent("book.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try XCTUnwrap(CGContext(pdf as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()

        let pipeline = PDFToEPUBPipeline(
            visionEngine: FixedEngine(), tesseractEngine: nil,
            tableReader: nil, surya2: reader
        )
        let stats = try await pipeline.convert(
            pdfURL: pdf, outputURL: folder.appendingPathComponent("book.epub"),
            options: OCRBenchmarkMode.surya2.options(languages: [.en], keys: [:], pageCount: 1)
                .writingText(to: folder.appendingPathComponent("book.txt"))
        )
        let text = try String(contentsOf: folder.appendingPathComponent("book.txt"), encoding: .utf8)
        return (stats, text)
    }

    func test_pages_come_from_surya2() async throws {
        let reader = StubReader(page: page([("Text", "<p>From the new engine.</p>")]))
        let (stats, text) = try await convert(reader)
        XCTAssertEqual(stats.pageOCRProviderId, "surya-2.5")
        XCTAssertTrue(text.contains("From the new engine."), text)
        XCTAssertFalse(text.contains("Fallback"), text)
    }

    func test_unfinished_page_is_read_by_another_engine() async throws {
        var broken = page([("Text", "<p>Half a sen</p>")])
        broken.blocks[0].failed = true
        let (_, text) = try await convert(StubReader(page: broken))
        XCTAssertTrue(text.contains("Fallback"), text)
    }

    func test_conversion_stops_when_surya2_is_missing() async throws {
        do {
            _ = try await convert(StubReader(isInstalled: false))
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? Surya2Connection.Failure, .notInstalled)
        }
    }

    // MARK: - Connection

    /// A stand-in sidecar. `slow` pages answer after the ones that
    /// follow, `quit` ends the process, `bad` fails.
    private static let sidecar = """
    import json, os, struct, sys, threading, time
    lock = threading.Lock()
    def reply(m):
        b = json.dumps(m).encode()
        with lock:
            sys.stdout.buffer.write(struct.pack(">I", len(b)) + b)
            sys.stdout.buffer.flush()
    def handle(r):
        path = r.get("image_path", "")
        if path.endswith("quit") and not os.path.exists(path):
            open(path, "w").close()
            os._exit(0)
        if path.endswith("bad"):
            return reply({"id": r["id"], "op": "error", "message": "no luck"})
        if path.endswith("slow"): time.sleep(0.5)
        reply({"id": r["id"], "op": "page", "image_size": [100, 200], "blocks": [
            {"label": os.path.basename(path), "bbox": [10, 20, 60, 120], "html": "", "failed": False}]})
    while True:
        h = sys.stdin.buffer.read(4)
        if len(h) < 4: os._exit(0)
        r = json.loads(sys.stdin.buffer.read(struct.unpack(">I", h)[0]))
        threading.Thread(target=handle, args=(r,)).start()
    """

    private func connection() throws -> (Surya2Connection, URL) {
        let python = URL(fileURLWithPath: "/usr/bin/python3")
        guard FileManager.default.isExecutableFile(atPath: python.path) else {
            throw XCTSkip("No Python on this Mac")
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("surya2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("sidecar.py")
        try Self.sidecar.write(to: script, atomically: true, encoding: .utf8)
        let found = Surya2Installation(
            python: python, llamaServer: script, model: script, projector: script, script: script
        )
        return (Surya2Connection(installation: { found }), folder)
    }

    func test_overlapping_requests_get_their_own_replies() async throws {
        let (surya, folder) = try connection()
        async let slow = surya.readPage(imageURL: folder.appendingPathComponent("slow"))
        async let quick = surya.readPage(imageURL: folder.appendingPathComponent("quick"))
        let pages = try await [slow, quick]
        XCTAssertEqual(pages.map { $0.blocks[0].label }, ["slow", "quick"])
        // Pixels from the top become fractions from the bottom.
        let box = pages[0].blocks[0].box
        XCTAssertEqual(box.minX, 0.1, accuracy: 0.001)
        XCTAssertEqual(box.minY, 0.4, accuracy: 0.001)
        XCTAssertEqual(box.height, 0.5, accuracy: 0.001)
        await surya.stop()
    }

    /// `install-cli.sh` puts the tool in `bin` and its helper in `share`.
    func test_installedToolFindsItsHelper() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory
            .appendingPathComponent("installed-cli-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let tool = root.appendingPathComponent("bin/humanist-cli")
        XCTAssertNil(Surya2Installation.bundledScript(resources: nil, executable: tool))

        let helper = root
            .appendingPathComponent("share/humanist-cli/surya2-sidecar/sidecar.py")
        try files.createDirectory(
            at: helper.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data().write(to: helper)
        XCTAssertEqual(
            Surya2Installation.bundledScript(resources: nil, executable: tool)?
                .resolvingSymlinksInPath().path,
            helper.resolvingSymlinksInPath().path
        )
    }

    func test_a_sidecar_that_quit_is_started_again() async throws {
        let (surya, folder) = try connection()
        let page = try await surya.readPage(imageURL: folder.appendingPathComponent("quit"))
        XCTAssertEqual(page.blocks[0].label, "quit")
        await surya.stop()
    }

    func test_errors_carry_the_reason() async throws {
        let (surya, folder) = try connection()
        do {
            _ = try await surya.readPage(imageURL: folder.appendingPathComponent("bad"))
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? Surya2Connection.Failure, .failed("no luck"))
        }
        await surya.stop()
    }

    func test_cancelling_does_not_wait_for_the_page() async throws {
        let (surya, folder) = try connection()
        let task = Task {
            try await surya.readPage(imageURL: folder.appendingPathComponent("slow"))
        }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        await surya.stop()
    }

    /// The editor's "Re-OCR With Surya 2.5".
    func test_one_page_is_read_again_with_its_notes() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("surya2-page-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        let place = CGRect(x: 0, y: 0, width: 1, height: 0.1)
        let pipeline = PDFToEPUBPipeline(
            visionEngine: FixedEngine(), tesseractEngine: nil,
            surya2: StubReader(page: Surya2Page(blocks: [
                .init(label: "Text", box: place, html: "<p>A claim<sup>1</sup> here.</p>"),
                .init(label: "Footnote", box: place, html: "<p><sup>1</sup> The source.</p>"),
            ]))
        )
        let page = try await pipeline.reOCRSinglePageWithSurya2(
            pdfURL: url, pageIndex: 0, languages: [.en], dpi: 72
        )
        XCTAssertEqual(page.blocks.map(\.plainText), ["A claim1 here."])
        XCTAssertEqual(page.footnotes.map(\.id), ["fn-p0-1"])
    }

    // MARK: - Installation

    func test_installation_needs_every_part() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("surya2-\(UUID().uuidString)")
        defer { try? files.removeItem(at: folder) }
        let script = folder.appendingPathComponent("sidecar.py")
        func detect() -> Surya2Installation? {
            .detect(in: folder, script: script)
        }
        for part in ["venv/bin/python", "llama.cpp/llama-server", "surya-2.5.gguf", "surya-2.5-mmproj.gguf"] {
            XCTAssertNil(detect(), part)
            let url = folder.appendingPathComponent(part)
            try files.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            XCTAssertTrue(files.createFile(
                atPath: url.path, contents: Data(), attributes: [.posixPermissions: 0o755]
            ))
        }
        XCTAssertNotNil(detect())
    }
}

private extension PDFToEPUBPipeline.Options {
    func writingText(to url: URL) -> Self {
        var copy = self
        copy.emitSiblingTextOutputs = true
        copy.siblingTextURLOverride = url
        copy.siblingMarkdownURLOverride = url.deletingPathExtension().appendingPathExtension("md")
        return copy
    }
}
