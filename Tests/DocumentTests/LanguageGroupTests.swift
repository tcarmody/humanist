import XCTest
@testable import Document

final class LanguageGroupTests: XCTestCase {

    func test_every_form_of_english_is_one_language() {
        for code in ["en", "en-US", "en-us", "en_GB", "eng", "ENG", "English", " en "] {
            XCTAssertEqual(LanguageGroup.code(for: code), "en", code)
        }
    }

    func test_catalog_codes_match_the_short_ones() {
        XCTAssertEqual(LanguageGroup.code(for: "fre"), "fr")
        XCTAssertEqual(LanguageGroup.code(for: "fra"), "fr")
        XCTAssertEqual(LanguageGroup.code(for: "ger"), "de")
        XCTAssertEqual(LanguageGroup.code(for: "lat"), "la")
        XCTAssertEqual(LanguageGroup.code(for: "zh-Hant-TW"), "zh")
    }

    func test_ancient_greek_stays_apart_from_modern() {
        XCTAssertEqual(LanguageGroup.code(for: "grc"), "grc")
        XCTAssertEqual(LanguageGroup.code(for: "grc-x-koine"), "grc")
        XCTAssertEqual(LanguageGroup.code(for: "ell"), "el")
    }

    func test_codes_that_name_no_language_are_left_out() {
        XCTAssertEqual(
            LanguageGroup.codes(for: ["", "und", "UND", "mul", "en-US", "eng", "la"]),
            ["en", "la"]
        )
    }

    func test_several_languages_in_one_place_are_told_apart() {
        XCTAssertEqual(LanguageGroup.codes(for: ["eng;ger", "fr, la"]), ["en", "de", "fr", "la"])
    }

    func test_unknown_codes_are_kept_rather_than_dropped() {
        XCTAssertEqual(LanguageGroup.code(for: "xx-weird"), "xx")
        XCTAssertEqual(LanguageGroup.code(for: "klingonese"), "klingonese")
    }
}
