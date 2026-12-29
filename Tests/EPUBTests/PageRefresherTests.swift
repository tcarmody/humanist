import Document
import XCTest
@testable import EPUB

/// Reading one page again must not cost the book any other text.
final class PageRefresherTests: XCTestCase {

    private func marker(_ page: Int) -> String {
        "<span id=\"hu-page-\(page)\" epub:type=\"pagebreak\" role=\"doc-pagebreak\" aria-label=\"\(page + 1)\"></span>\n"
    }

    private func chapter(_ body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>One</title></head>
        <body>
        \(body)</body>
        </html>
        """
    }

    private func p(_ text: String) -> Block { .paragraph(runs: [InlineRun(text)]) }

    private func refresh(
        _ page: Int, _ body: String, _ blocks: [Block], notes: [Footnote] = [],
        updatesPreviousPage: Bool = true
    ) throws -> String {
        let result = try PageRefresher.replacePage(
            "hu-page-\(page)", pageIndex: page, in: chapter(body), blocks: blocks,
            footnotes: notes, language: .en, updatesPreviousPage: updatesPreviousPage
        )
        let parser = XMLParser(data: Data(result.utf8))
        XCTAssertTrue(parser.parse(), result)
        return result
    }

    private func body(_ xhtml: String) -> String {
        let start = xhtml.range(of: "<body>\n")!.upperBound
        return String(xhtml[start..<xhtml.range(of: "</body>")!.lowerBound])
    }

    /// The paragraph that ends page 1 goes on for two lines on page 2.
    private var crossing: String {
        marker(0) + "<p>The first page has its own paragraph here.</p>\n"
            + "<p>I went to the wo0ds because I wished to live delib&#101;rately, to front "
            + "only the <em>essential facts</em> of life, and see if I could not learn.</p>\n"
            + marker(1) + "<p>The second page then starts something new.</p>\n"
    }

    func test_the_next_pages_lines_stay() throws {
        let out = try refresh(0, crossing, [
            p("The first page has its own paragraph here."),
            p("I went to the woods because I wished to live"),
        ])
        XCTAssertEqual(body(out), marker(0)
            + "<p>The first page has its own paragraph here.</p>\n"
            + "<p>I went to the woods because I wished to live delib&#101;rately, to front "
            + "only the <em>essential facts</em> of life, and see if I could not learn.</p>\n"
            + marker(1) + "<p>The second page then starts something new.</p>\n")
    }

    func test_a_cut_inside_emphasis_keeps_it() throws {
        let out = try refresh(0, crossing, [
            p("The first page has its own paragraph here."),
            p("I went to the woods because I wished to live deliberately, to front only the essential"),
        ])
        XCTAssertTrue(out.contains("the essential<em> facts</em> of life"), out)
    }

    func test_this_pages_first_lines_replace_their_old_version() throws {
        let out = try refresh(1, crossing, [
            p("of life, and see if l could not learn!"),
            p("The second page now starts something newer."),
        ])
        XCTAssertTrue(out.contains("facts</em> of life, and see if l could not learn!</p>"), out)
        XCTAssertTrue(out.contains("<p>The second page now starts something newer.</p>"))

        // Starting inside the italics, so the old version stays.
        let kept = try refresh(1, crossing, [
            p("facts of life, and see if l could not learn!"), p("New."),
        ])
        XCTAssertTrue(kept.contains("facts</em> of life, and see if I could not learn.</p>"), kept)
        XCTAssertFalse(kept.contains("learn!"))
    }

    func test_edited_text_on_the_page_before_stays() throws {
        let out = try refresh(1, crossing, [
            p("of life, and see if I could not learn!"),
            p("The second page now starts something newer."),
        ], updatesPreviousPage: false)
        XCTAssertTrue(out.contains("of life, and see if I could not learn.</p>"))
        XCTAssertFalse(out.contains("learn!"))
    }

    func test_a_word_split_by_the_page_break() throws {
        let old = marker(0) + "<p>We looked for a long time at something else entirely.</p>\n"
            + marker(1) + "<p>Next.</p>\n"
        XCTAssertTrue(try refresh(0, old, [p("We looked for a long time at some-")])
            .contains("<p>We looked for a long time at something else entirely.</p>"))
        XCTAssertTrue(try refresh(1, old, [p("thing else entirely."), p("Next.")])
            .contains("<p>We looked for a long time at something else entirely.</p>"))
    }

    func test_a_running_head_above_a_continued_paragraph_is_left_out() throws {
        let out = try refresh(1, crossing, [
            p("90 WALDEN"),
            p("of life, and see if I could not learn."),
            p("The second page then starts something new."),
        ])
        XCTAssertFalse(out.contains("WALDEN"))
    }

    func test_a_running_head_on_the_first_line_replaces_nothing() throws {
        let old = marker(0) + "<p>They squatted; \u{2014} and to be seen only in moonless nights by him, "
            + "and you see that earth is not continent but insular. This is as important.</p>\n"
            + marker(1) + "<p>Next.</p>\n"
        XCTAssertEqual(body(try refresh(1, old, [
            p("96 WALDEN. in moonless nights by him, and you see that earth is not continent but insular. This is as important."),
            p("Next."),
        ])), body(chapter(old)))
        XCTAssertEqual(body(try refresh(1, old, [
            p("WHERE I LIVED. 95 lar. This is as important."), p("Next."),
        ])), body(chapter(old)))
    }

    func test_a_dash_at_the_page_break_stays_single() throws {
        let old = marker(0) + "<p>The place where they had squatted; - and then the rest of it.</p>\n"
            + marker(1) + "<p>Next.</p>\n"
        XCTAssertEqual(
            body(try refresh(0, old, [p("The place where they had squatted; \u{2014}")])),
            body(chapter(old)).replacingOccurrences(of: " - ", with: " \u{2014} ")
        )
    }

    func test_a_page_inside_one_long_paragraph() throws {
        let old = marker(0) + "<p>Alpha beta gamma delta epsilon zeta eta theta iota kappa "
            + "lambda mu nu xi omicron.</p>\n" + marker(1) + marker(2) + "<p>End.</p>\n"
        let out = try refresh(1, old, [p("zeta eta theta iota kappa lamda mu")])
        XCTAssertTrue(out.contains("epsilon zeta eta theta iota kappa lamda mu nu xi omicron.</p>"), out)
    }

    /// The old text ran two printed paragraphs together.
    func test_a_new_paragraph_break_repeats_nothing() throws {
        let first = "Criminal numbers are read by many people who never ask where they came from or why."
        let second = "Of all the figures we have they are perhaps the most misleading, and the grave"
        let end = " error lies in how they were counted year by year."
        let old = marker(0) + "<p>\(first) \(second)\(end)</p>\n" + marker(1) + "<p>Next page.</p>\n"
        XCTAssertEqual(body(try refresh(0, old, [p(first), p(second)])),
            marker(0) + "<p>\(first)</p>\n<p>\(second)\(end)</p>\n"
                + marker(1) + "<p>Next page.</p>\n")
        // The same with a last paragraph of a few words.
        XCTAssertEqual(body(try refresh(0, old, [p(first), p("Of all the figures we have")])),
            marker(0) + "<p>\(first)</p>\n<p>\(second)\(end)</p>\n"
                + marker(1) + "<p>Next page.</p>\n")
    }

    func test_two_new_paragraphs_from_the_page_before_repeat_nothing() throws {
        let old = marker(0) + "<p>It began on the first page and went on over the break to its end. "
            + "Then another thought followed it at once.</p>\n" + marker(1) + "<p>Own text here.</p>\n"
        let out = try refresh(1, old, [
            p("and went on over the break to its end."),
            p("Then another thought followed it at once."), p("Own text here."),
        ])
        XCTAssertEqual(body(out), body(chapter(old)))
    }

    func test_new_paragraphs_are_not_mistaken_for_continued_ones() throws {
        let out = try refresh(1, crossing, [
            p("The second page then starts something new."), p("And adds a line."),
        ])
        XCTAssertTrue(out.contains("could not learn.</p>"))
        XCTAssertTrue(out.contains("something new.</p>\n<p>And adds a line.</p>"))
    }

    func test_notes_below_a_paragraph_that_runs_on_stay() throws {
        let out = try refresh(0, crossing, [
            p("The first page has its own paragraph here."),
            p("I went to the woods because I wished to live"),
            p("1 See the third chapter."), p("90"),
        ])
        XCTAssertTrue(out.contains("could not learn.</p>\n<p>1 See the third chapter.</p>\n<span"), out)
    }

    // MARK: - Notes and pictures

    private var withNotes: String {
        marker(0) + "<p>Text<a epub:type=\"noteref\" role=\"doc-noteref\" href=\"#fn-p0-*\">*</a> here.</p>\n"
            + marker(1) + "<p>Last page<a epub:type=\"noteref\" role=\"doc-noteref\" href=\"#fn-p1-*\">*</a> text.</p>\n"
            + XHTMLFragmentRenderer.notesSectionOpen
            + "<aside epub:type=\"footnote\" role=\"doc-footnote\" id=\"fn-p0-*\"><p>* First.</p></aside>\n"
            + "<aside epub:type=\"footnote\" role=\"doc-footnote\" id=\"fn-p1-*\"><p>* Second.</p></aside>\n"
            + "</section>\n"
    }

    func test_the_last_page_leaves_the_notes_and_closing_tags() throws {
        let out = try refresh(1, withNotes, [p("Last page text.")])
        XCTAssertTrue(out.contains("* First."))
        XCTAssertTrue(out.contains("* Second."))
        XCTAssertTrue(out.hasSuffix("</section>\n</body>\n</html>"), out)
    }

    func test_new_notes_replace_the_pages_old_ones() throws {
        let out = try refresh(0, withNotes, [.paragraph(runs: [
            InlineRun("Text"), InlineRun("†", noterefId: "fn-p0-†"), InlineRun(" here."),
        ])], notes: [Footnote(id: "fn-p0-†", marker: "†", runs: [InlineRun("Better.")])])
        XCTAssertFalse(out.contains("First."))
        XCTAssertTrue(out.contains("href=\"#fn-p0-†\""))
        let better = try XCTUnwrap(out.range(of: "Better.")?.lowerBound)
        XCTAssertLessThan(better, try XCTUnwrap(out.range(of: "Second.")?.lowerBound))
    }

    func test_first_notes_of_a_chapter_get_a_section() throws {
        let out = try refresh(1, crossing, [.paragraph(runs: [
            InlineRun("Something"), InlineRun("*", noterefId: "fn-p1-*"),
        ])], notes: [Footnote(id: "fn-p1-*", marker: "*", runs: [InlineRun("Note.")])])
        XCTAssertTrue(out.contains("<section epub:type=\"footnotes\""))
        XCTAssertTrue(out.contains("<span class=\"fn-marker\">*</span> Note."))
    }

    func test_pictures_stay_with_their_captions() throws {
        let figure = "<figure><img src=\"../images/a.png\" alt=\"\"/><figcaption>Fig. 1. The engine</figcaption></figure>\n"
        let out = try refresh(0, marker(0) + "<p>Above it one two three.</p>\n" + figure
            + "<p>Below it one two three.</p>\n", [
                p("Above it one two three."), p("Fig. 1. The engine"), p("Below it one two four."),
            ])
        XCTAssertEqual(body(out), marker(0) + "<p>Above it one two three.</p>\n" + figure
            + "<p>Below it one two four.</p>\n")
    }

    // MARK: - Refusals

    func test_nothing_is_lost_when_nothing_was_read() {
        XCTAssertThrowsError(try refresh(0, crossing, [])) {
            XCTAssertEqual($0 as? PageRefresher.Failure, .nothingRead)
        }
        XCTAssertThrowsError(try refresh(7, crossing, [p("Text")])) {
            XCTAssertEqual($0 as? PageRefresher.Failure, .pageNotFound)
        }
    }

    func test_markup_is_never_broken() {
        let old = marker(0) + "<aside class=\"callout\"><p>Box starts.</p>\n"
            + marker(1) + "<p>Box ends.</p></aside>\n"
        XCTAssertThrowsError(try refresh(0, old, [p("Box starts again.")])) {
            XCTAssertEqual($0 as? PageRefresher.Failure, .brokenMarkup)
        }
        XCTAssertThrowsError(try refresh(1, old, [p("Box ends again.")])) {
            XCTAssertEqual($0 as? PageRefresher.Failure, .brokenMarkup)
        }
    }

    func test_snapshots_taken_before_this_change_still_count() {
        let text = chapter(withNotes)
        let earlier = PageContentReplacer.earlierBody(of: "hu-page-1", in: text)!
        XCTAssertTrue(earlier.hasPrefix("</span>"))
        XCTAssertTrue(earlier.contains("Second."))
        let snapshots = PageSnapshots(fingerprintByAnchor: [
            "hu-page-1": PageSnapshots.fingerprint(of: earlier),
        ])
        XCTAssertFalse(snapshots.isEdited("hu-page-1", in: text))
        XCTAssertTrue(snapshots.isEdited(
            "hu-page-1", in: text.replacingOccurrences(of: "Last page", with: "Final page")
        ))
    }
}
