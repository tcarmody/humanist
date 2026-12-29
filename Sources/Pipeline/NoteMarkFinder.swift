import CoreGraphics
import Document
import Foundation
import OCR

/// Finds the raised numbers that point to the notes at the foot of a
/// scanned page.
///
/// Text recognition reads the number that opens a note, but loses the
/// small raised one in the text: it vanishes, turns into an apostrophe, or
/// joins the figure before it (64¹ becomes 641). This looks for it in the
/// ink. A mark is written into the line as a superscript, which is how
/// `PageNotes` knows it from an ordinary number.
struct NoteMarkFinder {
    let reader: any WordReader
    let hints: OCRHints

    /// The page's lines and tables with the marks written in. They come
    /// back unchanged when the page has no numbered notes, or when it isn't
    /// clear which mark is which.
    func mark(
        _ observations: [TextObservation], tables: [PageTable], in image: CGImage
    ) async -> (observations: [TextObservation], tables: [PageTable]) {
        let numbers = Self.noteNumbers(in: PageTable.prose(in: observations, tables: tables))
        guard !numbers.isEmpty,
              let lines = try? await reader.readWords(image: image, hints: hints)
        else { return (observations, tables) }
        let found = Self.candidates(in: lines, image: image)
        let marks = Self.assign(numbers, to: found, in: lines)
        return Self.write(marks, of: lines, into: observations, tables: tables)
    }

    // MARK: - Notes

    /// The numbers that open lines near the foot of the page and count up
    /// one by one. A line of text may open with a number too, so above the
    /// notes others are passed over.
    static func noteNumbers(in lines: [TextObservation]) -> [Int] {
        let numbers = lines
            .filter { $0.box.midY < PageNotes.zone && !$0.isCodeLine }
            .sorted { $0.box.midY > $1.box.midY }
            .compactMap { PageNotes.numberedOpening(of: $0.text)?.number }
        guard let last = numbers.last, let first = numbers.min() else { return [] }
        // Notes under two columns don't come in order.
        if numbers.sorted() == Array(first..<(first + numbers.count)) { return numbers.sorted() }
        var run = [last]
        for number in numbers.dropLast().reversed() where number == run[0] - 1 {
            run.insert(number, at: 0)
        }
        return run
    }

    // MARK: - Ink

    /// One raised number, and the word it stands after.
    struct Candidate: Equatable {
        var line: Int
        var word: Int
        /// Width of each digit as a share of its height.
        var shapes: [Double]
    }

    /// Ink that hangs together. Rows count down from the top.
    struct Glyph: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int
        var width: Int { x1 - x0 }
        var height: Int { y1 - y0 }
        var midX: Double { Double(x0 + x1) / 2 }
    }

    static func candidates(in lines: [[ReadWord]], image: CGImage) -> [Candidate] {
        let size = CGSize(width: image.width, height: image.height)
        return lines.indices.flatMap { index -> [Candidate] in
            let words = lines[index]
            guard let first = words.first else { return [] }
            let line = words.reduce(first.box) { $0.union($1.box) }
            // A mark stands a little above the line, and at its end may
            // lie outside the box.
            let crop = CGRect(
                x: line.minX * size.width - line.height * size.height * 0.3,
                y: (1 - line.maxY) * size.height - line.height * size.height * 0.35,
                width: line.width * size.width + line.height * size.height * 1.2,
                height: line.height * size.height * 1.5
            ).integral.intersection(CGRect(origin: .zero, size: size))
            guard line.width * size.width > line.height * size.height,
                  let glyphs = glyphs(in: image, crop: crop) else { return [] }
            let spans = words.map {
                (Double($0.box.minX * size.width - crop.minX),
                 Double($0.box.maxX * size.width - crop.minX))
            }
            return raisedNumbers(in: glyphs).compactMap { number in
                word(before: number, in: glyphs, spans: spans).map {
                    Candidate(line: index, word: $0, shapes: number.map {
                        Double($0.width) / Double(max(1, $0.height))
                    })
                }
            }
        }
    }

    /// Marks that stand clear of the baseline at the end of a word, one
    /// group for each number.
    static func raisedNumbers(in glyphs: [Glyph]) -> [[Glyph]] {
        let glyphs = glyphs.sorted { $0.x0 < $1.x0 }
        // Dust and the dots of letters are far smaller than type.
        let tallest = glyphs.map(\.height).sorted().suffix(max(1, glyphs.count / 4)).first ?? 0
        let type = glyphs.filter { $0.height * 5 >= tallest * 2 }
        guard type.count >= 3 else { return [] }
        let height = Double(type.map(\.height).sorted()[type.count / 2])

        /// Lines can slope, so only the nearest letters count.
        func baseline(near glyph: Glyph) -> Double {
            let near = type.filter { $0 != glyph }
                .sorted { abs($0.midX - glyph.midX) < abs($1.midX - glyph.midX) }
                .prefix(8).map(\.y1).sorted()
            return Double(near[near.count / 2])
        }
        let raised = glyphs.filter { glyph in
            let share = Double(glyph.height) / height
            return (0.5...1.2).contains(share)
                && Double(glyph.width) <= height
                && baseline(near: glyph) - Double(glyph.y1) >= 0.35 * height
        }
        let level = glyphs.filter { !raised.contains($0) && Double($0.height) >= 0.4 * height }

        var groups: [[Glyph]] = []
        for glyph in raised {
            if let last = groups.last?.last, Double(glyph.x0 - last.x1) < 0.4 * height {
                groups[groups.count - 1].append(glyph)
            } else {
                groups.append([glyph])
            }
        }
        return groups.filter { group in
            guard let first = group.first, let last = group.last, group.count <= 2
            else { return false }
            // The top of a broken letter has letters close on its right,
            // or its own foot below it.
            let follows = level.contains {
                $0.x1 <= first.x0 + first.width / 2
                    && Double(first.x0 - $0.x1) < 1.2 * height
            }
            let isClear = !level.contains {
                $0.x1 > first.x0 + first.width / 2
                    && Double($0.x0 - last.x1) < 0.25 * height
            }
            let hasFoot = glyphs.contains {
                !group.contains($0) && $0.y0 >= last.y1
                    && $0.x0 < last.x1 && first.x0 < $0.x1
            }
            return follows && isClear && !hasFoot
        }
    }

    /// The word whose end is nearest to the last letter before the number.
    private static func word(
        before number: [Glyph], in glyphs: [Glyph], spans: [(Double, Double)]
    ) -> Int? {
        guard let first = number.first, let last = number.last else { return nil }
        func distance(_ span: (Double, Double)) -> Double {
            min(abs(span.1 - Double(first.x0)), abs(span.1 - Double(last.x1)))
        }
        return spans.indices
            .filter { spans[$0].0 < last.midX }
            .min { distance(spans[$0]) < distance(spans[$1]) }
    }

    /// The ink in part of a page, without specks and without anything cut
    /// off by the edge of the part.
    static func glyphs(in image: CGImage, crop: CGRect) -> [Glyph]? {
        guard let part = image.cropping(to: crop), part.width > 0, part.height > 0
        else { return nil }
        let width = part.width, height = part.height
        var pixels = [UInt8](repeating: 255, count: width * height)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        // Halfway between the ink and the paper of this line.
        let sorted = pixels.sorted()
        let ink = Int(sorted[sorted.count / 50]), paper = Int(sorted[sorted.count * 7 / 10])
        guard paper - ink > 40 else { return nil }
        let limit = UInt8((ink + paper) / 2)

        var seen = pixels.map { $0 >= limit }
        var out: [Glyph] = []
        for start in seen.indices where !seen[start] {
            seen[start] = true
            var found = [start], next = 0
            var glyph = Glyph(x0: width, y0: height, x1: 0, y1: 0)
            while next < found.count {
                let x = found[next] % width, y = found[next] / width
                next += 1
                glyph.x0 = min(glyph.x0, x); glyph.x1 = max(glyph.x1, x + 1)
                glyph.y0 = min(glyph.y0, y); glyph.y1 = max(glyph.y1, y + 1)
                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(0, x - 1)...min(width - 1, x + 1) where !seen[ny * width + nx] {
                        seen[ny * width + nx] = true
                        found.append(ny * width + nx)
                    }
                }
            }
            guard glyph.y0 > 0, glyph.y1 < height, glyph.height * 12 >= height else { continue }
            out.append(glyph)
        }
        return out
    }

    // MARK: - Which mark is which

    struct Mark: Equatable {
        var line: Int
        var word: Int
        var number: Int
    }

    /// A mark whose number was read as part of the word says itself which
    /// note it means. The others are taken in reading order, and only when
    /// there is exactly one for each note that is left.
    static func assign(
        _ numbers: [Int], to candidates: [Candidate], in lines: [[ReadWord]]
    ) -> [Mark] {
        var marks: [Mark] = []
        var open: [Candidate] = []
        for candidate in candidates {
            let text = lines[candidate.line][candidate.word].text
            // The number that opens a note is raised too.
            if candidate.word == 0, PageNotes.numberedOpening(of: text + " x") != nil { continue }
            let digits = readDigits(at: text, count: candidate.shapes.count)
            if let number = digits, numbers.contains(number) {
                marks.append(Mark(line: candidate.line, word: candidate.word, number: number))
            } else {
                open.append(candidate)
            }
        }
        let left = numbers.filter { number in !marks.contains { $0.number == number } }
        guard open.count == left.count, zip(open, left).allSatisfy({ fits($0, $1) })
        else { return marks }
        marks += zip(open, left).map {
            Mark(line: $0.line, word: $0.word, number: $1)
        }
        return marks
    }

    private static func readDigits(at text: String, count: Int) -> Int? {
        let end = PageNotes.withoutClosing(text).suffix(count)
        guard end.count == count else { return nil }
        let plain = String(end.map { PageNotes.plain($0) })
        return plain.allSatisfy { $0.isASCII && $0.isNumber } ? Int(plain) : nil
    }

    /// Whether the marks can be this number: as many digits, and a 1
    /// where it has a 1, because that is the only narrow digit.
    private static func fits(_ candidate: Candidate, _ number: Int) -> Bool {
        let digits = Array(String(number))
        return digits.count == candidate.shapes.count
            && zip(digits, candidate.shapes).allSatisfy { digit, shape in
                digit == "1" ? shape < 0.65 : shape > 0.4
            }
    }

    // MARK: - Writing

    static func write(
        _ marks: [Mark], of lines: [[ReadWord]],
        into observations: [TextObservation], tables: [PageTable]
    ) -> (observations: [TextObservation], tables: [PageTable]) {
        var observations = observations, tables = tables
        // From the end, so that earlier words keep their places.
        for mark in marks.sorted(by: { ($0.line, $0.word) > ($1.line, $1.word) }) {
            let words = lines[mark.line]
            var first = mark.word
            // A mark read as a lone apostrophe belongs to the word before.
            if first > 0, isStray(words[first].text) { first -= 1 }
            let old = words[first...mark.word].map(\.text).joined(separator: " ")
            let new = marked(words[first].text, with: mark.number)
            let box = words[first].box

            if let index = observations.firstIndex(where: {
                $0.box.insetBy(dx: -0.01, dy: 0).contains(CGPoint(x: box.midX, y: box.midY))
                    && $0.text.contains(old)
            }) {
                observations[index].text = replacing(
                    old, with: new, in: observations[index].text,
                    occurrence: words[..<first].filter { $0.text == words[first].text }.count
                )
            }
            for index in tables.indices where tables[index].box
                .contains(CGPoint(x: box.midX, y: box.midY)) {
                tables[index] = tables[index].replacing(old, with: new)
            }
        }
        return (observations, tables)
    }

    private static func isStray(_ text: String) -> Bool {
        text.count <= 2 && text.allSatisfy { strays.contains($0) || PageNotes.plain($0).isNumber }
    }

    /// What recognition makes of a raised number.
    private static let strays: Set<Character> = ["'", "’", "‘", "`", "´", "°", "}", "!", "|"]

    static func marked(_ word: String, with number: Int) -> String {
        let digits = String(number)
        var text = word
        let body = PageNotes.withoutClosing(word)
        if body.count > digits.count,
           String(body.suffix(digits.count).map { PageNotes.plain($0) }) == digits {
            // Read as part of the word, perhaps with a comma after it.
            let tail = word.dropFirst(body.count)
            return String(body.dropLast(digits.count)) + PageNotes.raised(number) + String(tail)
        }
        while text.count > 1, let last = text.last, strays.contains(last), last != "!" {
            text.removeLast()
        }
        return text + PageNotes.raised(number)
    }

    /// Replaces a whole word, and the given one when it comes up more
    /// than once.
    private static func replacing(
        _ old: String, with new: String, in text: String, occurrence: Int
    ) -> String {
        var found: [Range<String.Index>] = []
        var start = text.startIndex
        while let range = text.range(of: old, range: start..<text.endIndex) {
            let isWhole = (range.lowerBound == text.startIndex
                    || text[text.index(before: range.lowerBound)].isWhitespace)
                && (range.upperBound == text.endIndex || text[range.upperBound].isWhitespace)
            if isWhole { found.append(range) }
            start = range.upperBound
        }
        guard !found.isEmpty else { return text }
        return text.replacingCharacters(
            in: found[min(occurrence, found.count - 1)], with: new
        )
    }
}

extension PageTable {
    /// The table with one word of it replaced. Unchanged unless exactly one
    /// cell has the word.
    fileprivate func replacing(_ old: String, with new: String) -> PageTable {
        var rows = rows
        let places = rows.indices.flatMap { row in
            rows[row].indices.filter { column in
                rows[row][column].runs.map(\.text).joined()
                    .split(separator: " ").joined(separator: " ")
                    .hasWord(old)
            }.map { (row, $0) }
        }
        guard places.count == 1, let (row, column) = places.first else { return self }
        let text = rows[row][column].runs.map(\.text).joined()
            .split(separator: " ").joined(separator: " ")
        guard let range = text.range(of: old, options: .backwards) else { return self }
        rows[row][column].runs = [InlineRun(text.replacingCharacters(in: range, with: new))]
        return PageTable(box: box, rows: rows)
    }
}

extension String {
    /// Whether the text ends with these words, not just these letters.
    fileprivate func hasWord(_ words: String) -> Bool {
        self == words || hasSuffix(" " + words)
    }
}
