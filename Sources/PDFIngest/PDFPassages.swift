import Foundation

/// Splits a PDF page's text into passages.
///
/// A PDF stores lines, not paragraphs, so paragraph ends are inferred
/// from line lengths and punctuation. The split depends only on the
/// page's text, which lets a passage number saved in the search index
/// lead back to the same words when the page is opened.
public enum PDFPassages {
    public struct Passage: Equatable, Sendable {
        /// On one line, with words broken across lines rejoined.
        public let text: String
        /// Where it sits in the page's text (UTF-16, as PDFKit counts).
        public let range: NSRange
    }

    /// Past this length a passage ends at the next full stop.
    private static let softLimit = 1000
    /// Past this length it ends at the next line, whatever that is.
    private static let hardLimit = 3000

    public static func split(_ pageText: String) -> [Passage] {
        let page = pageText as NSString
        var lines: [(text: String, range: NSRange)] = []
        page.enumerateSubstrings(
            in: NSRange(location: 0, length: page.length), options: .byLines
        ) { line, range, _, _ in
            lines.append((
                (line ?? "").trimmingCharacters(in: .whitespaces), range
            ))
        }
        // A full line's length, ignoring headings and page numbers.
        let lengths = lines.map(\.text.count).filter { $0 > 0 }.sorted()
        guard !lengths.isEmpty else { return [] }
        let fullLine = Double(lengths[lengths.count * 3 / 4])

        var out: [Passage] = []
        var text = ""
        var range: NSRange?
        func finish() {
            if let range, text.count >= 2 {
                out.append(Passage(text: text, range: range))
            }
            text = ""
            range = nil
        }
        for line in lines {
            guard !line.text.isEmpty else {
                finish()
                continue
            }
            append(line.text, to: &text)
            range = range.map { NSUnionRange($0, line.range) } ?? line.range
            let endsSentence = endsSentence(line.text)
            let isShort = Double(line.text.count) < fullLine * 0.8
            if endsSentence && (isShort || text.count >= softLimit)
                || text.count >= hardLimit {
                finish()
            }
        }
        finish()
        return out
    }

    private static func append(_ line: String, to text: inout String) {
        let line = line.split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard let last = text.last else {
            text = line
            return
        }
        let isBrokenWord = last == "\u{00AD}"
            || (last == "-" && text.dropLast().last?.isLetter == true
                && line.first?.isLowercase == true)
        if isBrokenWord {
            text.removeLast()
            text += line
        } else {
            text += " " + line
        }
    }

    private static func endsSentence(_ line: String) -> Bool {
        let closers: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", ")", "]", "\u{BB}"]
        guard let last = line.last(where: { !closers.contains($0) }) else {
            return false
        }
        return ".?!:\u{2026}".contains(last)
    }
}
