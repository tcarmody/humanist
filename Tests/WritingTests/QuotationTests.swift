import Foundation
@testable import Writing
import XCTest

final class QuotationTests: XCTestCase {

    private let source = UUID()

    private func note(_ pages: String) -> DraftSpan {
        .note([[DraftSpan("See "), .cite(Citation(source, pages: pages)), DraftSpan(".")]])
    }

    func test_quotationsTakeTheNextCitation() {
        let blocks = [
            DraftBlock(.paragraph, [
                DraftSpan("He calls it \u{201C}play\u{201D} and \u{201C}a bridge that "),
                DraftSpan("nobody", .italic),
                DraftSpan(" crosses twice\u{201D}; elsewhere \"the river is never the same,\" he adds."),
                note("12"), DraftSpan(" Others say \u{201C}all of this is wrong.\u{201D}"),
            ]),
            DraftBlock(.paragraph, [DraftSpan("As the preface has it:"), note("iv")]),
            DraftBlock(.quotation, "First part of it."),
            DraftBlock(.quotation, "Second part."),
            DraftBlock(.paragraph, [
                DraftSpan("Text."),
                .note([[
                    DraftSpan("\u{201C}A Title of an Article,\u{201D} 1990. But \u{201C}water has no memory at all\u{201D} ("),
                    .cite(Citation(source, pages: "9")), DraftSpan(")."),
                ], [DraftSpan("\u{201C}Another Title of an Article.\u{201D}")]]),
            ]),
        ]
        let found = blocks.quotations
        XCTAssertEqual(found.map(\.text), [
            "a bridge that nobody crosses twice", "the river is never the same,", "all of this is wrong.",
            "First part of it.\nSecond part.", "A Title of an Article,", "water has no memory at all",
        ])
        XCTAssertEqual(found.map { $0.citation?.pages }, ["12", "12", nil, "iv", "9", "9"])
        XCTAssertEqual(found.map(\.isSetOff), [false, false, false, true, false, false])
    }

    private let text = QuotableText(paragraphs: [
        "The bridge was old. Nobody who crossed it once would cross it again, and the ferryman\u{2019}s boat "
            + "lay idle through the long summer.",
        "In the village they spoke of it na\u{EF}vely, as people speak of weather: it was there, it had always "
            + "been there, and some day it would fall.",
        "The bridge was old. So was the road.",
    ])

    func test_exactInSpiteOfMarksAndOmissions() {
        XCTAssertEqual(text.find("nobody who crossed it once would cross it again"), .exact([0...0]))
        XCTAssertEqual(text.find("[S]ome day it would fall. The bridge was old"), .exact([1...2]))
        XCTAssertEqual(text.find("the ferryman's boat lay idle . . . In the village they spoke of it naively"), .exact([0...1]))
        XCTAssertEqual(text.find("they spoke of it [\u{2026}] as people speak of weather"), .exact([1...1]))
        XCTAssertEqual(text.find("[The bridge] had always been there"), .exact([1...1]))
        XCTAssertEqual(text.find("The bridge was old."), .exact([0...0, 2...2]))
        let numbered = QuotableText(paragraphs: ["Water forgets. 12 It has no memory, 3", "4 and no 1914 regrets at all. 5"])
        XCTAssertEqual(numbered.find("Water forgets. It has no memory, and no regrets at all."), .exact([0...1]))
        XCTAssertEqual(numbered.find("Water forgets. It has no memory"), .exact([0...0]))
    }

    func test_whatDiffers() {
        XCTAssertEqual(
            text.find("Nobody who crossed it once would ever cross it twice, and the ferryman\u{2019}s boat"),
            .differs(0...0, [.init(quoted: "ever", source: ""), .init(quoted: "twice", source: "again")])
        )
        XCTAssertEqual(
            text.find("as people speak of weather: it had always been there"),
            .differs(1...1, [.init(quoted: "", source: "it was there")])
        )
        XCTAssertEqual(
            text.find("lay idle through the long winter"),
            .differs(0...0, [.init(quoted: "winter", source: "summer")])
        )
        XCTAssertEqual(text.find("The road to the city was long and full of carts"), .missing)
        XCTAssertEqual(text.find("\u{2026}"), .missing)
        XCTAssertEqual(QuotableText(paragraphs: []).find("any words at all"), .missing)
    }

    func test_aWholeBookIsSearchedQuickly() {
        var seed: UInt64 = 7
        func word() -> String {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let draw = Double(seed >> 33) / Double(UInt64(1) << 31)
            return "w\(Int(pow(8000, draw)))"
        }
        let paragraphs = (0..<1500).map { _ in (0..<100).map { _ in word() }.joined(separator: " ") }
        let start = Date()
        let book = QuotableText(paragraphs: paragraphs)
        for number in stride(from: 10, to: 1500, by: 100) {
            let words = paragraphs[number].split(separator: " ")
            XCTAssertEqual(book.find(words[20..<60].joined(separator: " ")), .exact([number...number]))
            var changed = words[20..<60].map(String.init)
            changed[10] = "other"
            XCTAssertEqual(
                book.find(changed.joined(separator: " ")),
                .differs(number...number, [.init(quoted: "other", source: String(words[30]))])
            )
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    func test_pages() {
        func check(_ pages: String, _ first: String, _ last: String) -> Bool? {
            QuotableText.isCited(pages, from: first, to: last)
        }
        XCTAssertEqual(check("45", "44", "45"), true)
        XCTAssertEqual(check("46", "44", "45"), false)
        XCTAssertEqual(check("201\u{2013}3", "203", "203"), true)
        XCTAssertEqual(check("12, 45\u{2013}46", "46", "47"), true)
        XCTAssertEqual(check("xiv", "xiii", "xiv"), true)
        XCTAssertEqual(check("14", "xiii", "xiv"), false)
        XCTAssertNil(check("chap. 3", "13", "14"))
        XCTAssertNil(check("", "13", "14"))
    }
}
