import Foundation

/// Splits text into words and reduces each to the form that search
/// compares: no case, accents, ligatures or soft hyphens. SQLite's own
/// accent folding covers Latin letters only, so `μηνιν` wouldn't find
/// `μῆνιν` without this.
enum FullTextTokenizer {
    struct Word {
        let folded: String
        let range: Range<String.Index>
    }

    /// Letters, marks and digits form words. Invisible joiners stay
    /// inside a word and are dropped when folding.
    private static let joiners: Set<Unicode.Scalar> = [
        "\u{00AD}", "\u{200B}", "\u{200C}", "\u{200D}", "\u{2060}",
    ]

    static func words(in text: String) -> [Word] {
        let scalars = text.unicodeScalars
        var out: [Word] = []
        var start: String.Index?
        var index = scalars.startIndex
        func close(at end: String.Index) {
            guard let from = start else { return }
            start = nil
            let folded = fold(String(scalars[from..<end]))
            if !folded.isEmpty { out.append(Word(folded: folded, range: from..<end)) }
        }
        while index < scalars.endIndex {
            let scalar = scalars[index]
            if CharacterSet.alphanumerics.contains(scalar) {
                if start == nil { start = index }
            } else if !(start != nil && joiners.contains(scalar)) {
                close(at: index)
            }
            index = scalars.index(after: index)
        }
        close(at: scalars.endIndex)
        return out
    }

    static func foldedText(_ text: String) -> String {
        words(in: text).map(\.folded).joined(separator: " ")
    }

    private static func fold(_ word: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in word.decomposedStringWithCompatibilityMapping
            .lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars {
            // Accents become separate marks once decomposed.
            if CharacterSet.nonBaseCharacters.contains(scalar)
                || joiners.contains(scalar) { continue }
            // Final sigma is the same letter as medial sigma.
            scalars.append(scalar == "ς" ? "σ" : scalar)
        }
        return String(scalars)
    }
}

/// What the user typed, parsed: every word must appear in a passage,
/// quoted words must appear together in order, and an unfinished last
/// word matches as a prefix.
public struct FullTextQuery: Sendable, Equatable {
    struct Term: Sendable, Equatable {
        /// Consecutive folded words.
        var words: [String]
        /// The last word may continue.
        var isPrefix: Bool
    }

    let terms: [Term]

    /// Nil when there is nothing to search for.
    public init?(_ input: String) {
        var terms: [Term] = []
        var current = ""
        var inQuotes = false
        func close(isPrefix: Bool) {
            let words = FullTextTokenizer.words(in: current).map(\.folded)
            if !words.isEmpty {
                terms.append(Term(words: words, isPrefix: isPrefix))
            }
            current = ""
        }
        for character in input {
            if "\"“”„«»".contains(character) {
                close(isPrefix: false)
                inQuotes.toggle()
            } else if character.isWhitespace, !inQuotes {
                close(isPrefix: false)
            } else {
                current.append(character)
            }
        }
        // Still typing: "intro" should already find "introduction". A
        // single letter would match most of the library.
        close(isPrefix: current.count >= 2 && current.last?.isWhitespace != true)
        guard !terms.isEmpty else { return nil }
        self.terms = terms
    }

    /// FTS5 syntax. Folded words hold only letters and digits, so
    /// quoting them is enough to keep operators out.
    var matchExpression: String {
        terms.map { term in
            "\"" + term.words.joined(separator: " ") + "\""
                + (term.isPrefix ? "*" : "")
        }.joined(separator: " AND ")
    }

    /// Where the query's words occur in `text`, for highlighting.
    public func matchRanges(in text: String) -> [Range<String.Index>] {
        let words = FullTextTokenizer.words(in: text)
        var out: [Range<String.Index>] = []
        for term in terms where term.words.count <= words.count {
            for start in 0...(words.count - term.words.count) {
                let isMatch = term.words.indices.allSatisfy { offset in
                    let word = words[start + offset].folded
                    let isLast = offset == term.words.count - 1
                    return term.isPrefix && isLast
                        ? word.hasPrefix(term.words[offset])
                        : word == term.words[offset]
                }
                if isMatch {
                    let end = words[start + term.words.count - 1].range.upperBound
                    out.append(words[start].range.lowerBound..<end)
                }
            }
        }
        return out.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// The part of a passage worth showing in a result list.
    public struct Excerpt: Sendable, Equatable {
        public let text: String
        public let matches: [Range<String.Index>]
    }

    /// Up to `length` characters of `text`, starting shortly before the
    /// first match so that it's always visible.
    public func excerpt(of text: String, length: Int = 280) -> Excerpt {
        var start = text.startIndex
        if let first = matchRanges(in: text).first,
           let near = text.index(
               first.lowerBound, offsetBy: -length / 4, limitedBy: text.startIndex
           ),
           // Begin on a whole word.
           let space = text[near..<first.lowerBound].firstIndex(of: " ") {
            start = text.index(after: space)
        }
        let end = text.index(start, offsetBy: length, limitedBy: text.endIndex)
            ?? text.endIndex
        let lead = start > text.startIndex ? "…" : ""
        let trail = end < text.endIndex ? "…" : ""
        let shown = "\(lead)\(text[start..<end])\(trail)"
        return Excerpt(text: shown, matches: matchRanges(in: shown))
    }
}
