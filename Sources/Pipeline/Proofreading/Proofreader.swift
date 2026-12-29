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
/// word it got wrong, so it isn't used. Tesseract disagreeing found 83% of
/// them. See Tools/spike-results/proofreading-2026-12-29.md.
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
    private static let ownReading = 0.985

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
        let b = second.map { Reading($0, for: keys) }

        // The start of a paragraph from the page before isn't on this scan,
        // and neither is the end of one that runs on to the next.
        let agrees = keys.indices.map { i in
            !keys[i].isEmpty && (a.words[i]?.key == keys[i] || b?.words[i]?.key == keys[i])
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
            let others = [a.words[i], b?.words[i]].compactMap(\.self)
            let different = others.filter { $0.key != key }
            let known = isKnown(word.text) || key.contains(where: \.isNumber)

            let isRead: Bool
            if different.isEmpty {
                isRead = false
            } else if different.count == 2 || b == nil {
                isRead = true
            } else if isVisionsText {
                // Vision only repeats itself, so the other reader decides,
                // unless it made a sound word into nonsense.
                isRead = !known || key.contains(where: \.isNumber)
                    || different.contains { isKnown($0.text) }
            } else {
                // Two of three independent readings agree with the text.
                isRead = !known
            }
            guard isRead || !known else { return nil }
            var readings: [String] = []
            for other in different where !readings.contains(other.text) {
                readings.append(other.text)
            }
            return DoubtfulWord(
                text: word.text, range: word.range,
                box: a.words[i]?.box ?? b?.words[i]?.box,
                readings: readings.sorted { isKnown($0) && !isKnown($1) },
                reason: isRead ? .readDifferently : .notInDictionary,
                canReplace: word.isWhole
            )
        }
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
    private struct Reading {
        struct Word { var text: String, key: String, box: CGRect }
        /// What it has in place of each word of the text.
        let words: [Word?]

        init(_ lines: [[ReadWord]], for keys: [String]) {
            let read = Self.flatten(lines)
            words = WordAlignment.align(keys, read.map(\.key)).map { range in
                guard let range, let first = read[range].first else { return nil }
                return read[range].dropFirst().reduce(into: first) {
                    $0.text += " " + $1.text
                    $0.key += $1.key
                    $0.box = $0.box.union($1.box)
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
                    if w == lines[l].count - 1, word.text.last == "-",
                       let next = lineBelow(l, in: lines),
                       let rest = lines[next].first,
                       rest.text.first?.isLowercase == true {
                        // The box stays on the first half.
                        word.text = word.text.dropLast() + rest.text
                        lines[next].removeFirst()
                    }
                    let parts = PageWords.split(word.text)
                    for part in parts {
                        out.append(Word(text: part, key: PageWords.key(part), box: word.box))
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
}
