import CoreGraphics
import Document
import OCR
import XCTest
@testable import Pipeline

/// Pages here are drawn with a black box for each letter, and a mark with
/// the outline of its digit, because the shape decides what counts.
final class NoteMarkFinderTests: XCTestCase {
    private let size = CGSize(width: 1000, height: 1400)

    func test_lostMark_isWrittenIntoTheLine() async {
        let out = await mark(
            [Line("the FISHERIES, of the sea", marks: [1: "1"], y: 600)],
            notes: ["1 See the report."]
        )
        XCTAssertEqual(out.first, "the FISHERIES,¹ of the sea")
    }

    func test_markReadAsAnApostrophe_isReplaced() async {
        let out = await mark(
            [Line("we re-examined the ' ships", marks: [2: "1"], y: 600, drawn: "we re-examined the ships")],
            notes: ["1 See the report."]
        )
        XCTAssertEqual(out.first, "we re-examined the¹ ships")
    }

    func test_markReadAsPartOfAFigure_isRaisedAgain() async {
        let out = await mark(
            [
                Line("Iron 641 tons", marks: [1: "1"], y: 500, drawn: "Iron 64 tons"),
                Line("Coal 8512 tons", marks: [1: "2"], y: 600, drawn: "Coal 851 tons"),
                Line("Lead 401 tons", marks: [:], y: 700),
            ],
            notes: ["1 Weekly.", "2 Yearly."]
        )
        XCTAssertEqual(Array(out.prefix(3)), ["Iron 64¹ tons", "Coal 851² tons", "Lead 401 tons"])
    }

    func test_pageWithoutNumberedNotes_isLeftAlone() async {
        let lines = [Line("the ships of the sea", marks: [1: "1"], y: 600)]
        let out = await mark(lines, notes: ["See the report."])
        XCTAssertEqual(out.first, "the ships of the sea")
    }

    func test_moreMarksThanNotes_areNotGuessed() async {
        let out = await mark(
            [Line("the ships of the sea", marks: [1: "1", 3: "1"], y: 600)],
            notes: ["1 See the report."]
        )
        XCTAssertEqual(out.first, "the ships of the sea")
    }

    func test_shapeThatIsNotTheNumber_isNotUsed() async {
        let out = await mark(
            [Line("the ships of the sea", marks: [1: "2"], y: 600)],
            notes: ["1 See the report."]
        )
        XCTAssertEqual(out.first, "the ships of the sea")
    }

    func test_noteNumbers_passOverOtherFigures() {
        func numbers(_ texts: [String]) -> [Int] {
            NoteMarkFinder.noteNumbers(in: texts.enumerated().map {
                TextObservation(
                    text: $0.element, confidence: 1,
                    box: CGRect(x: 0.1, y: 0.25 - Double($0.offset) * 0.03, width: 0.5, height: 0.02)
                )
            })
        }
        XCTAssertEqual(numbers(["1 See above.", "and so on", "2 See below."]), [1, 2])
        XCTAssertEqual(numbers(["40 tons of iron", "1 See above.", "2 See below."]), [1, 2])
        XCTAssertEqual(numbers(["See above."]), [])
    }

    func test_apostrophes_areNotTakenForAOne() async {
        let out = await mark(
            [Line("the ships’ crews of the sea,", marks: [1: "’", 5: "1"], y: 600, drawn: "the ships crews of the sea,")],
            notes: ["1 See the report."]
        )
        XCTAssertEqual(out.first, "the ships’ crews of the sea,¹")
    }

    func test_twoMarksAndOneFalseTwo_onlyTheOneIsMatched() async {
        let out = await mark(
            [Line("the ships of the sea", marks: [1: "1", 2: "2", 3: "2"], y: 600)],
            notes: ["1 See the report.", "2 See below."]
        )
        XCTAssertEqual(out.first, "the ships¹ of the sea")
    }

    func test_oneReadAsAnExclamationMark_isReplaced() {
        XCTAssertEqual(NoteMarkFinder.marked("Voyages.!", with: 1), "Voyages.¹")
        XCTAssertEqual(NoteMarkFinder.marked("Stop!", with: 1), "Stop!¹")
    }

    func test_shortFigure_keepsItsMark() async {
        let out = await mark(
            [Line("401", marks: [0: "1"], y: 600, drawn: "40")], notes: ["1 Estimated."]
        )
        XCTAssertEqual(out.first, "40¹")
    }

    func test_tableCell_getsItsMark_howeverTheTableWasRead() {
        let box = CGRect(x: 0.1, y: 0.4, width: 0.6, height: 0.2)
        func table(_ cells: [String]) -> PageTable {
            PageTable(box: box, rows: [cells.map { TableCell(runs: [InlineRun($0)]) }])
        }
        func cells(_ cells: [String], word: String) -> [String]? {
            let words = word.components(separatedBy: " ").enumerated().map {
                ReadWord(text: $0.element, box: CGRect(x: 0.2 + Double($0.offset) * 0.03, y: 0.5, width: 0.02, height: 0.01))
            }
            return NoteMarkFinder.write(
                [.init(line: 0, word: words.count - 1, number: 1)], of: [words],
                into: [], tables: [table(cells)]
            ).tables.first?.texts
        }
        XCTAssertEqual(cells(["220", "64 ½", "836"], word: "64 1"), ["220", "64¹", "836"])
        XCTAssertEqual(cells(["220", "40 1", "836"], word: "401"), ["220", "40¹", "836"])
        XCTAssertEqual(cells(["220", "512", "836"], word: "5121"), ["220", "512¹", "836"])
        // Which of the two is meant is not known.
        XCTAssertEqual(cells(["64", "64", "836"], word: "641"), ["64", "64", "836"])
    }

    // MARK: - Helpers

    private struct Line {
        var words: [String]
        /// What the printed page has, when it was read differently.
        var drawn: [String]
        /// The raised digit after each word of `drawn`.
        var marks: [Int: String]
        /// The baseline, from the top of the page.
        var y: CGFloat

        init(_ text: String, marks: [Int: String], y: CGFloat, drawn: String? = nil) {
            words = text.components(separatedBy: " ")
            self.drawn = drawn?.components(separatedBy: " ") ?? words
            self.marks = marks
            self.y = y
        }
    }

    private struct Reader: WordReader {
        let lines: [[ReadWord]]
        func readWords(image: CGImage, hints: OCRHints) async throws -> [[ReadWord]] { lines }
    }

    private func mark(_ lines: [Line], notes: [String]) async -> [String] {
        let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(gray: 0, alpha: 1)
        let all = lines + notes.enumerated().map {
            Line($0.element, marks: [:], y: 1200 + CGFloat($0.offset) * 50)
        }
        var read: [[ReadWord]] = []
        for line in all {
            let base = size.height - line.y
            var x: CGFloat = 100
            var ends: [CGRect] = []
            for (index, word) in line.drawn.enumerated() {
                let start = x
                for letter in word {
                    let isSmall = ",.'".contains(letter)
                    context.fill(CGRect(x: x, y: base, width: isSmall ? 4 : 14, height: isSmall ? 5 : 20))
                    x += isSmall ? 8 : 18
                }
                if let digit = line.marks[index] {
                    let width: CGFloat = digit == "1" ? 9 : 11
                    if digit == "1" {
                        context.fill(CGRect(x: x + 3, y: base + 11, width: 4, height: 16))
                        context.fill(CGRect(x: x, y: base + 11, width: 9, height: 3))
                        context.fill(CGRect(x: x, y: base + 23, width: 5, height: 3))
                    } else if digit == "’" {
                        // A ball with a tail to the left.
                        context.fill(CGRect(x: x + 1, y: base + 19, width: 8, height: 8))
                        context.fill(CGRect(x: x + 4, y: base + 14, width: 4, height: 6))
                        context.fill(CGRect(x: x, y: base + 11, width: 5, height: 4))
                    } else {
                        context.fill(CGRect(x: x, y: base + 11, width: width, height: 16))
                    }
                    x += width + 4
                }
                ends.append(CGRect(x: start, y: base, width: x - 4 - start, height: 24))
                x += 14
            }
            // A stray mark gets the end of the word it follows.
            var boxes: [CGRect] = []
            for word in line.words {
                if boxes.count < ends.count, word != "'" {
                    boxes.append(ends[boxes.count])
                } else if let last = boxes.last {
                    boxes[boxes.count - 1].size.width -= 10
                    ends.insert(CGRect(x: last.maxX - 9, y: last.minY, width: 9, height: 24), at: boxes.count)
                    boxes.append(ends[boxes.count])
                }
            }
            read.append(zip(line.words, boxes).map {
                ReadWord(text: $0, box: CGRect(
                    x: $1.minX / size.width, y: $1.minY / size.height,
                    width: $1.width / size.width, height: $1.height / size.height
                ))
            })
        }
        let observations = read.map { words in
            TextObservation(
                text: words.map(\.text).joined(separator: " "), confidence: 1,
                box: words.dropFirst().reduce(words[0].box) { $0.union($1.box) }
            )
        }
        let out = await NoteMarkFinder(reader: Reader(lines: read), hints: OCRHints())
            .mark(observations, tables: [], in: context.makeImage()!)
        return out.observations.map(\.text)
    }
}
