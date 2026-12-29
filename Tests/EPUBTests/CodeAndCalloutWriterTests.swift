import XCTest
import Document
@testable import EPUB

final class CodeAndCalloutWriterTests: XCTestCase {
    private let source = "if a < b && c:\n    run(\"x\")\n\n    stop()"

    private var chapter: Chapter {
        Chapter(title: "One", blocks: [
            .paragraph(runs: [
                InlineRun("Call "), InlineRun("open<T>()", isCode: true), InlineRun(" first."),
            ]),
            .code(text: source, language: "python"),
            .callout(kind: .warning, blocks: [
                .paragraph(runs: [InlineRun("Mind the gap.")]),
                .code(text: "rm -i x", language: nil),
            ]),
            .paragraph(runs: [InlineRun("After.")]),
        ])
    }

    private var book: Book {
        Book(title: "T", language: .en, chapters: [chapter])
    }

    private let escaped =
        "if a &lt; b &amp;&amp; c:\n    run(\"x\")\n\n    stop()"

    private func assertWellFormed(
        _ xhtml: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let parser = XMLParser(data: Data(xhtml.utf8))
        XCTAssertTrue(
            parser.parse(), "\(String(describing: parser.parserError))\n\(xhtml)",
            file: file, line: line
        )
    }

    func test_xhtml_keeps_listing_whitespace_and_escapes_markup() {
        let out = XHTMLWriter(cssPath: "a.css")
            .render(chapter, defaultLanguage: .en, fallbackTitle: "x")
        assertWellFormed(out)
        XCTAssertTrue(out.replacingOccurrences(of: "&quot;", with: "\"").contains(escaped), out)
        XCTAssertTrue(out.contains("class=\"hu-code\""), out)
        XCTAssertTrue(out.contains("language-python"), out)
        XCTAssertTrue(out.contains("<code>open&lt;T&gt;()</code>"), out)
        XCTAssertTrue(out.contains("callout-warning"), out)
        XCTAssertTrue(out.contains("epub:type=\"notice\""), out)
    }

    func test_paragraph_ids_are_unaffected_by_listings() {
        let out = XHTMLWriter(cssPath: "a.css")
            .render(chapter, defaultLanguage: .en, fallbackTitle: "x")
        let ids = out.components(separatedBy: "<p ").dropFirst().count
        XCTAssertEqual(ids, 3, out)
        XCTAssertEqual(out.components(separatedBy: "id=\"hu-code-").count - 1, 2, out)
    }

    func test_fragment_and_html_keep_listing_and_callout() {
        for out in [
            XHTMLFragmentRenderer.render(blocks: chapter.blocks, language: .en),
            HTMLWriter.render(book),
        ] {
            XCTAssertTrue(
                out.replacingOccurrences(of: "&quot;", with: "\"").contains(escaped), out
            )
            XCTAssertTrue(out.contains("callout-warning"), out)
            XCTAssertTrue(out.contains("<code>open&lt;T&gt;()</code>"), out)
        }
    }

    func test_markdown_uses_fences_and_alerts() {
        let out = MarkdownWriter.render(book)
        XCTAssertTrue(out.contains("```python\n\(source)\n```"), out)
        XCTAssertTrue(out.contains("`open<T>()`"), out)
        XCTAssertTrue(out.contains("> [!WARNING]\n> Mind the gap."), out)
        XCTAssertTrue(out.contains("> ```\n> rm -i x\n> ```"), out)
    }

    func test_markdown_fence_outgrows_backticks_in_the_code() {
        let out = MarkdownWriter.render(Book(
            title: "T", language: .en,
            chapters: [Chapter(title: "One", blocks: [
                .code(text: "```\nx\n```", language: nil),
                .paragraph(runs: [InlineRun("a`b", isCode: true)]),
            ])]
        ))
        XCTAssertTrue(out.contains("````\n```\nx\n```\n````"), out)
        XCTAssertTrue(out.contains("``a`b``"), out)
    }

    func test_plain_text_keeps_indentation() {
        let out = PlainTextWriter.render(book)
        XCTAssertTrue(out.contains(source), out)
        XCTAssertTrue(out.contains("[Warning]"), out)
    }

    func test_metrics_count_inline_code_listings_and_callouts() {
        XCTAssertEqual(
            CorpusMetricsExtractor.removingListings("<p><code>a</code></p><pre><code>b</code></pre>")
                .components(separatedBy: "<code>").count - 1,
            1
        )
    }

    func test_old_saved_runs_still_decode() throws {
        let old = Data(#"{"text":"hi","isItalic":true}"#.utf8)
        let run = try JSONDecoder().decode(InlineRun.self, from: old)
        XCTAssertEqual(run.text, "hi")
        XCTAssertTrue(run.isItalic)
        XCTAssertFalse(run.isCode)
        let again = try JSONDecoder().decode(
            InlineRun.self, from: JSONEncoder().encode(InlineRun("x", isCode: true))
        )
        XCTAssertTrue(again.isCode)
    }
}
