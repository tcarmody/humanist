import XCTest
@testable import Writing

final class ReferencesTests: XCTestCase {

    func test_readingAList() {
        let list = References.read([
            DraftBlock(.heading(1), "Bibliography 2020"),
            DraftBlock(.paragraph, "Books I have used most, by topic."),
            DraftBlock(.paragraph, "Ong, Walter J. Orality and Literacy. London: Methuen, 1982."),
            DraftBlock(.paragraph, "———. The Presence of the Word. New Haven: Yale University Press, 1967."),
        ])
        XCTAssertEqual(list.count, 2)
        XCTAssertEqual(References.read([
            DraftBlock(.paragraph, "December 27, 2026 · Ann Smith"),
            DraftBlock(.listItem(isNumbered: false, level: 0), "Smith, Ann. “Margins.” PhD diss. (Add year.)"),
        ]).count, 1)
        XCTAssertTrue(list[1].hasPrefix("Ong, Walter J."))
        XCTAssertTrue(list[1].contains("Presence of the Word"))
    }

    func test_findingTheBook() {
        let ong = UUID(), presence = UUID(), eco = UUID(), other = UUID()
        let books = [
            References.Book(id: ong, title: "Orality and Literacy: The Technologizing of the Word", author: "Walter J. Ong"),
            References.Book(id: presence, title: "The Presence of the Word", author: "Ong, Walter"),
            References.Book(id: eco, title: "L’œuvre ouverte", author: "Umberto Éco"),
            References.Book(id: other, title: "Literacy", author: "Jane Smith"),
        ]
        XCTAssertEqual(References.book(
            for: "Ong, Walter J. Orality and Literacy. London: Methuen, 1982.", in: books), ong)
        XCTAssertEqual(References.book(
            for: "Ong, Walter J. Presence of the Word. New Haven, 1967.", in: books), presence)
        XCTAssertEqual(References.book(for: "Eco, Umberto. L'œuvre ouverte. Paris, 1965.", in: books), eco)
        let gay = References.Book(id: UUID(), title: "Nietzsche: The Gay Science", author: "Friedrich Nietzsche")
        XCTAssertNil(References.book(for: "Nietzsche, Friedrich. Ecce Homo. 1908.", in: [gay]))
        XCTAssertNotNil(References.book(for: "Nietzsche, Friedrich. The Gay Science. 1882.", in: [gay]))
        XCTAssertNil(References.book(for: "Goody, Jack. Literacy in Traditional Societies. 1968.", in: books))
    }
}
