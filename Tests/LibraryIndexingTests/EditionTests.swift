import XCTest
@testable import LibraryIndexing

final class EditionTests: XCTestCase {
    private typealias Row = EditionMatcher.Row

    private let first = [
        "The ferryman Anselm untied his boat before dawn.",
        "Nobody in Harrowgate had paid him since Michaelmas.",
        "He counted eleven coins, and then the river took them.",
        "His daughter Brigid called from the landing.",
        "By noon the millstream had swallowed the orchard wall.",
    ]

    func test_matchesSplitAndMissingParagraphs() {
        let second = [
            "A note on this edition by its printer.",
            "The ferryman Anselm untied his boat before dawn. Nobody in Harrowgate had paid him since Michaelmas.",
            "He counted eleven coins,", "and then the river took them.",
            "By noon the millstream had swallowed the orchard wall.",
        ]
        let rows = EditionMatcher.match(first, second)
        let pairs = rows.filter(\.isPair)
        XCTAssertEqual(pairs.map(\.left), [0..<2, 2..<3, 4..<5])
        XCTAssertEqual(pairs.map(\.right), [1..<2, 2..<4, 4..<5])
        // Every paragraph once, in order.
        XCTAssertEqual(rows.flatMap { Array($0.left) }, Array(first.indices))
        XCTAssertEqual(rows.flatMap { Array($0.right) }, Array(second.indices))
    }

    /// One long paragraph that shares a few words with the start of the other
    /// book and much with its end is beside the end only.
    func test_aParagraphIsNotMatchedToHalfTheBook() {
        let far = (0..<12).map { "filler\($0) padding\($0) sundry\($0) oddment\($0)" }
        let end = "Brigid called Anselm home from the landing while eleven lanterns burned along the orchard wall"
        let first = ["Harrowgate millstream ferryman. Michaelmas coins river. " + end]
        let second = ["Harrowgate millstream ferryman", "Michaelmas coins river"] + far + [end]
        for (left, right) in [(first, second), (second, first)] {
            let pairs = EditionMatcher.match(left, right).filter { $0.isPair && $0.isSure }
            XCTAssertEqual(pairs.count, 1)
            XCTAssertEqual(pairs.map { $0.left.count + $0.right.count }, [2])
        }
    }

    func test_keepsWhatTheUserMatched() {
        let rows = EditionMatcher.match(first, first, points: [.init(left: 1, right: 3)])
        XCTAssertTrue(rows.contains { $0.left.contains(1) && $0.right.contains(3) })
        XCTAssertEqual(rows.flatMap { Array($0.right) }, Array(first.indices))
        XCTAssertEqual(EditionMatcher.match([], []), [])
        XCTAssertEqual(EditionMatcher.match(["a"], []).filter(\.isPair), [])
    }

    func test_keepsOnlyPlainMarkup() {
        XCTAssertEqual(
            EditionText.plainHTML("<p class=\"x\">A <i onclick=\"y()\">b</i> &amp; <a href=\"z\">c</a><img src=\"q\"/>\u{3E}</p>"),
            "A <i>b</i> &amp; c&gt;"
        )
        XCTAssertEqual(
            EditionText.plainHTML("<blockquote><p>One</p>\n<p>Two<br/>three</p></blockquote>"),
            "One<br>\nTwo<br>three"
        )
        XCTAssertEqual(EditionText.plainHTML("a</b><em>b<script>"), "a<em>b</em>")
    }
}
