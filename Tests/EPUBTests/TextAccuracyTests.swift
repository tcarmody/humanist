import XCTest
@testable import EPUB

final class TextAccuracyTests: XCTestCase {

    private func words(_ range: Range<Int>) -> [String] {
        range.map { "w\($0)" }
    }

    // MARK: - Edit distance

    /// The textbook algorithm, as a check on the fast one.
    private func slowDistance(_ a: [Int32], _ b: [Int32]) -> Int {
        var previous = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var current = [i + 1]
            for (j, y) in b.enumerated() {
                current.append(min(
                    current[j] + 1, previous[j + 1] + 1,
                    previous[j] + (x == y ? 0 : 1)
                ))
            }
            previous = current
        }
        return previous[b.count]
    }

    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (state >> 32) | (state << 32)
        }
    }

    func test_distance_matches_textbook_algorithm_on_random_input() {
        var random = SeededGenerator(state: 7)
        for _ in 0..<300 {
            let symbols = Int32.random(in: 2...6, using: &random)
            let a = (0..<Int.random(in: 0...300, using: &random)).map { _ in
                Int32.random(in: 0..<symbols, using: &random)
            }
            // Half the time, an edited copy rather than unrelated text.
            var b = a
            if Bool.random(using: &random) {
                b = (0..<Int.random(in: 0...300, using: &random)).map { _ in
                    Int32.random(in: 0..<symbols, using: &random)
                }
            } else {
                for _ in 0..<Int.random(in: 0...20, using: &random) where !b.isEmpty {
                    let at = Int.random(in: 0..<b.count, using: &random)
                    if Bool.random(using: &random) { b.remove(at: at) } else { b.insert(0, at: at) }
                }
            }
            XCTAssertEqual(
                EditDistance.distance(a, b, symbolCount: Int(symbols)),
                slowDistance(a, b)
            )
        }
    }

    func test_best_substring_matches_exhaustive_search() {
        var random = SeededGenerator(state: 11)
        for _ in 0..<40 {
            let text = (0..<30).map { _ in Int32.random(in: 0..<4, using: &random) }
            let pattern = (0..<8).map { _ in Int32.random(in: 0..<4, using: &random) }
            var best = Int.max
            for start in 0...text.count {
                for end in start...text.count {
                    best = min(best, slowDistance(pattern, Array(text[start..<end])))
                }
            }
            let found = EditDistance.bestSubstring(
                of: text, matching: pattern, symbolCount: 4
            )
            XCTAssertEqual(found.distance, best)
            XCTAssertEqual(slowDistance(pattern, Array(text[found.range])), best)
        }
    }

    // MARK: - Scores

    func test_identical_text_is_perfect() {
        let text = words(0..<200)
        let s = TextAccuracyScorer.score(actual: text, reference: text)
        XCTAssertEqual(s.characterErrorRate, 0)
        XCTAssertEqual(s.wordErrorRate, 0)
        XCTAssertEqual(s.readingOrderScore, 1)
        XCTAssertEqual(s.missingWords + s.extraWords + s.repeatedWords, 0)
    }

    func test_one_wrong_letter() {
        let s = TextAccuracyScorer.score(
            actual: ["the", "bcar", "sat"], reference: ["the", "bear", "sat"]
        )
        XCTAssertEqual(s.characterEdits, 1)
        XCTAssertEqual(s.referenceCharacters, 12)
        XCTAssertEqual(s.wordEdits, 1)
        XCTAssertEqual(s.missingWords, 1)
        XCTAssertEqual(s.extraWords, 1)
    }

    /// The case the unique-word score can't see: same words, wrong order.
    func test_swapped_halves_lower_order_but_lose_no_words() {
        let reference = words(0..<200)
        let actual = words(100..<200) + words(0..<100)
        let s = TextAccuracyScorer.score(actual: actual, reference: reference)
        XCTAssertEqual(s.missingWords, 0)
        XCTAssertEqual(s.extraWords, 0)
        XCTAssertEqual(s.readingOrderScore!, 0.5, accuracy: 0.01)
        XCTAssertGreaterThan(s.wordErrorRate!, 0.5)
    }

    /// Two columns read straight across, line by line.
    func test_interleaved_columns_lower_order() {
        let left = words(0..<200), right = words(200..<400)
        var actual: [String] = []
        for line in stride(from: 0, to: 200, by: 8) {
            actual += left[line..<(line + 8)] + right[line..<(line + 8)]
        }
        let s = TextAccuracyScorer.score(actual: actual, reference: left + right)
        XCTAssertLessThan(s.readingOrderScore!, 0.6)
        XCTAssertEqual(s.missingWords, 0)
    }

    func test_repeated_passage_is_counted() {
        let reference = words(0..<200)
        let actual = words(0..<100) + words(50..<100) + words(100..<200)
        let s = TextAccuracyScorer.score(actual: actual, reference: reference)
        XCTAssertEqual(s.repeatedWords, 50)
        XCTAssertEqual(s.wordEdits, 50)
        XCTAssertEqual(s.extraWords, 50)
        XCTAssertEqual(s.missingWords, 0)
    }

    func test_repeats_present_in_reference_are_not_counted() {
        let refrain = words(0..<20) + words(100..<130) + words(0..<20)
        let s = TextAccuracyScorer.score(actual: refrain, reference: refrain)
        XCTAssertEqual(s.repeatedWords, 0)
    }

    func test_empty_output_misses_everything() {
        let s = TextAccuracyScorer.score(actual: [], reference: words(0..<10))
        XCTAssertEqual(s.characterErrorRate, 1)
        XCTAssertEqual(s.wordErrorRate, 1)
        XCTAssertEqual(s.missingWordRate, 1)
        XCTAssertNil(s.readingOrderScore)
        XCTAssertNil(s.extraWordRate)
    }

    func test_empty_reference_has_no_rates() {
        let s = TextAccuracyScorer.score(actual: ["a"], reference: [])
        XCTAssertNil(s.characterErrorRate)
        XCTAssertNil(s.wordErrorRate)
    }

    func test_pooling_weighs_books_by_length() {
        let a = TextAccuracy(referenceWords: 900, wordEdits: 0)
        let b = TextAccuracy(referenceWords: 100, wordEdits: 100)
        XCTAssertEqual((a + b).wordErrorRate!, 0.1, accuracy: 1e-9)
    }

    // MARK: - Page samples

    func test_sample_is_found_inside_book() {
        var sample = words(400..<500)
        sample[30] = "wrong"
        sample.remove(at: 60)
        let found = TextAccuracyScorer.locate(
            sample: sample, in: words(0..<1000)
        )
        XCTAssertEqual(found?.range, 400..<500)
        XCTAssertEqual(found!.errorRate, 2.0 / 99, accuracy: 1e-9)
    }

    func test_unrelated_sample_is_not_found() {
        XCTAssertNil(TextAccuracyScorer.locate(
            sample: (0..<100).map { "x\($0)" }, in: words(0..<1000)
        ))
    }

    /// A mode that drops the last page must not be scored as perfect.
    func test_shared_range_covers_text_one_reading_dropped() {
        let book = words(0..<1000)
        let complete = words(400..<500)
        let truncated = words(400..<470)
        let range = TextAccuracyScorer.sharedRange(
            of: [truncated, complete], in: book
        )
        XCTAssertEqual(range, 400..<500)
        let s = TextAccuracyScorer.score(
            actual: truncated, reference: Array(book[range!])
        )
        XCTAssertEqual(s.missingWordRate!, 0.3, accuracy: 1e-9)
    }

    // MARK: - Comparable text

    func test_typesetting_differences_are_ignored() {
        XCTAssertEqual(
            ComparableText.words(in: "\u{201C}Don\u{2019}t\u{201D}\u{A0}o\u{FB03}ce 1990\u{2013}95 so\u{AD}ft end\u{2014}of"),
            ComparableText.words(in: "\"Don't\" office 1990-95 soft end \u{2014} of")
        )
    }

    func test_case_accents_and_punctuation_are_kept() {
        XCTAssertEqual(
            ComparableText.words(in: "Café, cafe Cafe"),
            ["Café,", "cafe", "Cafe"]
        )
        XCTAssertNotEqual(
            ComparableText.words(in: "ἀνήρ"), ComparableText.words(in: "ἁνήρ")
        )
    }

    func test_greek_elision_stays_one_word() {
        XCTAssertEqual(ComparableText.words(in: "δ\u{1FBD} ἄρ\u{2019}"), ["δ'", "ἄρ'"])
    }

    func test_combining_and_precomposed_accents_match() {
        XCTAssertEqual(
            ComparableText.words(in: "e\u{301}tude"),
            ComparableText.words(in: "\u{E9}tude")
        )
    }

    func test_xhtml_inline_tags_do_not_split_words() {
        let xhtml = """
        <?xml version="1.0"?><html><head><title>Skip me</title></head>
        <body><nav><ol><li>Contents</li></ol></nav><!-- a > b -->
        <h1>One</h1><p title="a > b"><em>Ital</em>ic<strong>,</strong> x<br/>y</p>\
        <p>note<sup><a href="#n1">1</a></sup> R&amp;D caf&#xE9; &mdash;</p></body></html>
        """
        XCTAssertEqual(
            ComparableText.words(in: ComparableText.plainText(fromXHTML: xhtml)),
            ["One", "Italic,", "x", "y", "note", "1", "R&D", "café", "\u{2014}"]
        )
    }

    func test_nested_skipped_elements_end_at_the_outer_close() {
        let text = ComparableText.plainText(
            fromXHTML: "<p>a</p><svg><svg>x</svg>y</svg><p>b</p>"
        )
        XCTAssertEqual(ComparableText.words(in: text), ["a", "b"])
    }
}
