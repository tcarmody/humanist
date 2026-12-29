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
              let page = try? await reader.readWords(image: image, hints: hints)
        else { return (observations, tables) }
        let text = page.filter { line in
            !tables.contains { table in line.contains { table.box.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) } }
        }
        let cells = await words(of: tables, in: image)
        let lines = text + cells
        let found = Self.candidates(in: lines, image: image)
        let marks = Self.assign(numbers, to: found, in: lines, cells: text.count..<lines.count)
        return Self.write(marks, of: lines, into: observations, tables: tables)
    }

    /// The words in each table, read from a picture of the table alone:
    /// on a whole page, small figures are often passed over.
    private func words(of tables: [PageTable], in image: CGImage) async -> [[ReadWord]] {
        let size = CGSize(width: image.width, height: image.height)
        var out: [[ReadWord]] = []
        for table in tables {
            let crop = CGRect(
                x: table.box.minX * size.width, y: (1 - table.box.maxY) * size.height,
                width: table.box.width * size.width, height: table.box.height * size.height
            ).integral.intersection(CGRect(origin: .zero, size: size))
            guard !crop.isEmpty, let part = image.cropping(to: crop),
                  let lines = try? await reader.readWords(image: part, hints: hints)
            else { continue }
            out += lines.map { line in
                line.map { word in
                    ReadWord(text: word.text, box: CGRect(
                        x: (crop.minX + word.box.minX * crop.width) / size.width,
                        y: 1 - (crop.minY + (1 - word.box.minY) * crop.height) / size.height,
                        width: word.box.width * crop.width / size.width,
                        height: word.box.height * crop.height / size.height
                    ))
                }
            }
        }
        return out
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
        var digits: [Glyph]
    }

    /// Ink that hangs together. Rows count down from the top.
    struct Glyph: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int
        /// A straight stem on a wide foot, like a printed 1 and unlike an
        /// apostrophe or a quotation mark.
        var isOne = false
        var width: Int { x1 - x0 }
        var height: Int { y1 - y0 }
        var midX: Double { Double(x0 + x1) / 2 }
        var midY: Double { Double(y0 + y1) / 2 }
        /// Width as a share of the height.
        var shape: Double { Double(width) / Double(max(1, height)) }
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
            // Not a line that runs up the page.
            guard line.width * size.width * 2 > line.height * size.height,
                  let ink = glyphs(in: image, crop: crop) else { return [] }
            // In a table the lines above and below stand close.
            let glyphs = ink.filter {
                let y = 1 - (crop.minY + $0.midY) / size.height
                return line.minY <= y && y <= line.maxY
            }
            let spans = words.map {
                (Double($0.box.minX * size.width - crop.minX),
                 Double($0.box.maxX * size.width - crop.minX))
            }
            return raisedNumbers(in: glyphs).compactMap { number in
                word(before: number, in: glyphs, spans: spans).map {
                    Candidate(line: index, word: $0, digits: number)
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
            return Double(near[(near.count - 1) / 2])
        }
        /// Apostrophes and quotation marks are smaller than a mark. A short
        /// figure may have only tall digits to compare with.
        func least(_ glyph: Glyph) -> Double {
            glyph.isOne && type.count <= 5 ? 0.6 : 0.75
        }
        let raised = glyphs.filter { glyph in
            let share = Double(glyph.height) / height
            // Ink that stands higher belongs to the line above.
            let lift = (baseline(near: glyph) - Double(glyph.y1)) / height
            return (least(glyph)...1.2).contains(share)
                && Double(glyph.width) <= height
                && (0.35...1).contains(lift)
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
        // A figure of which the rest follows is no mark.
        guard !spans.contains(where: { span in
            span.0 < last.midX && glyphs.contains {
                $0.x0 >= last.x1 && $0.midX < span.1 && $0.height * 4 >= last.height * 3
            }
        }) else { return nil }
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
            glyph.isOne = isOne(glyph, ink: found, rowWidth: width)
            out.append(glyph)
        }
        return out
    }

    private static func isOne(_ glyph: Glyph, ink: [Int], rowWidth: Int) -> Bool {
        var left = [Int](repeating: .max, count: glyph.height)
        var right = [Int](repeating: 0, count: glyph.height)
        for pixel in ink {
            let row = pixel / rowWidth - glyph.y0, x = pixel % rowWidth
            left[row] = min(left[row], x)
            right[row] = max(right[row], x + 1)
        }
        func rows(_ from: Double, _ to: Double) -> Range<Int> {
            let start = Int(Double(glyph.height) * from)
            return start..<max(start + 1, Int((Double(glyph.height) * to).rounded(.up)))
        }
        let width = Double(glyph.width)
        let foot = rows(0.8, 1).map { right[$0] - left[$0] }.max() ?? 0
        let stem = rows(0.4, 0.75)
        let middles = stem.map { Double(left[$0] + right[$0]) / 2 }
        guard let first = middles.min(), let last = middles.max() else { return false }
        return Double(foot) >= 0.7 * width
            && stem.allSatisfy { Double(right[$0] - left[$0]) <= 0.7 * width }
            && last - first <= 0.2 * width
            && glyph.shape < 0.75
    }

    // MARK: - Which mark is which

    struct Mark: Equatable {
        var line: Int
        var word: Int
        var number: Int
    }

    /// A mark whose number was read as part of the word says itself which
    /// note it means. The others are taken in reading order, and only when
    /// there is exactly one for each note that is left. In a table, whose
    /// lines are in `cells`, the number has to be read.
    static func assign(
        _ numbers: [Int], to candidates: [Candidate], in lines: [[ReadWord]],
        cells: Range<Int> = 0..<0
    ) -> [Mark] {
        var marks: [Mark] = []
        var open: [Candidate] = []
        for var candidate in candidates {
            let words = lines[candidate.line], next = candidate.word + 1
            // "64 1" in a table cell is 64¹.
            if cells.contains(candidate.line), next < words.count,
               let number = readDigits(at: words[next].text, count: words[next].text.count),
               numbers.contains(number), fits(candidate, number) {
                candidate.word = next
            }
            let text = lines[candidate.line][candidate.word].text
            // The number that opens a note is raised too.
            if candidate.word == 0,
               let opening = PageNotes.numberedOpening(of: text + " x")?.number,
               String(opening).count == candidate.digits.count { continue }
            let digits = readDigits(at: text, count: candidate.digits.count)
            // In small type a raised 1 is read as an exclamation mark.
            let isOne = text.hasSuffix(".!") && candidate.digits.count == 1
            if let number = isOne ? 1 : digits, numbers.contains(number), fits(candidate, number) {
                marks.append(Mark(line: candidate.line, word: candidate.word, number: number))
            } else if !cells.contains(candidate.line),
                      numbers.contains(where: { fits(candidate, $0) }) {
                open.append(candidate)
            }
        }
        let left = numbers.filter { number in !marks.contains { $0.number == number } }
        // A 1 can't be taken for another digit, so the numbers with a 1 in
        // the same place are matched apart from the rest.
        for (_, alike) in Dictionary(grouping: left, by: { String($0).map { $0 == "1" } }) {
            let fitting = open.filter { fits($0, alike[0]) }
            guard fitting.count == alike.count else { continue }
            marks += zip(fitting, alike).map {
                Mark(line: $0.line, word: $0.word, number: $1)
            }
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
    /// exactly where it has a 1.
    private static func fits(_ candidate: Candidate, _ number: Int) -> Bool {
        let digits = Array(String(number))
        return digits.count == candidate.digits.count
            && zip(digits, candidate.digits).allSatisfy { digit, glyph in
                digit == "1" ? glyph.isOne : !glyph.isOne && (0.4...0.85).contains(glyph.shape)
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
                tables[index] = tables[index].replacing(
                    old, or: bare(words[first].text, without: mark.number), with: new
                )
            }
        }
        return (observations, tables)
    }

    private static func isStray(_ text: String) -> Bool {
        text.count <= 2 && text.allSatisfy { strays.contains($0) || PageNotes.plain($0).isNumber }
    }

    /// What recognition makes of a raised number.
    private static let strays: Set<Character> = ["'", "’", "‘", "`", "´", "°", "}", "!", "|"]

    /// The word as printed before the mark.
    private static func bare(_ word: String, without number: Int) -> String {
        String(marked(word, with: number).reversed().drop { PageNotes.plain($0) != $0 }.reversed())
    }

    /// What a table cell may have after the word, in place of the mark.
    fileprivate static func isMisreadMark(_ text: Substring) -> Bool {
        let text = text.trimmingCharacters(in: .whitespaces)
        return isStray(text) || text == "½"
    }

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
        if number == 1, text.hasSuffix(".!") { text.removeLast() }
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
    /// The table with one word of it replaced. The table was read apart from
    /// the page, so its cell may have `old`, or `bare` with or without some
    /// misreading of the mark. Unchanged unless exactly one cell fits.
    fileprivate func replacing(_ old: String, or bare: String, with new: String) -> PageTable {
        func start(in text: String) -> String.Index? {
            if text.hasWord(old) { return text.range(of: old, options: .backwards)?.lowerBound }
            guard !bare.isEmpty, let range = text.range(of: bare, options: .backwards),
                  String(text[..<range.upperBound]).hasWord(bare),
                  range.upperBound == text.endIndex
                    || NoteMarkFinder.isMisreadMark(text[range.upperBound...])
            else { return nil }
            return range.lowerBound
        }
        var rows = rows
        var places: [(row: Int, column: Int, text: String)] = []
        for row in rows.indices {
            for column in rows[row].indices {
                let text = rows[row][column].runs.map(\.text).joined()
                    .split(separator: " ").joined(separator: " ")
                if let start = start(in: text) {
                    places.append((row, column, text[..<start] + new))
                }
            }
        }
        guard places.count == 1, let place = places.first else { return self }
        rows[place.row][place.column].runs = [InlineRun(place.text)]
        return PageTable(box: box, rows: rows)
    }
}

extension String {
    /// Whether the text ends with these words, not just these letters.
    fileprivate func hasWord(_ words: String) -> Bool {
        self == words || hasSuffix(" " + words)
    }
}
