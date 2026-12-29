import Foundation

/// One word of a page's text, and where it sits in the chapter's markup.
struct PageWord: Equatable {
    /// The word without the punctuation around it, entities decoded.
    var text: String
    /// UTF-16 range of `text` in the markup.
    var range: NSRange
    /// False when markup runs through the word, as in `wor<em>d</em>`:
    /// replacing it would drop the tags.
    var isWhole: Bool
}

/// Splits markup and plain text into words the same way, so that a page's
/// text can be compared with a fresh reading of its scan.
enum PageWords {

    /// The words between the tags in `range` of `markup`.
    static func words(in markup: String, range: NSRange) -> [PageWord] {
        let text = markup as NSString
        let end = min(NSMaxRange(range), text.length)
        var words: [PageWord] = []
        var letters: [(String, NSRange)] = []
        var skipUntil: String?
        var at = range.location

        func finish() {
            defer { letters = [] }
            guard let first = letters.firstIndex(where: { isWordCharacter($0.0) }),
                  let last = letters.lastIndex(where: { isWordCharacter($0.0) })
            else { return }
            let core = letters[first...last]
            let range = NSUnionRange(core.first!.1, core.last!.1)
            words.append(PageWord(
                text: core.map(\.0).joined(), range: range,
                isWhole: !text.substring(with: range).contains("<")
            ))
        }

        while at < end {
            let unit = text.character(at: at)
            if unit == 0x3C {  // <
                let close = text.range(
                    of: ">", range: NSRange(location: at, length: end - at)
                )
                guard close.location != NSNotFound else { break }
                let tag = text.substring(
                    with: NSRange(location: at + 1, length: close.location - at - 1)
                )
                let name = tagName(tag)
                if let wanted = skipUntil {
                    if tag.hasPrefix("/"), name == wanted { skipUntil = nil }
                } else if !tag.hasPrefix("/"), !tag.hasSuffix("/"),
                          skipped.contains(name) || tag.contains("noteref") {
                    finish()
                    skipUntil = name
                } else if !inline.contains(name) {
                    finish()
                }
                at = NSMaxRange(close)
                continue
            }
            guard skipUntil == nil else { at += 1; continue }
            var piece = text.rangeOfComposedCharacterSequence(at: at)
            var string = text.substring(with: piece)
            if unit == 0x26, let entity = entity(in: text, at: at, end: end) {
                piece = entity.range
                string = entity.text
            }
            if isSeparator(string) || isRange(string, after: letters.last?.0, in: text, before: NSMaxRange(piece), end: end) {
                finish()
            } else {
                letters.append((string, piece))
            }
            at = NSMaxRange(piece)
        }
        finish()
        return words
    }

    /// The words of a line of plain text.
    static func split(_ line: String) -> [String] {
        line.replacingOccurrences(
            of: "(?<=[0-9])[-~](?=[0-9])", with: " ", options: .regularExpression
        ).split(whereSeparator: { isSeparator(String($0)) }).compactMap { part in
            guard let first = part.firstIndex(where: { isWordCharacter(String($0)) }),
                  let last = part.lastIndex(where: { isWordCharacter(String($0)) })
            else { return nil }
            return String(part[first...last])
        }
    }

    /// What two words must share to count as the same reading. Case,
    /// punctuation and the many forms of quotes and ligatures don't count.
    static func key(_ word: String) -> String {
        String(word.precomposedStringWithCompatibilityMapping.lowercased()
            .filter { $0.isLetter || $0.isNumber })
    }

    private static func isWordCharacter(_ s: String) -> Bool {
        s.first.map { $0.isLetter || $0.isNumber } ?? false
    }

    /// Dashes join words in print without a space.
    private static func isSeparator(_ s: String) -> Bool {
        guard let c = s.first else { return true }
        return c.isWhitespace || c == "\u{2014}" || c == "\u{2013}" || c == "/"
    }

    /// A hyphen between digits stands for a dash, as in 1861-1907.
    private static func isRange(
        _ s: String, after last: String?, in text: NSString, before next: Int, end: Int
    ) -> Bool {
        guard s == "-" || s == "~", next < end, let last, last.first?.isNumber == true
        else { return false }
        return (0x30...0x39).contains(text.character(at: next))
    }

    private static let inline: Set<String> = [
        "a", "abbr", "b", "bdi", "bdo", "cite", "dfn", "em", "i", "mark", "q",
        "s", "small", "span", "strong", "sub", "sup", "u",
    ]
    private static let skipped: Set<String> = ["code", "math", "pre", "script", "style", "svg"]

    private static func tagName(_ tag: String) -> String {
        String(tag.drop { $0 == "/" }.prefix { $0.isLetter || $0.isNumber }).lowercased()
    }

    private static func entity(
        in text: NSString, at start: Int, end: Int
    ) -> (text: String, range: NSRange)? {
        let limit = min(end - start, 12)
        let close = text.range(of: ";", range: NSRange(location: start, length: limit))
        guard close.location != NSNotFound else { return nil }
        let range = NSRange(location: start, length: NSMaxRange(close) - start)
        let name = text.substring(
            with: NSRange(location: start + 1, length: range.length - 2)
        )
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let code = digits.first == "x" || digits.first == "X"
                ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            guard let scalar = code.flatMap(Unicode.Scalar.init) else { return nil }
            return (String(scalar), range)
        }
        guard let known = named[name] else { return nil }
        return (known, range)
    }

    private static let named = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": "\u{A0}", "mdash": "\u{2014}", "ndash": "\u{2013}",
        "lsquo": "\u{2018}", "rsquo": "\u{2019}",
        "ldquo": "\u{201C}", "rdquo": "\u{201D}", "shy": "\u{AD}",
    ]
}
