import XCTest
@testable import LibraryIndexing

final class FirstPublishedTests: XCTestCase {

    private func year(_ body: String) -> Int? {
        FirstPublished.year(onPage: "<html><head><title>1500</title></head><body>\(body)</body></html>")
    }

    func test_theEarliestDateOfTheText() {
        XCTAssertEqual(year("""
            <p>First published in Great Britain in 1962 by Faber</p>
            <p>This edition &#169; 2009</p><p>ISBN 978-0-14-191234-1</p>
            """), 1962)
        XCTAssertEqual(year("<p>Copyright © 1995, 1977 by Alan Sheridan</p>"), 1977)
        XCTAssertEqual(year("""
            <p>Originally published in German as<br/><i>Sein und Zeit</i></p>
            <p>Originally published in 1927. All rights reserved.</p>
            """), 1927)
    }

    func test_yearsOfLivesAndNumbersAreNotDates() {
        XCTAssertEqual(year("""
            <p>Copyright © 2001 The Estate of Virginia Woolf (1882–1941)</p>
            <p>Woolf, Virginia, 1882-1941.</p><p>LCCN 1962012345</p>
            """), 2001)
        XCTAssertEqual(year("<p>© Kafka, Franz, 1883– . Schocken, 1998</p>"), 1998)
    }

    func test_otherPagesHaveNoYear() {
        XCTAssertNil(year("<p>It was first noticed in 1789, in Paris.</p>"))
        XCTAssertNil(year("<p>All rights reserved.</p>"))
    }
}
