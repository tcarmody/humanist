import Foundation

/// Chooses which of the passages that rank highest a chat gets to see. The
/// ranking compares meaning only, so it can put the same paragraph from
/// three copies of a book in the first three places, and a bibliography,
/// which names the subject in every line, before a page that explains it.
extension LibraryEmbeddingIndex {

    /// Headings and lines of an index or a table of contents are short,
    /// name the subject, and say nothing about it.
    public static let scrapLength = BookEmbeddingIndex.scrapLength
    /// How many times as many hits to look up as are needed, to have enough
    /// once repeats, lists of sources and scraps are out of the way.
    public static let spareHits = 8

    /// The first `count` hits that say something, then lists of sources and
    /// then scraps if there are too few. A passage that repeats one already
    /// chosen is left out. The hits need their text.
    ///
    /// A question about sources, such as "Which editions are in the
    /// bibliography?", keeps lists of sources in their places.
    public static func selection(of hits: [Hit], for question: String, count: Int) -> [Hit] {
        let wantsSources = asksForSources(question)
        var prose: [Hit] = [], lists: [Hit] = [], scraps: [Hit] = []
        for hit in hits {
            let text = hit.text ?? ""
            if !text.isEmpty, text.count < scrapLength {
                scraps.append(hit)
            } else if !wantsSources, PassageKind.isListOfSources(text) {
                lists.append(hit)
            } else {
                prose.append(hit)
            }
        }
        var chosen: [Hit] = [], prints: [PassagePrint] = []
        for hit in prose + lists + scraps where chosen.count < count {
            if let text = hit.text, !text.isEmpty {
                let print = PassagePrint(text)
                guard !prints.contains(where: print.repeats) else { continue }
                prints.append(print)
            }
            chosen.append(hit)
        }
        return chosen
    }

    private static func asksForSources(_ question: String) -> Bool {
        question.range(
            of: #"\b(bibliograph|works cited|further reading|references\b|publishe[rd]\b|editions?\b|isbn\b)"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
    }
}

/// The word sequences of a passage, to notice the same passage in another
/// copy or edition, where spelling, notes or scanning errors differ a little.
public struct PassagePrint {
    private let runs: Set<[Substring]>

    public init(_ text: String) {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil
        )
        let words = folded.split { !$0.isLetter && !$0.isNumber }
        runs = words.count < 3
            ? [words]
            : Set((0...(words.count - 3)).map { Array(words[$0..<($0 + 3)]) })
    }

    /// Whether most of the shorter passage is in the longer one. A passage
    /// that is quoted within a much longer one isn't a repeat.
    public func repeats(_ other: PassagePrint) -> Bool {
        let (short, long) = runs.count < other.runs.count ? (runs, other.runs) : (other.runs, runs)
        guard short.count * 2 >= long.count else { return false }
        return Double(short.intersection(long).count) >= 0.7 * Double(short.count)
    }
}

public enum PassageKind {
    /// Whether a passage only names books and articles, as bibliographies,
    /// bare citations, "also by" pages and copyright pages do. A note that
    /// says something about its sources is not such a list.
    public static func isListOfSources(_ text: String) -> Bool {
        if text.count < 3_000, matches(text, legal) || matches(text, alsoBy) { return true }
        // In a title "Is" is a capital, and in a sentence it rarely is. Text
        // all in capitals tells nothing either way.
        let hasCase = text.contains(where: \.isLowercase)
        let words = (hasCase ? text : text.lowercased())
            .split { !$0.isLetter && $0 != "'" && $0 != "’" }
        guard words.count >= 5 else { return false }
        let telling = words.filter { sentenceWords.contains(String($0)) }.count
        guard Double(telling) < 0.06 * Double(words.count),
              !words.contains(where: { tellingWords.contains(String($0)) })
        else { return false }

        if matches(text, year), matches(text, imprint)
            || matches(text, authorFirst) && matches(text, sourceWord) { return true }
        let long = words.filter { $0.count >= 4 }
        let capitals = Double(long.filter { $0.first?.isUppercase ?? false }.count)
            / Double(max(long.count, 1))
        if text.count < 300 {
            if matches(text, catalogLine) || matches(text, seeNote) { return true }
            if capitals >= 0.5, matches(text, locator) { return true }
            if capitals >= 0.8, long.count >= 4, matches(text, numbered) { return true }
        }
        // Titles one after another, without dates.
        return long.count >= 8 && capitals >= 0.8
    }

    private static func matches(_ text: String, _ pattern: NSRegularExpression) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func regex(
        _ pattern: String, _ options: NSRegularExpression.Options = []
    ) -> NSRegularExpression {
        // The patterns are constants, covered by tests.
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static let legal = regex(
        #"\ball rights reserved\b|\bcataloging.in.publication\b|\bISBN(-1[03])?:?\s*[\d-]{9,}"#
            + #"|\b\d-\d{2,7}-\d{2,7}-[\dX]\b|\bp\. ?cm\b|\bend of (the|this) project gutenberg\b"#,
        .caseInsensitive
    )
    private static let alsoBy = regex(
        #"^\W*(also by|by the same author|other (books|works|titles) (by|in)|books by)\b"#,
        .caseInsensitive
    )
    private static let year = regex(#"\b(1[4-9]|20)\d\d[a-z]?\b"#)
    /// "New York: Harcourt, 1951", "(Cambridge University Press, 1998)" and
    /// "(London, 1968)", but not "(January 25, 1882 – March 28, 1941)".
    private static let imprint = regex(
        #"\p{Lu}[\p{L}. ]+(, [\p{L}. ]+)?: ?\p{Lu}[^:;()]{1,60}, ?\[?(1[4-9]|20)\d\d"#
            + #"|\b(Press|Verlag|Publishers?|Books|Éditions|Editions), ?(1[4-9]|20)\d\d"#
            + #"|\((?!January|February|March|April|May\b|June|July|August|Sept|October|Nov|Dec)\p{Lu}[^()\d]{1,60}, ?(1[4-9]|20)\d\d\)"#
    )
    /// "Arendt, Hannah." or the dash that stands for the same author again.
    private static let authorFirst = regex(
        #"^\W*(\d+\W+)?(\p{Lu}[\p{L}'’-]+( \p{Lu}[\p{L}'’-]+)?, ?\p{Lu}[\p{L}.]*|[—–_-]{2,}|—[.,])"#
    )
    private static let sourceWord = regex(
        #"\b(eds?|trans|vols?|no|pp?|rev|repr|Press|Journal|Review|Quarterly|Verlag|Books|University|doi|https?)\b|[“"‘].+[”"’]|\d+[–-]\d+|\d{4}[a-z]?\)?\.?\s*$|[.,)] ?[\[(]?\d{4}[a-z]?[\])]*[.,]"#
    )
    /// "The last interview / Hannah Arendt." and "I. Title."
    private static let catalogLine = regex(
        #" / \p{Lu}[\p{L}.]+ (\p{L}[\p{L}.]* ){0,3}\p{Lu}\p{L}+\s*([.;]|$)|\bI\. Title\b"#
    )
    /// "13. On the concept of the aura, see Miriam Bratu Hansen."
    private static let seeNote = regex(#"^\W*(\d[\d,]*\W.*\b[Ss]ee|See)\b"#)
    /// "vol. 1, chap. 4", "p. 118" or a page number at the end.
    private static let locator = regex(
        #"\b(pp?|n|vol|chap|ch)\. ?\d|, \d+([–-]\d+)?\.?\s*$"#
    )
    private static let numbered = regex(#"^\W*\d+\W"#)
    /// Words that carry a sentence and are rare in titles.
    private static let sentenceWords: Set<String> = [
        "is", "are", "be", "been", "has", "have", "had", "that", "which",
        "who", "he", "she", "it", "they", "we", "I", "i", "you", "his", "her", "their", "this",
        "these", "not", "but", "would", "could", "can", "may", "will", "does", "did",
        "said", "because", "when", "if", "so", "there", "him", "them", "thus",
        "est", "sont", "était", "qui", "que", "il", "elle", "ne", "pas",
        "ist", "sind", "wird", "wurde", "hat", "nicht", "dass", "daß", "sich",
    ]
    /// One of these is enough: the passage tells something, or reports what a
    /// source says.
    private static let tellingWords: Set<String> = [
        "argues", "argued", "becomes", "believes", "calls", "claims", "defines",
        "describes", "described", "explains", "insists", "observes", "remarks", "says",
        "shows", "suggests", "suggested", "was", "were", "writes", "wrote",
    ]
}
