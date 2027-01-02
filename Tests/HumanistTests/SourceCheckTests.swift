import XCTest
import Writing
@testable import Humanist

@MainActor
final class SourceCheckTests: XCTestCase {

    private func book(_ title: String, _ paragraphs: [String]) throws -> QuotationCheck.Book {
        var project = WritingProject(title: title, by: "a")
        project.setForm(.book, by: "a")
        let chapter = project.add("One", by: "a")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        try BookWriter.write(project.manuscript(
            texts: [chapter: paragraphs.map { DraftBlock(.paragraph, $0) }], unwritten: .leaveOut
        ), to: file)
        return .init(id: UUID(), url: file)
    }

    func test_quotationsAgainstTheirBooks() async throws {
        let water = try book("Water", ["A river has no memory of those who cross it.", "Rain falls on all of us alike."])
        let stone = try book("Stone", ["Granite keeps the mark of every hand that worked it."])
        let gone = UUID(), section = UUID()
        let items = try await QuotationCheck.run([
            DraftQuotation("a river has no memory", citation: Citation(water.id)),
            DraftQuotation("rain falls on most of us alike", citation: Citation(water.id)),
            DraftQuotation("the mark of every hand", citation: Citation(water.id, pages: "3")),
            DraftQuotation("nobody ever wrote this sentence down", citation: Citation(stone.id)),
            DraftQuotation("Granite keeps the mark"),
            DraftQuotation("words from somewhere else entirely", citation: Citation(gone)),
            DraftQuotation("these words are nobody\u{2019}s at all"),
        ].map { (section: section, quotation: $0) }, in: [water, stone])

        XCTAssertEqual(items.map(\.isRight), [true, false, false, false, false, false, false])
        XCTAssertEqual(items[1].result, .differs([.init(quoted: "most", source: "all")]))
        XCTAssertEqual(items[2].result, .exact)
        XCTAssertEqual(items[2].book, stone.id)
        XCTAssertFalse(items[2].isPageWrong)
        XCTAssertEqual(items[3].result, .missing)
        XCTAssertEqual(items[4].book, stone.id)
        guard case .unreadable = items[5].result else { return XCTFail() }
        XCTAssertEqual(items[6].result, .unknown)
        XCTAssertGreaterThan(items[1].paragraph, items[0].paragraph)
        XCTAssertEqual(
            SourceCheckView.explanations(items[1], bookTitle: "Water"), ["The book has \u{201C}all\u{201D}, not \u{201C}most\u{201D}."]
        )
        XCTAssertEqual(
            SourceCheckView.explanations(items[2], bookTitle: "Stone"),
            ["From \u{201C}Stone\u{201D}, and another source is cited."]
        )
    }

    func test_keepingAnAnswer() {
        let url = URL(fileURLWithPath: "/books/a.epub")
        func citation(_ chapter: Int, _ paragraph: Int) -> BookChatCitation {
            BookChatCitation(
                chapterIndex: chapter, title: "Water", resourceID: "", bookEpubURL: url,
                bookTitle: "Water", paragraphIndex: paragraph
            )
        }
        let answer = BookChatMessage(
            role: .assistant, text: "The flood is missing.", citations: [citation(1, 2), citation(1, 5), citation(3, 0)]
        )
        XCTAssertEqual(
            WritingDesk.note(of: answer, to: "What is missing here?"),
            "Asked: What is missing here?\n\nThe flood is missing.\n\nFrom: Water, ch. 2; Water, ch. 4"
        )
    }

    func test_whatTheChatIsTold() {
        let text = DraftContext.instructions(onlyProject: true, findText: "", notes: "", length: "Short.")
        XCTAssertTrue(text.contains("the books of this project"))
        XCTAssertFalse(text.contains("search_topic"))
    }
}
