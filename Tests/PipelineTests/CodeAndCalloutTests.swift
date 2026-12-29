import XCTest
import CoreGraphics
import Document
import OCR
@testable import Pipeline

final class CodeAndCalloutTests: XCTestCase {
    private func parse(_ xhtml: String) -> [Block] {
        PageXHTMLParser().parse(xhtml, pageIndex: 0).blocks
    }

    // MARK: - Page OCR replies

    func test_listing_keeps_line_breaks_and_indentation() {
        let blocks = parse("""
        <p>Before.</p>
        <pre><code class="language-python">def f(a):
            if a &lt; 2 &amp;&amp; b:

                return a</code></pre>
        <p>After.</p>
        """)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks[1], .code(
            text: "def f(a):\n    if a < 2 && b:\n\n        return a",
            language: "python"
        ))
    }

    func test_listing_with_unescaped_markup_survives() {
        let blocks = parse("<p>A &amp; B.</p><pre><code>vector<int> v; a && b; x < y</code></pre>")
        XCTAssertEqual(blocks.count, 2)
        XCTAssertEqual(
            blocks.last, .code(text: "vector<int> v; a && b; x < y", language: nil)
        )
    }

    func test_inline_code_is_a_run_of_its_own() {
        let blocks = parse("<p>Call <code>open()</code> first.</p>")
        guard case .paragraph(let runs)? = blocks.first else { return XCTFail("\(blocks)") }
        XCTAssertEqual(runs.map(\.text).joined(), "Call open() first.")
        XCTAssertEqual(runs.filter(\.isCode).map(\.text), ["open()"])
    }

    func test_callout_keeps_its_contents_together() {
        let blocks = parse("""
        <p>Before.</p>
        <aside class="callout-tip"><h4>Saving time</h4><p>Cache it.</p><pre><code>x = 1</code></pre></aside>
        <p>After.</p>
        """)
        XCTAssertEqual(blocks.count, 3)
        guard case .callout(let kind, let inner) = blocks[1] else {
            return XCTFail("\(blocks)")
        }
        XCTAssertEqual(kind, .tip)
        XCTAssertEqual(inner.map(\.plainText), ["Saving time", "Cache it.", "x = 1"])
        XCTAssertEqual(blocks[2].plainText, "After.")
    }

    func test_footnote_asides_are_still_footnotes() {
        let result = PageXHTMLParser().parse(
            "<p>Text.</p><aside epub:type=\"footnote\" id=\"fn-1\"><p>1. Note.</p></aside>",
            pageIndex: 0
        )
        XCTAssertEqual(result.blocks.count, 1)
        XCTAssertEqual(result.footnotes.count, 1)
    }

    // MARK: - Passes over blocks

    func test_typography_leaves_code_and_math_alone() {
        var math = InlineRun("x")
        math.rawXHTML = "<math><mi>x</mi></math>"
        let blocks: [Block] = [
            .code(text: "a -- b 1-2", language: nil),
            .paragraph(runs: [InlineRun("git commit --amend", isCode: true), math]),
        ]
        XCTAssertEqual(TypographyNormalizer.normalize(blocks), blocks)
    }

    func test_page_breaks_do_not_merge_code_into_prose() {
        let blocks: [Block] = [
            .paragraph(runs: [InlineRun("and then it goes")]),
            .code(text: "x = 1", language: nil),
            .paragraph(runs: [InlineRun("on")]),
        ]
        XCTAssertEqual(PDFToEPUBPipeline.bridgeBoundaries(blocks), blocks)
    }

    // MARK: - Importing files

    private func ingest(_ name: String, _ contents: String) throws -> [Block] {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("code-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return try DocumentIngest().ingest(from: url).chapters.flatMap(\.blocks)
    }

    func test_markdown_fences_backticks_and_alerts() throws {
        let blocks = try ingest("a.md", """
        Use `a*b*c` here.

        ```swift
        # not a heading

          let x = 1
        ```

        > [!NOTE]
        > Read this.

        End.
        """)
        XCTAssertEqual(blocks.count, 4, "\(blocks)")
        XCTAssertEqual(blocks[0].inlineRuns.filter(\.isCode).map(\.text), ["a*b*c"])
        XCTAssertEqual(blocks[1], .code(
            text: "# not a heading\n\n  let x = 1", language: "swift"
        ))
        guard case .callout(.note, let inner) = blocks[2] else {
            return XCTFail("\(blocks[2])")
        }
        XCTAssertEqual(inner.map(\.plainText), ["Read this."])
    }

    @MainActor
    func test_html_listing_and_inline_code() throws {
        let blocks = try ingest("a.html", """
        <html><body><p>Some ordinary prose that calls <code>open()</code> and goes on.</p>
        <pre>def f():
            return 1</pre><p>More ordinary prose after the listing ends.</p></body></html>
        """)
        XCTAssertTrue(
            blocks.contains(.code(text: "def f():\n    return 1", language: nil)), "\(blocks)"
        )
        XCTAssertEqual(blocks.first?.inlineRuns.filter(\.isCode).map(\.text), ["open()"])
    }

    // MARK: - Measured lines

    private let column = 0.01

    private func line(
        _ text: String, row: Int, x: CGFloat = 0.1, _ pitch: FixedPitch? = nil
    ) -> TextObservation {
        TextObservation(
            text: text, confidence: 0.95,
            box: CGRect(
                x: x, y: 0.8 - CGFloat(row) * 0.02,
                width: CGFloat(text.count) * 0.01, height: 0.015
            ),
            source: .embedded, fixedPitch: pitch
        )
    }

    func test_reflow_rebuilds_listing_layout() {
        let code = FixedPitch.line(columnWidth: column)
        let blocks = ParagraphReflow().reflow([
            line("Here is a listing that shows it:", row: 0),
            line("def f():", row: 2, code),
            line("x = 1", row: 3, x: 0.14, code),
            line("return x", row: 5, x: 0.14, code),
            line("And here the prose goes on", row: 7),
            line("over two lines.", row: 8),
        ])
        XCTAssertEqual(blocks, [
            .paragraph(runs: [InlineRun("Here is a listing that shows it:")]),
            .code(text: "def f():\n    x = 1\n\n    return x", language: nil),
            .paragraph(runs: [InlineRun("And here the prose goes on over two lines.")]),
        ])
    }

    func test_reflow_keeps_code_inside_sentences() {
        let blocks = ParagraphReflow().reflow([
            line("Pass it to open() or to", row: 0, .spans([11..<17])),
            line("--dry-", row: 1, .line(columnWidth: column)),
            line("run and it is done.", row: 2),
        ])
        XCTAssertEqual(blocks.count, 1, "\(blocks)")
        XCTAssertEqual(blocks[0].plainText, "Pass it to open() or to --dry- run and it is done.")
        XCTAssertEqual(blocks[0].inlineRuns.filter(\.isCode).map(\.text), ["open()", "--dry-"])
    }

    func test_code_at_the_page_edge_is_not_a_page_number() {
        let pages = (0..<4).map { index in
            PageObservations(
                pageIndex: index, pageBounds: CGSize(width: 612, height: 792),
                observations: [
                    TextObservation(
                        text: "x = 1\(index)", confidence: 0.95,
                        box: CGRect(x: 0.1, y: 0.04, width: 0.05, height: 0.015),
                        source: .embedded,
                        fixedPitch: index < 3 ? .line(columnWidth: column) : nil
                    )
                ]
            )
        }
        // Alone on its page, such a line could be a running head.
        XCTAssertEqual(HeaderFooterClassifier().classify(pages).count, 4)

        let listings = pages.map { page in
            PageObservations(
                pageIndex: page.pageIndex, pageBounds: page.pageBounds,
                observations: page.observations + [TextObservation(
                    text: "print(\(String(repeating: "a", count: page.pageIndex + 1)))",
                    confidence: 0.95,
                    box: CGRect(x: 0.1, y: 0.5, width: 0.2, height: 0.015),
                    source: .embedded, fixedPitch: .line(columnWidth: column)
                )]
            )
        }
        let dropped = HeaderFooterClassifier().classify(listings)
        XCTAssertEqual(dropped.map(\.pageIndex), [3])
        XCTAssertEqual(dropped.map(\.observationIndex), [0])
    }

    func test_saved_observations_without_pitch_still_decode() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(line("a", row: 0, .spans([0..<1])))
        ) as? [String: Any])
        json["fixedPitch"] = nil
        let old = try JSONSerialization.data(withJSONObject: json)
        XCTAssertNil(try JSONDecoder().decode(TextObservation.self, from: old).fixedPitch)
    }
}
