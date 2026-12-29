import AppKit
import Document
@testable import EPUB
import XCTest
@testable import OCR
@testable import Pipeline

final class PageWordsTests: XCTestCase {

    private func words(_ markup: String) -> [PageWord] {
        PageWords.words(in: markup, range: NSRange(location: 0, length: (markup as NSString).length))
    }

    func test_words_are_found_between_tags_with_their_place() {
        let markup = "<p class=\"x\">“Hello,” said <em>Mr.</em> O&#8217;Neil&amp;Co.</p>"
        let found = words(markup)
        XCTAssertEqual(found.map(\.text), ["Hello", "said", "Mr", "O\u{2019}Neil&Co"])
        XCTAssertEqual((markup as NSString).substring(with: found[0].range), "Hello")
        XCTAssertEqual((markup as NSString).substring(with: found[3].range), "O&#8217;Neil&amp;Co")
        XCTAssertTrue(found.allSatisfy(\.isWhole))
    }

    func test_a_word_with_a_tag_inside_cannot_be_replaced() {
        let found = words("<p>Wor<em>d</em> <b>two</b></p>")
        XCTAssertEqual(found.map(\.text), ["Word", "two"])
        XCTAssertEqual(found.map(\.isWhole), [false, true])
    }

    func test_note_marks_and_code_are_left_out() {
        let found = words(
            "<p>word<a epub:type=\"noteref\" href=\"#n\">1</a> next</p><pre>let x</pre><p>end</p>"
        )
        XCTAssertEqual(found.map(\.text), ["word", "next", "end"])
    }

    func test_blocks_and_dashes_end_a_word() {
        XCTAssertEqual(
            words("<p>one</p><p>two\u{2014}three<br/>four well-known</p>").map(\.text),
            ["one", "two", "three", "four", "well-known"]
        )
    }

    func test_a_hyphen_between_numbers_ends_a_word() {
        XCTAssertEqual(
            words("<p>earl (1861-1907) half-way 12-inch</p>").map(\.text),
            ["earl", "1861", "1907", "half-way", "12-inch"]
        )
        XCTAssertEqual(PageWords.split("(1861-1907),"), ["1861", "1907"])
    }

    func test_a_range_that_ends_inside_a_tag_is_safe() {
        let markup = "<p>one two</p>"
        XCTAssertEqual(
            PageWords.words(in: markup, range: NSRange(location: 0, length: 12)).map(\.text),
            ["one", "two"]
        )
    }
}

final class WordAlignmentTests: XCTestCase {

    private func aligned(_ text: String, _ reading: String) -> [String?] {
        let t = text.split(separator: " ").map(String.init)
        let r = reading.split(separator: " ").map(String.init)
        return WordAlignment.align(t, r).map { $0.map { r[$0].joined(separator: " ") } }
    }

    func test_one_misread_word_is_paired_with_its_other_reading() {
        XCTAssertEqual(
            aligned("the quick brawn fox jumps over", "the quick brown fox jumps over"),
            ["the", "quick", "brown", "fox", "jumps", "over"]
        )
    }

    func test_a_split_word_is_paired_with_the_joined_one() {
        let out = aligned("we saw some thing in the dark", "we saw something in the dark")
        XCTAssertEqual(out[2], "something")
        XCTAssertEqual(out[3], "something")
    }

    func test_blocks_in_another_order_still_match() {
        let left = "alpha beta gamma delta epsilon zeta"
        let right = "one two three four five six"
        XCTAssertEqual(
            aligned("\(left) \(right)", "\(right) \(left)").compactMap(\.self),
            "\(left) \(right)".split(separator: " ").map(String.init)
        )
    }

    func test_words_the_reading_lacks_have_nothing() {
        let out = aligned("a b c d extra words here e f g h", "a b c d e f g h")
        XCTAssertEqual(out[4...6].compactMap(\.self), [])
    }

    func test_errors_at_both_ends_are_paired() {
        XCTAssertEqual(
            aligned("tbe cat sat on the rnat", "the cat sat on the mat"),
            ["the", "cat", "sat", "on", "the", "mat"]
        )
    }

    func test_empty_input() {
        XCTAssertEqual(aligned("", "a b"), [])
        XCTAssertEqual(aligned("a b", ""), [nil, nil])
    }
}

final class ProofreaderTests: XCTestCase {

    private let lexicon: Set<String> = [
        "the", "ship", "left", "port", "in", "may", "with", "forty", "men", "on",
        "board", "and", "something", "sailed", "home", "hip",
    ]

    /// Lays each line out as evenly spaced words.
    private func reading(_ lines: String...) -> [[ReadWord]] {
        lines.enumerated().map { row, line in
            line.split(separator: " ").enumerated().map { column, word in
                ReadWord(text: String(word), box: CGRect(
                    x: 0.1 + Double(column) * 0.08, y: 0.9 - Double(row) * 0.03,
                    width: 0.07, height: 0.02
                ))
            }
        }
    }

    private func doubts(
        _ text: String, vision: [[ReadWord]], second: [[ReadWord]]?
    ) -> [DoubtfulWord] {
        Proofreader.doubts(
            in: text, ranges: [NSRange(location: 0, length: (text as NSString).length)],
            vision: vision, second: second, isKnown: { lexicon.contains($0.lowercased()) }
        )
    }

    func test_a_year_the_second_reader_reads_otherwise_is_doubtful() throws {
        let text = "<p>The ship left port in 1006 with forty men on board.</p>"
        let found = doubts(
            text,
            vision: reading("The ship left port in 1006", "with forty men on board."),
            second: reading("The ship left port in 1906", "with forty men on board.")
        )
        let word = try XCTUnwrap(found.first)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(word.text, "1006")
        XCTAssertEqual(word.readings, ["1906"])
        XCTAssertEqual(word.reason, .readDifferently)
        XCTAssertEqual(word.box?.minX ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual((text as NSString).substring(with: word.range), "1006")
    }

    func test_nonsense_from_the_second_reader_does_not_cast_doubt() {
        XCTAssertEqual(doubts(
            "<p>The ship left port in May with forty men.</p>",
            vision: reading("The ship left port in May with forty men."),
            second: reading("The sh1qp left port in May with forty men.")
        ), [])
    }

    func test_a_word_both_readers_agree_on_is_doubtful_only_outside_the_dictionary() {
        let lines = reading("The ship left Portsea in May with forty men.")
        let found = doubts(
            "<p>The ship left Portsea in May with forty men.</p>", vision: lines, second: lines
        )
        XCTAssertEqual(found.map(\.text), ["Portsea"])
        XCTAssertEqual(found.first?.reason, .notInDictionary)
    }

    func test_text_from_another_engine_needs_both_readers_against_it() {
        let text = "<p>The ship left port in May with forty hip on board and sailed home.</p>"
        let vision = reading("The ship left port in May with forty men on board and sailed home.")
        let both = doubts(text, vision: vision, second: vision)
        XCTAssertEqual(both.map(\.text), ["hip"])
        XCTAssertEqual(both.first?.readings, ["men"])
        let one = doubts(
            text, vision: vision,
            second: reading("The ship left port in May with forty hip on board and sailed home.")
        )
        XCTAssertEqual(one, [])
    }

    func test_a_word_broken_at_the_end_of_a_line_is_joined() {
        let lines = reading("The men left some-", "thing on board and sailed home.")
        XCTAssertEqual(doubts(
            "<p>The men left something on board and sailed home.</p>",
            vision: lines, second: lines
        ), [])
    }

    func test_without_a_second_reader_the_text_is_checked_against_vision() {
        let found = doubts(
            "<p>The ship left port in May with forty hip on board and sailed home.</p>",
            vision: reading("The ship left port in May with forty men on board and sailed home."),
            second: nil
        )
        XCTAssertEqual(found.map(\.text), ["hip"])
    }

    func test_table_cells_in_another_order_keep_their_own_place() {
        let lines = reading("1901 25 left 31", "1902 26 port 32")
        let found = doubts(
            "<p>1901 1902</p><p>25 26</p><p>left port</p><p>31 32</p>",
            vision: lines, second: reading("1901 28 left 31", "1902 26 port 32")
        )
        XCTAssertEqual(found.map(\.text), ["25"])
        XCTAssertEqual(found.first?.readings, ["28"])
        XCTAssertEqual(found.first?.box?.minX ?? 0, 0.18, accuracy: 0.001)
    }

    func test_a_neighbour_glued_on_by_the_second_reader_is_no_doubt() {
        var second = reading("The ship left port in May with forty men.")
        second[0][2] = ReadWord(text: "left,port", box: second[0][2].box.union(second[0][3].box))
        second[0].remove(at: 3)
        XCTAssertEqual(doubts(
            "<p>The ship left port in May with forty men.</p>",
            vision: reading("The ship left port in May with forty men."), second: second
        ), [])
    }

    func test_letters_in_place_of_digits_are_close_to_the_number() {
        XCTAssertLessThan(WordAlignment.difference("roo6", "1906"), 0.3)
        XCTAssertGreaterThan(WordAlignment.difference("room", "1906"), 0.6)
    }

    func test_a_neighbour_read_in_its_place_is_no_doubt() {
        var second = reading("The ship left port in May with forty men.")
        second[0][3].text = "something"
        XCTAssertEqual(doubts(
            "<p>The ship left port in May with forty men.</p>",
            vision: reading("The ship left port in May with forty men."), second: second
        ), [])
    }

    func test_lost_accents_and_half_words_are_no_doubt() {
        XCTAssertEqual(doubts(
            "<p>The ship left Málaga in May with something on board.</p>",
            vision: reading("The ship left Málaga in May with something on board."),
            second: reading("The ship left Malaga in May with some on board.")
        ).filter { $0.reason != .notInDictionary }, [])
    }

    func test_two_words_run_together_are_doubtful() {
        let found = doubts(
            "<p>The ship left port withforty men on board.</p>",
            vision: reading("The ship left port withforty men on board."),
            second: [[
                ("The", 0.1), ("ship", 0.18), ("left", 0.26), ("port", 0.34),
            ].map { ReadWord(text: $0.0, box: CGRect(x: $0.1, y: 0.9, width: 0.07, height: 0.02)) }
                + [("with", 0.42), ("forty", 0.456)].map {
                    ReadWord(text: $0.0, box: CGRect(x: $0.1, y: 0.9, width: 0.034, height: 0.02))
                } + [("men", 0.5), ("on", 0.58), ("board", 0.66)].map {
                    ReadWord(text: $0.0, box: CGRect(x: $0.1, y: 0.9, width: 0.07, height: 0.02))
                }]
        )
        XCTAssertEqual(found.map(\.text), ["withforty"])
        XCTAssertEqual(found.first?.readings, ["with forty"])
        XCTAssertEqual(found.first?.reason, .readDifferently)
    }

    func test_a_misreading_both_readers_make_is_doubtful() {
        let lines = reading("The ship sailed hoine in May with Portsea inen on the 2oth.")
        let found = doubts(
            "<p>The ship sailed hoine in May with Portsea inen on the 2oth.</p>",
            vision: lines, second: lines
        )
        XCTAssertEqual(found.map(\.text), ["hoine", "Portsea", "inen", "2oth"])
        XCTAssertEqual(
            found.map(\.reason), [.likelyMisread, .notInDictionary, .likelyMisread, .likelyMisread]
        )
        XCTAssertEqual(found.map(\.readings), [["home"], [], ["men"], ["20th"]])
    }

    func test_money_and_section_numbers_are_not_misreadings() {
        for word in ["10l", "12s", "288a", "3rd", "21st", "1,000"] {
            XCTAssertNil(LikelyWord.repair(word) { _ in false }, word)
        }
        XCTAssertEqual(LikelyWord.repair("186o") { _ in false }, "1860")
    }

    func test_a_paragraph_that_runs_over_a_page_is_checked_on_both() {
        let before = "<p>Nobody knew why. The ship left port in 1006 with forty</p>"
        let text = before + "<p>men on board and sailed home.</p>"
        let lines = reading("left port in 1906 with forty", "men on board and sailed home.")
        let found = Proofreader.doubts(
            in: text,
            ranges: [NSRange(
                location: (before as NSString).length, length: (text as NSString).length - (before as NSString).length
            )],
            carriedOver: NSRange(location: 0, length: (before as NSString).length),
            vision: lines, second: lines, isKnown: { lexicon.contains($0.lowercased()) }
        )
        // "Nobody knew why" is on the page before.
        XCTAssertEqual(found.map(\.text), ["1006"])
    }

    func test_the_end_of_a_paragraph_printed_on_the_next_page_is_left_out() {
        let lines = reading("The ship left port in May with", "12 A HISTORY")
        XCTAssertEqual(doubts(
            "<p>The ship left port in May with forty gallant sailormen.</p>",
            vision: lines, second: lines
        ).map(\.text), [])
    }

    /// Scores the real thing on proofread scans. Set
    /// HUMANIST_PROOF_IMAGES to a folder of page images and
    /// HUMANIST_PROOF_OUT to a file for the result. HUMANIST_PROOF_TEXT
    /// may name a JSON file of page name to text from another engine.
    func test_probe_on_scans() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["HUMANIST_PROOF_IMAGES"], let out = env["HUMANIST_PROOF_OUT"]
        else { throw XCTSkip("needs scans") }
        let given = try env["HUMANIST_PROOF_TEXT"].map {
            try JSONDecoder().decode([String: String].self, from: Data(contentsOf: URL(fileURLWithPath: $0)))
        }
        struct Page: Codable {
            var page: String
            var paragraphs: [[Word]]
            struct Word: Codable { var text: String; var reason: String?; var readings: [String] }
        }
        let checker = NSSpellChecker.shared
        func isKnown(_ word: String) -> Bool {
            checker.checkSpelling(
                of: word, startingAt: 0, language: "en", wrap: false,
                inSpellDocumentWithTag: 0, wordCount: nil
            ).location == NSNotFound
        }
        var pages: [Page] = []
        for url in try FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil
        ).sorted(by: { $0.path < $1.path }) {
            guard let image = NSImage(contentsOf: url)?
                .cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let paragraphs: [String]
            if let given {
                guard let text = given[name] else { continue }
                paragraphs = text.split(separator: "\n").map(String.init)
            } else {
                let seen = try await VisionOCREngine().recognize(image: image, hints: OCRHints())
                paragraphs = PDFToEPUBPipeline.reflow(pageResults: [PageObservations(
                    pageIndex: 0, pageBounds: CGSize(width: image.width, height: image.height),
                    observations: seen.observations
                )]).blocks.compactMap { block in
                    switch block {
                    case .paragraph(let runs), .heading(_, let runs):
                        return runs.map(\.text).joined()
                    default: return nil
                    }
                }
            }
            let markup = paragraphs.map { "<p>\(XMLEscape.text($0))</p>" }.joined()
            let reading = try await Proofreader().read(image, languages: [.en])
            let found = Proofreader.doubts(
                in: markup, ranges: [NSRange(location: 0, length: (markup as NSString).length)],
                vision: reading.vision, second: reading.second, isKnown: isKnown
            )
            let byPlace = Dictionary(found.map { ($0.range.location, $0) }, uniquingKeysWith: { a, _ in a })
            var start = 0
            pages.append(Page(page: name, paragraphs: paragraphs.map { paragraph in
                let length = ("<p>\(XMLEscape.text(paragraph))</p>" as NSString).length
                defer { start += length }
                return PageWords.words(in: markup, range: NSRange(location: start, length: length)).map {
                    let doubt = byPlace[$0.range.location]
                    return .init(text: $0.text, reason: doubt.map { "\($0.reason)" }, readings: doubt?.readings ?? [])
                }
            }))
        }
        try JSONEncoder().encode(pages).write(to: URL(fileURLWithPath: out))
    }
}
