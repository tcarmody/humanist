import Foundation

/// One PDF page's text, prepared for finding words in it.
///
/// Capitals, accents, ligatures and curly quotes don't matter, a phrase
/// can run over a line end, and a word hyphenated to fit its line is
/// found whole.
public struct PDFPageText: Sendable {
    /// The simplified text, as UTF-16.
    private let folded: [UInt16]
    /// Where each unit of `folded` starts and ends in the page's text.
    private let starts: [Int]
    private let ends: [Int]

    public init(_ pageText: String) {
        let characters = Array(pageText)
        var folded: [UInt16] = []
        var starts: [Int] = []
        var ends: [Int] = []
        folded.reserveCapacity(characters.count)
        starts.reserveCapacity(characters.count)
        ends.reserveCapacity(characters.count)
        var offset = 0
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let length = character.utf16.count
            defer {
                offset += length
                index += 1
            }
            if character == "\u{00AD}" { continue }
            if character.isWhitespace {
                // One space per run, and none inside a broken word.
                if folded.last == Self.space || Self.isInsideBrokenWord(characters, index) {
                    continue
                }
            } else if character == "-", Self.isBrokenWordHyphen(characters, index) {
                continue
            }
            for unit in Self.fold(character) {
                folded.append(unit)
                starts.append(offset)
                ends.append(offset + length)
            }
        }
        self.folded = folded
        self.starts = starts
        self.ends = ends
    }

    public var isEmpty: Bool { folded.isEmpty }

    /// Text copied from a page, without the page's line ends: each is a
    /// space, or nothing inside a word hyphenated to fit its line.
    public static func flowing(_ text: String) -> String {
        let characters = Array(text)
        var out = ""
        for (index, character) in characters.enumerated() {
            if character == "\u{00AD}" { continue }
            if character.isWhitespace {
                if out.isEmpty || out.last == " " || isInsideBrokenWord(characters, index) {
                    continue
                }
                out.append(" ")
            } else if character != "-" || !isBrokenWordHyphen(characters, index) {
                out.append(character)
            }
        }
        if out.last == " " { out.removeLast() }
        return out
    }

    /// Where `query` appears, as ranges in the page's text (UTF-16, as
    /// PDFKit counts).
    public func ranges(
        of query: String, wholeWords: Bool = false, within limit: NSRange? = nil
    ) -> [NSRange] {
        let words = query.split(whereSeparator: \.isWhitespace)
        let needle = words.map { $0.flatMap(Self.fold) }
            .joined(separator: [Self.space])
        let target = Array(needle)
        guard let first = target.first, folded.count >= target.count else { return [] }
        var out: [NSRange] = []
        var position = 0
        while position <= folded.count - target.count {
            guard folded[position] == first,
                  folded[position..<(position + target.count)].elementsEqual(target)
            else {
                position += 1
                continue
            }
            let end = position + target.count
            let range = NSRange(
                location: starts[position], length: ends[end - 1] - starts[position]
            )
            let isWanted = (!wholeWords || isWordBoundary(position) && isWordBoundary(end))
                && (limit.map { NSIntersectionRange($0, range) == range } ?? true)
            if isWanted { out.append(range) }
            position = isWanted ? end : position + 1
        }
        return out
    }

    private func isWordBoundary(_ position: Int) -> Bool {
        guard position > 0, position < folded.count else { return true }
        return !(Self.isWordUnit(folded[position - 1]) && Self.isWordUnit(folded[position]))
    }

    private static let space = UInt16(UInt8(ascii: " "))

    private static func isWordUnit(_ unit: UInt16) -> Bool {
        // Half of a surrogate pair counts as part of a word.
        guard let scalar = Unicode.Scalar(unit) else { return true }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    private static func fold(_ character: Character) -> [UInt16] {
        if let ascii = character.asciiValue {
            if character.isWhitespace { return [space] }
            let isCapital = (65...90).contains(ascii)
            return [UInt16(isCapital ? ascii + 32 : ascii)]
        }
        if character.isWhitespace { return [space] }
        switch character {
        case "\u{2018}", "\u{2019}": return [UInt16(UInt8(ascii: "'"))]
        case "\u{201C}", "\u{201D}": return [UInt16(UInt8(ascii: "\""))]
        default: break
        }
        let simplified = String(character)
            .precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            // Final sigma is the same letter.
            .replacingOccurrences(of: "\u{3C2}", with: "\u{3C3}")
        return Array(simplified.utf16)
    }

    /// A hyphen between a letter and a line end, with a lowercase
    /// letter starting the next line.
    private static func isBrokenWordHyphen(
        _ characters: [Character], _ index: Int
    ) -> Bool {
        guard index > 0, characters[index - 1].isLetter else { return false }
        var next = index + 1
        var crossesLine = false
        while next < characters.count, characters[next].isWhitespace {
            if characters[next].isNewline { crossesLine = true }
            next += 1
        }
        return crossesLine && next < characters.count && characters[next].isLowercase
    }

    /// Whether the whitespace at `index` follows such a hyphen, or a
    /// soft hyphen at a line end.
    private static func isInsideBrokenWord(
        _ characters: [Character], _ index: Int
    ) -> Bool {
        var previous = index - 1
        while previous >= 0, characters[previous].isWhitespace { previous -= 1 }
        guard previous >= 0 else { return false }
        return characters[previous] == "\u{00AD}"
            || characters[previous] == "-" && isBrokenWordHyphen(characters, previous)
    }
}
