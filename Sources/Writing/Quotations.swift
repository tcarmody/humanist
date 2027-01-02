import Foundation

/// Words the draft says are someone else's.
public struct DraftQuotation: Equatable, Sendable {
    public let text: String
    /// What the note after it cites.
    public let citation: Citation?
    /// Set off from the text, without quotation marks.
    public let isSetOff: Bool

    public init(_ text: String, citation: Citation? = nil, isSetOff: Bool = false) {
        self.text = text
        self.citation = citation
        self.isSetOff = isSetOff
    }
}

extension [DraftBlock] {
    /// Between quotation marks only from this many words on. Shorter ones are
    /// mostly terms, or words used with a raised eyebrow.
    static var shortestQuotation: Int { 4 }

    /// The quotations in reading order, each with the next citation in its
    /// paragraph: a note often covers all that a paragraph quotes.
    public var quotations: [DraftQuotation] {
        var out: [DraftQuotation] = []
        var index = 0
        while index < count {
            guard self[index].kind == .quotation else {
                let line = Line(self[index].spans)
                out += line.quoted().map { DraftQuotation($0.text, citation: $0.citation) }
                out += Self.inNotes(of: self[index])
                index += 1
                continue
            }
            // Paragraphs of one long quotation.
            let start = index
            while index < count, self[index].kind == .quotation { index += 1 }
            let blocks = self[start..<index]
            let text = blocks.map(\.text).joined(separator: "\n")
            guard QuotationWords(text).count > 0 else { continue }
            // The note stands at its end, or after the words that lead to it.
            let own = blocks.reversed().lazy.compactMap { Line($0.spans).citations.last?.citation }.first
            let before = start > 0 ? Line(self[start - 1].spans) : nil
            out.append(DraftQuotation(text, citation: own ?? before?.lastIfAtEnd, isSetOff: true))
            out += blocks.flatMap(Self.inNotes)
        }
        return out
    }

    /// In a note, only what a citation follows: the titles of articles stand
    /// between quotation marks too.
    private static func inNotes(of block: DraftBlock) -> [DraftQuotation] {
        block.spans.compactMap(\.note).joined().flatMap { paragraph in
            Line(paragraph).quoted().compactMap {
                $0.citation == nil ? nil : DraftQuotation($0.text, citation: $0.citation)
            }
        }
    }

    /// A paragraph's words, and the citations between them.
    private struct Line {
        let text: [Character]
        /// By the number of characters before each.
        let citations: [(at: Int, citation: Citation)]

        init(_ spans: [DraftSpan]) {
            var text: [Character] = [], citations: [(Int, Citation)] = []
            for span in spans {
                if let citation = span.citation ?? span.note?.joined().lazy.compactMap(\.citation).first {
                    citations.append((text.count, citation))
                }
                text += span.text
            }
            self.text = text
            self.citations = citations
        }

        var lastIfAtEnd: Citation? {
            guard let last = citations.last,
                  !text[last.at...].contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
            return last.citation
        }

        func quoted() -> [(text: String, citation: Citation?)] {
            var out: [(String, Citation?)] = [], start: Int?
            for (index, character) in text.enumerated() {
                switch character {
                case "\u{201C}": start = index + 1
                case "\"" where start == nil: start = index + 1
                case "\u{201D}", "\"":
                    guard let from = start else { continue }
                    start = nil
                    let words = String(text[from..<index])
                    guard QuotationWords(words).count >= [DraftBlock].shortestQuotation else { continue }
                    out.append((words, citations.first { $0.at >= index }?.citation))
                default: break
                }
            }
            return out
        }
    }
}

/// A quotation as words to look for, and the places where the writer says
/// that something was left out or changed.
struct QuotationWords {
    private(set) var words: [QuotedWord] = []
    /// Before the word with this number, anything may come in the source.
    private(set) var gaps: Set<Int> = []
    var count: Int { words.count }

    init(_ text: String) {
        // "[T]he" is a changed letter of the same word.
        let text = text
            .replacing(#/\[(\p{L}{1,2})\](?=\p{L})/#) { String($0.1) }
            // "walk[ed]" and "[he]" are the writer's words; "[...]" and
            // "[sic]" stand for none.
            .replacing(#/[\p{L}\p{N}]*\[[^\[\]]*\][\p{L}\p{N}]*/#, with: " \u{2026} ")
            .replacing(#/\.(?:\s?\.){2,}/#, with: " \u{2026} ")
        for (index, part) in text.split(separator: "\u{2026}", omittingEmptySubsequences: false).enumerated() {
            if index > 0, !words.isEmpty { gaps.insert(words.count) }
            words += QuotedWord.all(in: part)
        }
        gaps.remove(words.count)
    }
}

/// A word as it is written, and as it is compared: without accents, capitals
/// and apostrophes.
struct QuotedWord: Equatable, Sendable {
    let shown: Substring
    let plain: String

    static func all(in text: Substring) -> [QuotedWord] {
        var out: [QuotedWord] = [], start: Substring.Index?
        func end(at index: Substring.Index) {
            guard let from = start else { return }
            start = nil
            var shown = text[from..<index]
            while let last = shown.last, isApostrophe(last) { shown.removeLast() }
            let plain = shown.filter { !isApostrophe($0) && $0 != "\u{AD}" }
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .replacingOccurrences(of: "\u{E6}", with: "ae").replacingOccurrences(of: "\u{153}", with: "oe")
            if !plain.isEmpty { out.append(QuotedWord(shown: shown, plain: plain)) }
        }
        for index in text.indices {
            let character = text[index]
            if character.isLetter || character.isNumber {
                if start == nil { start = index }
            } else if start == nil || !(isApostrophe(character) || character == "\u{AD}") {
                end(at: index)
            }
        }
        end(at: text.endIndex)
        return out
    }

    private static func isApostrophe(_ character: Character) -> Bool {
        character == "'" || character == "\u{2019}" || character == "\u{2BC}"
    }
}

/// The text of a source, to look for quotations in.
public struct QuotableText: Sendable {

    /// Where a quotation stands, by the number of the paragraph.
    public typealias Place = ClosedRange<Int>

    /// Words of the quotation that the source has otherwise. One of the two
    /// can be empty.
    public struct Difference: Equatable, Sendable {
        public let quoted: String
        public let source: String

        public init(quoted: String, source: String) {
            self.quoted = quoted
            self.source = source
        }
    }

    public enum Finding: Equatable, Sendable {
        /// Word for word, and everywhere it stands.
        case exact([Place])
        case differs(Place, [Difference])
        case missing
    }

    private let words: [QuotedWord]
    /// The paragraph of each word.
    private let paragraph: [Int32]
    private let places: [String: [Int32]]
    /// Short numbers, which may belong to a note or a page and not to the
    /// sentence. A quotation can leave them out.
    private let isMarker: [Bool]

    /// Words that an ellipsis may stand for.
    private static let longestGap = 400
    /// Comparing takes time by the length of both.
    private static let longestCompared = 600

    public init(paragraphs: [String]) {
        var words: [QuotedWord] = [], paragraph: [Int32] = []
        for (index, text) in paragraphs.enumerated() {
            let new = QuotedWord.all(in: text[...])
            words += new
            paragraph += repeatElement(Int32(index), count: new.count)
        }
        self.words = words
        self.paragraph = paragraph
        var places: [String: [Int32]] = [:]
        for (index, word) in words.enumerated() { places[word.plain, default: []].append(Int32(index)) }
        self.places = places
        isMarker = words.map { $0.plain.count <= 4 && $0.plain.allSatisfy(\.isNumber) }
    }

    public func find(_ quotation: String) -> Finding {
        let wanted = QuotationWords(quotation)
        guard wanted.count > 0, !words.isEmpty else { return .missing }
        var best: (cost: Int, matches: [Match])?
        for window in windows(for: wanted) {
            let found = matches(of: wanted, in: window)
            guard let cost = found.first?.cost else { continue }
            if best == nil || cost < best!.cost {
                best = (cost, found)
            } else if cost == best!.cost {
                best!.matches += found
            }
        }
        // Up to a third may differ: more, and it is another passage.
        guard let best, let first = best.matches.first, best.cost <= max(1, wanted.count * 3 / 10) else {
            return .missing
        }
        if best.cost == 0 {
            var places: [Place] = []
            for match in best.matches where !places.contains(match.place) { places.append(match.place) }
            return .exact(places.sorted { $0.lowerBound < $1.lowerBound })
        }
        return .differs(first.place, first.differences)
    }

    private struct Match {
        let cost: Int
        let place: Place
        let differences: [Difference]
    }

    /// Stretches of the text that share the most words with the quotation,
    /// rare words counting for more.
    private func windows(for wanted: QuotationWords) -> [Range<Int>] {
        let gaps = wanted.gaps.count
        let length = min(wanted.count, Self.longestCompared) + gaps * Self.longestGap / 2
        var weights: [(at: Int, weight: Double, word: Int)] = []
        for (number, word) in Dictionary(
            wanted.words.enumerated().map { ($1.plain, $0) }, uniquingKeysWith: { a, _ in a }
        ).map({ ($1, $0) }) {
            guard let found = places[word] else { continue }
            let weight = 1 / (1 + Double(found.count)).squareRoot()
            weights += found.map { (Int($0), weight, number) }
        }
        weights.sort { ($0.at, $0.word) < ($1.at, $1.word) }
        // A word counts once in each stretch.
        var counts: [Int: Int] = [:], sum = 0.0, first = 0
        var scored: [(score: Double, start: Int, end: Int)] = []
        for entry in weights {
            if counts[entry.word, default: 0] == 0 { sum += entry.weight }
            counts[entry.word, default: 0] += 1
            while weights[first].at <= entry.at - length {
                let old = weights[first]
                counts[old.word]! -= 1
                if counts[old.word] == 0 { sum -= old.weight }
                first += 1
            }
            scored.append((sum, weights[first].at, entry.at))
        }
        scored.sort { ($0.score, $1.start) > ($1.score, $0.start) }
        var out: [Range<Int>] = []
        let margin = min(wanted.count / 3 + 5, 100) + gaps * Self.longestGap / 2
        for one in scored {
            guard one.score >= (scored.first?.score ?? 0) * 0.6 else { break }
            guard !out.contains(where: { $0.contains(one.start) && $0.contains(one.end) }) else { continue }
            out.append(max(0, one.start - margin)..<min(words.count, one.end + margin + 1))
            if out.count == 8 { break }
        }
        return out
    }

    /// The closest matches in one stretch: the fewest words to change, add
    /// or leave out.
    private func matches(of wanted: QuotationWords, in window: Range<Int>) -> [Match] {
        // Of a very long quotation, the beginning.
        let count = min(wanted.count, Self.longestCompared), width = window.count + 1
        var costs = [Int32](repeating: 0, count: (count + 1) * width)
        /// Where a gap began, by row and column, to find the way back.
        var jumps: [Int: [Int32]] = [:]
        for row in 1...count {
            let before = (row - 1) * width, now = row * width
            if row - 1 > 0, wanted.gaps.contains(row - 1) {
                // The words before may have ended anywhere up to here.
                var from = [Int32](repeating: 0, count: width)
                for column in 1..<width {
                    let source = Int(from[column - 1])
                    from[column] = costs[before + source] < costs[before + column]
                        && column - source <= Self.longestGap ? Int32(source) : Int32(column)
                }
                jumps[row - 1] = from
                let open = costs[before..<(before + width)]
                for column in 0..<width { costs[before + column] = open[before + Int(from[column])] }
            }
            costs[now] = Int32(row)
            let word = wanted.words[row - 1].plain
            for column in 1..<width {
                let same = word == words[window.lowerBound + column - 1].plain
                costs[now + column] = min(
                    costs[before + column - 1] + (same ? 0 : 1), costs[before + column] + 1,
                    costs[now + column - 1] + (isMarker[window.lowerBound + column - 1] ? 0 : 1)
                )
            }
        }
        let last = count * width
        guard let cost = costs[last...].min() else { return [] }
        var out: [Match] = []
        // Of several as good, the last: the quotation's last words then stand
        // for words of the source.
        let ends = (1..<width).filter { costs[last + $0] == cost }
        for end in cost == 0 ? ends[...] : ends.suffix(1) {
            var row = count, column = end, steps: [(quoted: Int?, source: Int?, isSame: Bool)] = []
            while row > 0 {
                let here = costs[row * width + column]
                if column > 0 {
                    let same = wanted.words[row - 1].plain == words[window.lowerBound + column - 1].plain
                    if here == costs[(row - 1) * width + column - 1] + (same ? 0 : 1) {
                        steps.append((row - 1, column - 1, same))
                        (row, column) = (row - 1, column - 1)
                        if let from = jumps[row] { column = Int(from[column]) }
                        continue
                    }
                    let isMarker = isMarker[window.lowerBound + column - 1]
                    if here == costs[row * width + column - 1] + (isMarker ? 0 : 1) {
                        steps.append((nil, column - 1, isMarker))
                        column -= 1
                        continue
                    }
                }
                steps.append((row - 1, nil, false))
                row -= 1
                if let from = jumps[row] { column = Int(from[column]) }
            }
            while steps.last?.quoted == nil, steps.last?.isSame == true { steps.removeLast() }
            steps.reverse()
            while steps.last?.quoted == nil, steps.last?.isSame == true { steps.removeLast() }
            let used = steps.compactMap(\.source)
            guard let first = used.first, let final = used.last else { continue }
            out.append(Match(
                cost: Int(cost),
                place: Int(paragraph[window.lowerBound + first])...Int(paragraph[window.lowerBound + final]),
                differences: differences(steps, wanted, window.lowerBound)
            ))
            if out.count == 10 { break }
        }
        return out
    }

    private func differences(
        _ steps: [(quoted: Int?, source: Int?, isSame: Bool)], _ wanted: QuotationWords, _ start: Int
    ) -> [Difference] {
        var out: [Difference] = [], quoted: [Substring] = [], source: [Substring] = []
        func end() {
            if !quoted.isEmpty || !source.isEmpty {
                out.append(Difference(
                    quoted: quoted.joined(separator: " "), source: source.joined(separator: " ")
                ))
            }
            (quoted, source) = ([], [])
        }
        for step in steps {
            if step.isSame { end(); continue }
            if let word = step.quoted { quoted.append(wanted.words[word].shown) }
            if let word = step.source { source.append(words[start + word].shown) }
        }
        end()
        return out
    }
}

extension QuotableText {
    /// Whether a page that a citation names can be where the passage is, by
    /// the first and last page it may be on. Nil if that can't be told, as
    /// with "chap. 3".
    public static func isCited(_ pages: String, from first: String, to last: String) -> Bool? {
        func number(_ text: some StringProtocol) -> (isRoman: Bool, value: Int)? {
            if let value = Int(text) { return (false, value) }
            let digits: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100]
            let values = text.lowercased().compactMap { digits[$0] }
            guard !values.isEmpty, values.count == text.count else { return nil }
            var total = 0
            for (index, value) in values.enumerated() {
                total += index + 1 < values.count && value < values[index + 1] ? -value : value
            }
            return (true, total)
        }
        guard let first = number(first), let last = number(last), !pages.isEmpty else { return nil }
        var isReadable = false
        for part in pages.split(whereSeparator: { ",;".contains($0) }) {
            let ends = part.split(whereSeparator: { "-\u{2013}\u{2014}".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard let from = ends.first.flatMap(number), ends.count <= 2 else { return nil }
            var to = from
            if ends.count == 2 {
                guard let end = number(ends[1]) else { return nil }
                to = end
                // "201–3" is 201–203.
                if !end.isRoman, end.value < from.value {
                    var scale = 1
                    while scale <= end.value { scale *= 10 }
                    to.value = from.value / scale * scale + end.value
                }
            }
            isReadable = true
            // Front matter and text count apart. A passage that begins in
            // one and ends in the other can't be told.
            guard first.isRoman == last.isRoman else { return nil }
            if from.isRoman == first.isRoman, from.value <= last.value, to.value >= first.value { return true }
        }
        return isReadable ? false : nil
    }
}
