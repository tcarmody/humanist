import LibraryIndexing
import XCTest
@testable import Humanist

final class AskEachBookTests: XCTestCase {
    private func book(_ name: String, by author: String? = nil) -> AskEachBook.Book {
        .init(url: URL(fileURLWithPath: "/books/\(name).epub"), title: name, author: author)
    }

    private func hit(_ book: AskEachBook.Book, title: String? = nil) -> LibraryEmbeddingIndex.Hit {
        .init(
            epubURL: book.url, bookTitle: title ?? book.title, bookAuthor: book.author,
            chapterIdx: 0, paragraphIdx: 0, text: "Text", score: 1
        )
    }

    func test_closestBooksOfTheLibraryWithoutCopies() {
        let copy = book("A copy")
        let hits = [hit(book("B")), hit(book("A")), hit(book("B")), hit(copy, title: "A")]
            + (1...20).map { hit(book("Other \($0)")) }
        let (asked, leftOut) = AskEachBook.books(for: hits, chosen: nil)
        XCTAssertEqual(asked.map(\.title).prefix(3), ["B", "A", "Other 1"])
        XCTAssertEqual(asked.count, AskEachBook.booksFromLibrary)
        XCTAssertEqual(leftOut, [])
    }

    func test_aBookWithManyClosePassagesComesBeforeOneWithTheClosest() {
        let novel = book("A novel"), theory = book("A theory")
        let hits = [hit(novel), hit(theory), hit(book("C")), hit(theory)]
        XCTAssertEqual(
            AskEachBook.books(for: hits, chosen: nil).asked.map(\.title), ["A theory", "A novel", "C"]
        )
    }

    func test_labelsInBrackets() {
        XCTAssertEqual(
            LibraryChatTools.withoutMarksAroundLabels(
                "One ([book:0 chapter:3 para:12]). Two ([book:0 chapter:3]; [book:0 chapter:4 para:1]). "
                    + "Three (see [book:0 chapter:3])."
            ),
            "One [book:0 chapter:3 para:12]. Two [book:0 chapter:3] [book:0 chapter:4 para:1]. "
                + "Three (see [book:0 chapter:3])."
        )
        XCTAssertEqual(
            LibraryChatTools.withoutMarksAroundLabels("- [chapter:3 para:1] — Power\n- Time ([chapter:2])"),
            "- [chapter:3 para:1] Power\n- Time [chapter:2]"
        )
        XCTAssertEqual(LibraryChatTools.withoutCodes("Can&#x2019;t &#233; &#; &amp;"), "Can’t é &#; &amp;")
    }

    func test_everyChosenBookIsAskedUpToTheLimit() {
        let chosen = (1...14).map { book("Book \($0)") }
        let (asked, leftOut) = AskEachBook.books(for: [hit(chosen[13])], chosen: chosen)
        XCTAssertEqual(asked.count, AskEachBook.mostBooks)
        XCTAssertEqual(asked.first, chosen[13])
        XCTAssertEqual(leftOut, [chosen[11], chosen[12]])
    }

    func test_answersAndSilence() {
        let arendt = book("On Violence", by: "Hannah Arendt")
        XCTAssertEqual(
            AskEachBook.message(for: " Power is a group's. \n", from: arendt),
            "### On Violence\n\n*Hannah Arendt*\n\nPower is a group's."
        )
        XCTAssertEqual(
            AskEachBook.message(
                for: "Power.\n\n**Labels:** [book:0 chapter:3 para:1], [book:0 chapter:4]", from: book("X")
            ),
            "### X\n\nPower."
        )
        XCTAssertNil(AskEachBook.message(for: "Nothing.", from: arendt))
        XCTAssertNil(AskEachBook.message(for: "**NOTHING**", from: arendt))
        XCTAssertNil(AskEachBook.closing(answered: 2, silent: [], unread: [], leftOut: []))
        XCTAssertEqual(
            AskEachBook.closing(answered: 1, silent: [arendt], unread: [book("X")], leftOut: []),
            "Nothing about this in the closest passages of: On Violence.\n\n"
                + "Not indexed yet, so not asked: X."
        )
        XCTAssertEqual(
            AskEachBook.closing(
                answered: 1, silent: [], unread: [], leftOut: [], failed: [arendt], error: "Busy"
            ),
            "Couldn't get an answer (Busy) from: On Violence."
        )
    }
}
