import CoreGraphics
import Document
import OCR
import XCTest
@testable import Pipeline

final class PageNotesTests: XCTestCase {
    func test_noteWithItsMarkInTheText_isLinked() {
        let out = reflow([[
            line("The price of iron* rose that year.", y: 0.6),
            line("* See the report of", y: 0.12),
            line("the committee.", y: 0.095),
        ]])
        XCTAssertEqual(out.footnotes.map(\.marker), ["*"])
        XCTAssertEqual(out.footnotes.first?.runs.map(\.text).joined(),
                       "See the report of the committee.")
        XCTAssertEqual(text(out.blocks), ["The price of iron* rose that year."])
        guard case .paragraph(let runs)? = out.blocks.dropFirst().first else {
            return XCTFail("no paragraph")
        }
        XCTAssertEqual(runs.compactMap(\.noterefId), out.footnotes.map(\.id))
    }

    func test_noteWithoutItsMark_isKeptAsAParagraph() {
        let out = reflow([[
            line("The price of iron rose that year.", y: 0.6),
            line("* See the report.", y: 0.12),
        ]])
        XCTAssertTrue(out.footnotes.isEmpty)
        XCTAssertEqual(text(out.blocks),
                       ["The price of iron rose that year.", "* See the report."])
    }

    func test_doubleMarks_belongToTheirOwnNotes() {
        let out = reflow([[
            line("Iron* rose and copper** fell.", y: 0.6),
            line("* First note.", y: 0.15),
            line("** Second note.", y: 0.12),
        ]])
        XCTAssertEqual(out.footnotes.map(\.marker), ["*", "**"])
        XCTAssertEqual(out.footnotes.map { $0.runs.map(\.text).joined() },
                       ["First note.", "Second note."])
    }

    func test_twoNotesWithOneMark_bothStayInTheText() {
        let out = reflow([[
            line("Iron* rose that year.", y: 0.6),
            line("* First note.", y: 0.15),
            line("* Second note.", y: 0.12),
        ]])
        XCTAssertTrue(out.footnotes.isEmpty)
        XCTAssertEqual(text(out.blocks),
                       ["Iron* rose that year.", "* First note.", "* Second note."])
    }

    func test_sectionNumberAndSceneBreak_areOrdinaryText() {
        XCTAssertNil(PageNotes.opening(of: "§ 65. The next head"))
        XCTAssertNil(PageNotes.opening(of: "* * *"))
        XCTAssertEqual(PageNotes.opening(of: "§ See above")?.words, "See above")
    }

    func test_lineInTwoPieces_isReadLeftToRight() {
        let out = reflow([[
            line("The price of iron rose that year.", y: 0.6),
            line("† The increase is due to the", y: 0.12),
            line("war; and", y: 0.095, width: 0.3),
            line("the decrease to peace.", y: 0.099, x: 0.45, width: 0.35),
        ]])
        XCTAssertEqual(
            text(out.blocks).last,
            "† The increase is due to the war; and the decrease to peace."
        )
    }

    func test_otherColumnBesideANote_staysInTheText() {
        let notes = PageNotes([
            line("* A note on the left", y: 0.12, x: 0.05, width: 0.4),
            line("text on the right", y: 0.115, x: 0.55, width: 0.4),
            line("goes on beside it", y: 0.09, x: 0.55, width: 0.4),
        ])
        XCTAssertEqual(notes.body.map(\.text), ["text on the right", "goes on beside it"])
    }

    func test_sentenceOverThePage_isJoinedAroundAnUnlinkedNote() {
        let out = reflow([
            [
                line("The price of iron rose until the", y: 0.6),
                line("* See the report.", y: 0.12),
            ],
            [line("end of that year.", y: 0.6)],
        ])
        XCTAssertEqual(text(out.blocks), [
            "The price of iron rose until the end of that year.", "* See the report.",
        ])
    }

    func test_sentenceOverThePage_keepsTheSpaceAfterALinkedMark() {
        let out = reflow([
            [
                line("The price of iron* rose until the", y: 0.6),
                line("* See the report.", y: 0.12),
            ],
            [line("end of that year.", y: 0.6)],
        ])
        XCTAssertEqual(text(out.blocks), ["The price of iron* rose until the end of that year."])
        XCTAssertEqual(out.footnotes.map(\.marker), ["*"])
    }

    // MARK: - Numbers

    func test_numberedNoteWithARaisedMark_isLinked() {
        let out = reflow([[
            line("The price of iron,¹ and of 64¹ others, rose.", y: 0.6),
            line("1 See the report of 1862.", y: 0.12),
        ]])
        XCTAssertEqual(out.footnotes.map(\.marker), ["1"])
        XCTAssertEqual(text(out.blocks), ["The price of iron,1 and of 641 others, rose."])
        XCTAssertEqual(out.blocks.flatMap(\.inlineRuns).compactMap(\.noterefId),
                       ["fn-p0-1", "fn-p0-1"])
    }

    func test_nextNumber_opensItsOwnNote_evenWithoutAMark() {
        let out = reflow([[
            line("The price of iron,¹ and of coal, rose.", y: 0.6),
            line("1 See the report of 1862.", y: 0.12),
            line("2 See below.", y: 0.09),
        ]])
        XCTAssertEqual(out.footnotes.map(\.marker), ["1"])
        XCTAssertEqual(text(out.blocks), ["The price of iron,1 and of coal, rose.", "2 See below."])
    }

    func test_numberedListAtTheFoot_staysInTheText() {
        let lines = ["We read chapter.1 again.", "1. Iron rose.", "2. Copper fell."]
        let out = reflow([[
            line(lines[0], y: 0.6), line(lines[1], y: 0.15), line(lines[2], y: 0.12),
        ]])
        XCTAssertTrue(out.footnotes.isEmpty)
        XCTAssertTrue(text(out.blocks).joined(separator: " ").contains("1. Iron rose."))
    }

    func test_marksInATable_areLinkedToTheNotesUnderIt() {
        func cell(_ text: String) -> TableCell { TableCell(runs: [InlineRun(text)]) }
        let table = PageTable(
            box: CGRect(x: 0.1, y: 0.6, width: 0.7, height: 0.2),
            rows: [[cell("Liverpool *"), cell("1,552*")], [cell("London"), cell("64")]]
        )
        let out = PDFToEPUBPipeline.reflow(pageResults: [PageObservations(
            pageIndex: 0, pageBounds: CGSize(width: 612, height: 792),
            observations: [
                line("* Estimated.", y: 0.57), line("The trade grew.", y: 0.4),
            ],
            tables: [table]
        )])
        XCTAssertEqual(out.footnotes.map(\.marker), ["*"])
        XCTAssertEqual(out.blocks.flatMap(\.inlineRuns).filter { $0.noterefId != nil }.map(\.text),
                       ["*", "*"])
    }

    // MARK: - Helpers

    private func reflow(_ pages: [[TextObservation]]) -> PDFToEPUBPipeline.ReflowOutput {
        PDFToEPUBPipeline.reflow(pageResults: pages.enumerated().map {
            PageObservations(
                pageIndex: $0.offset, pageBounds: CGSize(width: 612, height: 792),
                observations: $0.element
            )
        })
    }

    /// The page markers are left out.
    private func text(_ blocks: [Block]) -> [String] {
        blocks.compactMap { block in
            if case .anchor = block { return nil }
            guard case .paragraph(let runs) = block else { return "?" }
            return runs.map(\.text).joined()
        }
    }

    private func line(
        _ text: String, y: CGFloat, x: CGFloat = 0.1, width: CGFloat = 0.7
    ) -> TextObservation {
        TextObservation(
            text: text, confidence: 0.95,
            box: CGRect(x: x, y: y, width: width, height: 0.02)
        )
    }
}
