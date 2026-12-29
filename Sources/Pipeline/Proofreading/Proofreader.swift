import CoreGraphics
import Document
import EPUB
import Foundation
import OCR

/// A word in a book's text that the scan may not bear out.
public struct DoubtfulWord: Sendable, Equatable, Identifiable {
    public enum Reason: Sendable, Equatable {
        /// Another reading of the scan has a different word here.
        case readDifferently
        /// The readings agree, but on something that isn't a word and would
        /// be with letters that scans often confuse, as "inakes" for "makes".
        case likelyMisread
        /// The word isn't in the dictionary, though the readings agree.
        case notInDictionary
    }

    public let id: UUID
    public var text: String
    /// UTF-16 range of the word in the chapter's markup.
    public var range: NSRange
    /// Where it stands on the page, from 0 to 1 with the origin at the
    /// lower left. Nil when no reading has anything in its place.
    public var box: CGRect?
    /// What the other readings have instead, likeliest first.
    public var readings: [String]
    public var reason: Reason
    /// False when tags run through the word, so it can't be replaced here.
    public var canReplace: Bool

    public init(
        id: UUID = UUID(), text: String, range: NSRange, box: CGRect? = nil,
        readings: [String] = [], reason: Reason, canReplace: Bool = true
    ) {
        self.id = id
        self.text = text
        self.range = range
        self.box = box
        self.readings = readings
        self.reason = reason
        self.canReplace = canReplace
    }
}

/// Finds the words of a page worth checking against its scan, by reading
/// the scan again with Apple Vision and with Tesseract.
///
/// Tested on 45 proofread pages: Vision's own confidence was 1 for every
/// word it got wrong, so it isn't used. Comparing with Tesseract found 72%
/// of the errors in prose. See Tools/spike-results/proofreading-2026-12-29.md.
public struct Proofreader: Sendable {
    /// Whether a word is in the dictionary.
    public typealias Lexicon = (String) -> Bool

    private let vision: any WordReader
    private let second: (any WordReader)?

    public init() {
        self.init(vision: VisionOCREngine(), second: TesseractOCREngine.detect())
    }

    init(vision: any WordReader, second: (any WordReader)?) {
        self.vision = vision
        self.second = second
    }

    /// What the readers make of one scanned page. Reading takes a second or
    /// two; comparing it with the text is quick and can be repeated after
    /// the text has changed.
    public struct PageReading: Sendable {
        let vision: [[ReadWord]]
        let second: [[ReadWord]]?

        /// The height of an ordinary word, as a share of the page's.
        public var wordHeight: CGFloat? {
            let heights = (vision + (second ?? [])).joined().map(\.box.height).sorted()
            return heights.isEmpty ? nil : heights[heights.count / 2]
        }
    }

    public func read(_ scan: CGImage, languages: [BCP47]) async throws -> PageReading {
        let hints = OCRHints(languages: languages)
        let first = try await vision.readWords(image: scan, hints: hints)
        try Task.checkCancellation()
        // Tesseract may lack this language. One reading still helps.
        let other = try? await second?.readWords(image: scan, hints: hints)
        try Task.checkCancellation()
        return PageReading(vision: first, second: other)
    }

    /// The doubtful words of a page, in the order they stand in `markup`.
    public static func doubts(
        in markup: String, page: PageText, reading: PageReading, isKnown: Lexicon
    ) -> [DoubtfulWord] {
        doubts(
            in: markup, ranges: page.own, carriedOver: page.carriedOver,
            vision: reading.vision, second: reading.second, isKnown: isKnown
        )
    }

    /// The text agrees with Vision this often only when it came from Vision.
    private static let ownReading = 0.975

    static func doubts(
        in markup: String, ranges: [NSRange], carriedOver: NSRange? = nil,
        vision: [[ReadWord]], second: [[ReadWord]]?, isKnown: Lexicon
    ) -> [DoubtfulWord] {
        let before = carriedOver.map { PageWords.words(in: markup, range: $0) } ?? []
        let own = ranges.map { PageWords.words(in: markup, range: $0) }
        let words = before + own.joined()
        guard !words.isEmpty else { return [] }
        let keys = words.map { PageWords.key($0.text) }
        let a = Reading(vision, for: keys)
        let b = second.map { lines in
            // Place on the page says best which words belong together. Only
            // words Vision missed are looked up by their order.
            let inOrder = Reading(lines, for: keys).words
            let onPage = PlacedWords(lines)
            return keys.indices.map { i in
                a.words[i].map { onPage.word(at: $0.pieces, for: keys[i]) } ?? inOrder[i]
            }
        }

        // The start of a paragraph from the page before isn't on this scan,
        // and neither is the end of one that runs on to the next.
        let agrees = keys.indices.map { i in
            !keys[i].isEmpty && (a.words[i]?.key == keys[i] || b?[i]?.key == keys[i])
        }
        let body = before.count..<(before.count + (own.first?.count ?? 0))
        let onScan = Self.onScan(agrees, before: before.count, body: body)

        let seen = a.words.compactMap(\.self)
        let agreeing = zip(a.words, keys).filter { $0?.key == $1 }.count
        let isVisionsText = !seen.isEmpty
            && Double(agreeing) / Double(seen.count) >= ownReading

        return words.indices.compactMap { i in
            let word = words[i], key = keys[i]
            guard !key.isEmpty, onScan(i) else { return nil }
            let isNumber = key.contains(where: \.isNumber)
            let known = isNumber || isKnown(word.text)
            func differs(_ other: Reading.Word) -> Bool {
                Self.differs(
                    other, from: word.text, key: key, known: known,
                    // Two readers that agree can't both be off the mark.
                    isSure: b == nil || a.words[i]?.key == b?[i]?.key, isKnown: isKnown
                )
            }
            let different = [a.words[i], b?[i]].compactMap(\.self).filter(differs)
            // Nonsense says more about the reader than about a sound word.
            let isPlausible = isNumber || !known || different.contains { isKnown($0.text) }

            let isRead: Bool
            if different.isEmpty || !isPlausible {
                isRead = false
            } else if different.count == 2 || b == nil || !known {
                isRead = true
            } else if b?[i].map(differs) == true {
                // Only the second reader differs. For numbers there is no
                // other check. Otherwise it counts when the text is Vision's
                // own.
                isRead = isNumber || isVisionsText
            } else {
                isRead = false
            }
            let repaired = isRead ? nil : LikelyWord.repair(word.text, isKnown: isKnown)
            guard isRead || repaired != nil || !known else { return nil }
            var readings = repaired.map { [$0] } ?? []
            for other in different where !readings.contains(other.text) {
                readings.append(other.text)
            }
            return DoubtfulWord(
                text: word.text, range: word.range,
                box: a.words[i]?.box ?? b?[i]?.box,
                readings: readings.sorted { isKnown($0) && !isKnown($1) },
                reason: isRead ? .readDifferently
                    : repaired != nil ? .likelyMisread : .notInDictionary,
                canReplace: word.isWhole
            )
        }
    }

    /// Whether a reading casts doubt on the word, rather than on itself.
    private static func differs(
        _ other: Reading.Word, from text: String, key: String, known: Bool,
        isSure: Bool, isKnown: Lexicon
    ) -> Bool {
        if other.key == key {
            // "his brother" for "hisbrother".
            let parts = other.text.split(separator: " ").map(String.init)
            return !known && parts.count > 1 && parts.allSatisfy(isKnown)
        }
        guard !other.key.isEmpty else { return false }
        // The reader lost the accents, or has only part of a sound word.
        if other.key == key.folding(options: .diacriticInsensitive, locale: nil),
           known || !isKnown(other.text) { return false }
        let isNumber = key.contains(where: \.isNumber)
        if known, !isNumber, key.allSatisfy(\.isASCII),
           key.hasPrefix(other.key) || key.hasSuffix(other.key) { return false }
        if isSure, isKnown(other.text) { return true }
        // A word with nothing in common is a neighbour or noise.
        if isNumber, other.key.contains(where: \.isNumber) { return true }
        if key.count == 1, other.key.count == 1 { return true }
        return WordAlignment.difference(key, other.key) <= 0.67
    }

    /// Words count from the first sure match in the paragraph before, and
    /// up to the last one in the page's own text. The word next to it may
    /// be a misread one.
    private static func onScan(
        _ agrees: [Bool], before: Int, body: Range<Int>
    ) -> (Int) -> Bool {
        func isSure(_ i: Int) -> Bool { i >= 0 && i + 2 < agrees.count && agrees[i...i + 2].allSatisfy(\.self) }
        let first = (0..<before).first { isSure($0) && $0 + 2 < before }
        let last = body.last { isSure($0 - 2) && $0 - 2 >= body.lowerBound }
        return { i in
            if i < before { return first.map { i >= $0 - 1 } ?? false }
            if body.contains(i), let last { return i <= last + 1 }
            return true
        }
    }

    /// One reading of the page, laid against the words of the text.
    fileprivate struct Reading {
        struct Word {
            var text: String, key: String
            /// One box, or two when the word is broken over a line.
            var pieces: [CGRect]
            var box: CGRect { pieces[0] }
        }
        /// What it has in place of each word of the text.
        let words: [Word?]

        init(_ lines: [[ReadWord]], for keys: [String]) {
            let read = Self.flatten(lines)
            words = WordAlignment.align(keys, read.map(\.key)).map { range in
                guard let range, let first = read[range].first else { return nil }
                return read[range].dropFirst().reduce(into: first) {
                    $0.text += " " + $1.text
                    $0.key += $1.key
                    $0.pieces += $1.pieces
                }
            }
        }

        /// Splits at dashes and joins words broken at the end of a line.
        private static func flatten(_ lines: [[ReadWord]]) -> [Word] {
            var lines = lines.filter { !$0.isEmpty }
            var out: [Word] = []
            for l in lines.indices {
                for w in lines[l].indices {
                    var word = lines[l][w]
                    var pieces = [word.box]
                    if w == lines[l].count - 1, word.text.last == "-",
                       let next = lineBelow(l, in: lines),
                       let rest = lines[next].first,
                       rest.text.first?.isLowercase == true {
                        pieces.append(rest.box)
                        word.text = word.text.dropLast() + rest.text
                        lines[next].removeFirst()
                    }
                    let parts = PageWords.split(word.text)
                    for part in parts {
                        out.append(Word(text: part, key: PageWords.key(part), pieces: pieces))
                    }
                }
            }
            return out
        }

        /// The line under this one in the same column.
        private static func lineBelow(_ index: Int, in lines: [[ReadWord]]) -> Int? {
            let box = bounds(lines[index])
            return lines.indices.filter { i in
                guard i != index, !lines[i].isEmpty else { return false }
                let other = bounds(lines[i])
                let drop = box.midY - other.midY
                return drop > box.height * 0.5 && drop < box.height * 3
                    && other.minX < box.maxX && other.maxX > box.minX
                    && abs(other.minX - box.minX) < box.width * 0.5
            }.max { bounds(lines[$0]).midY < bounds(lines[$1]).midY }
        }

        private static func bounds(_ line: [ReadWord]) -> CGRect {
            line.dropFirst().reduce(line[0].box) { $0.union($1.box) }
        }
    }

    /// A reading's words by where they stand.
    private struct PlacedWords {
        private let words: [ReadWord]

        init(_ lines: [[ReadWord]]) { words = Array(lines.joined()) }

        /// What stands at `places`. Nil when there's nothing there.
        func word(at places: [CGRect], for key: String) -> Reading.Word? {
            let around = places.map { place in
                words.filter { Self.overlap($0.box, place, margin: 0.6) > 0 }
                    .sorted { $0.box.minX < $1.box.minX }
            }
            func found(_ text: String) -> Reading.Word {
                Reading.Word(text: text, key: PageWords.key(text), pieces: places)
            }
            let nearby = around.joined().flatMap { Self.parts($0.text) }
            if let same = nearby.first(where: { PageWords.key($0) == key }) { return found(same) }

            let inside = zip(around, places).map { near, place in
                near.filter { Self.overlap($0.box, place, margin: 0) > 0.4 }
            }
            let hits = Array(inside.joined())
            guard !hits.isEmpty else { return nil }
            let whole = inside.map { $0.map(\.text).joined(separator: " ") }
                .enumerated().map { i, text in
                    // Both halves of a broken word, without the hyphen.
                    i + 1 < inside.count && text.hasSuffix("-") ? String(text.dropLast()) : text
                }.joined()
            let joined = PageWords.split(whole).joined(separator: " ")
            let joinedKey = PageWords.key(joined)
            if joinedKey == key { return found(joined) }
            // Glued to its neighbours, or cut short.
            let width = hits.map(\.box.width).reduce(0, +)
            let expected = places.map(\.width).reduce(0, +)
            if joinedKey.contains(key), width > expected * 1.2 { return found(joined).asRead(key) }

            return ([joined] + hits.flatMap { Self.parts($0.text) })
                .map(found).filter { !$0.key.isEmpty }
                .min {
                    WordAlignment.difference($0.key, key) < WordAlignment.difference($1.key, key)
                }
        }

        /// The share of the narrower box that the other covers, when both
        /// are on the same line. `margin` widens `place`, in line heights.
        private static func overlap(
            _ box: CGRect, _ place: CGRect, margin: CGFloat
        ) -> CGFloat {
            let place = place.insetBy(dx: -margin * place.height, dy: 0)
            let up = min(box.maxY, place.maxY) - max(box.minY, place.minY)
            let across = min(box.maxX, place.maxX) - max(box.minX, place.minX)
            guard up > 0.4 * min(box.height, place.height), across > 0 else { return 0 }
            return across / max(min(box.width, place.width), .ulpOfOne)
        }

        /// The word, and its parts if punctuation glues several together.
        private static func parts(_ text: String) -> [String] {
            PageWords.split(text).flatMap { word -> [String] in
                let parts = word.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "\u{2019}" }
                return parts.count > 1 ? [word] + parts.map(String.init) : [word]
            }
        }
    }
}

extension Proofreader.Reading.Word {
    /// The same place, counted as agreeing with `key`.
    fileprivate func asRead(_ key: String) -> Self {
        var word = self
        word.key = key
        return word
    }
}

/// Guesses the word behind a misreading that every reader makes.
enum LikelyWord {
    /// What scans turn into what.
    private static let confusions = [
        ("in", "m"), ("ni", "m"), ("rn", "m"), ("nn", "m"), ("iu", "m"), ("ii", "u"),
        ("c", "e"), ("e", "c"), ("c", "o"), ("r", "e"), ("r", "n"), ("n", "u"), ("u", "n"),
        ("l", "i"), ("i", "l"), ("t", "f"), ("h", "b"), ("b", "h"),
    ]

    /// Nil for a word that's sound, or that no single confusion explains.
    static func repair(_ word: String, isKnown: (String) -> Bool) -> String? {
        if word.contains(where: \.isNumber) { return number(word) }
        // A capital is more likely a name than a mistake.
        guard word.count > 3, word.first?.isLowercase == true, !isKnown(word) else { return nil }
        for (wrong, right) in confusions {
            var places: [Range<String.Index>] = []
            var from = word.startIndex
            while let found = word.range(of: wrong, range: from..<word.endIndex) {
                places.append(found)
                from = found.upperBound
            }
            let guesses = places.map { word.replacingCharacters(in: $0, with: right) }
                + (places.count > 1 ? [word.replacingOccurrences(of: wrong, with: right)] : [])
            if let guess = guesses.first(where: isKnown) { return guess }
        }
        return nil
    }

    /// "2oth" is 20th and "186o" 1860. A last l or s may be money.
    private static func number(_ word: String) -> String? {
        let ending = ["th", "st", "nd", "rd"].first { word.lowercased().hasSuffix($0) } ?? ""
        let stem = word.dropLast(ending.count)
        guard word.count > 2, stem.contains(where: \.isNumber), stem.last != "l" else { return nil }
        let digits: [Character: Character] = ["o": "0", "O": "0", "I": "1", "l": "1", "i": "1", "r": "1"]
        let fixed = String(stem.map { digits[$0] ?? $0 })
        guard fixed != stem, fixed.allSatisfy({ $0.isNumber || $0 == "," || $0 == "." })
        else { return nil }
        return fixed + word.suffix(ending.count)
    }
}
