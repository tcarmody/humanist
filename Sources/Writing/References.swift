import Foundation

/// A bibliography, one reference to a paragraph.
public enum References {

    /// The paragraphs that are references. In Chicago's lists, a line for a
    /// repeated author is replaced with the name.
    public static func read(_ blocks: [DraftBlock]) -> [String] {
        var author = ""
        return blocks.compactMap { block in
            guard block.headingLevel == nil else { return nil }
            var text = block.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if let line = text.firstMatch(of: #/^(?:[—–_]|-{3,}|⸺|⸻)[—–_\-⸺⸻]*[.,]?\s*/#) {
                guard !author.isEmpty else { return nil }
                text = author + " " + text[line.range.upperBound...]
            } else {
                author = ReadReference.author(in: text)
            }
            // A name, a period and a title. What is written about the list has
            // no year, as a rule.
            guard text.count < 1_000, text.firstMatch(of: #/\p{L}{2}\.[”"]?\s/#) != nil
            else { return nil }
            if case .listItem = block.kind { return text }
            return text.firstMatch(
                of: #/\b(?:1[4-9]|20)\d\d\b|\bforthcoming\b|\bn\.d\./#
            ) != nil ? text : nil
        }
    }

    public struct Book: Sendable {
        let id: UUID
        /// The title without its subtitle.
        let title: String
        let names: Set<String>

        public init(id: UUID, title: String, author: String?) {
            self.id = id
            let names = Set(References.words(author ?? "").filter {
                $0.count > 2 && !["and", "von", "van", "der", "the", "edited", "translated"].contains($0)
            })
            let families = Set(References.families(author ?? "")).intersection(names)
            // A David Hall isn't David Hume, whatever the book is called.
            self.names = families.isEmpty ? names : families
            // In "Nietzsche: The Gay Science" the title comes second. A title
            // that is only the author's name says nothing.
            var words = title.split(whereSeparator: { ":;([".contains($0) })
                .map { References.words(String($0)) }
                .first { part in
                    !part.allSatisfy {
                        names.contains($0) || ($0.count < 3 && $0.first?.isLetter == true)
                    }
                } ?? []
            if let first = words.first, ["the", "a", "an"].contains(first), words.count > 1 {
                words.removeFirst()
            }
            self.title = " " + words.joined(separator: " ") + " "
        }
    }

    /// The library's book for a reference: its title is in it, and a name of
    /// its author. Of several, the one with the longest title.
    public static func book(for reference: String, in books: [Book]) -> UUID? {
        let words = words(reference)
        let text = " " + words.joined(separator: " ") + " ", names = Set(words)
        return books.filter {
            $0.title.count > 2 && !$0.names.isDisjoint(with: names) && text.contains($0.title)
        }.max { $0.title.count < $1.title.count }?.id
    }

    /// "hume" for "David Hume" and for "Hume, David".
    private static func families(_ author: String) -> [String] {
        author.split(separator: #/;|&|\band\b/#).flatMap { part -> [String] in
            var names = part.split(separator: ",").map { words(String($0)) }.filter { !$0.isEmpty }
            names.removeAll { ["jr", "sr", "ii", "iii", "phd", "md", "ed", "eds"].contains($0.last ?? "") && $0.count == 1 }
            guard let first = names.first else { return [] }
            // "Le Guin, Ursula" is one name, and "Ann Smith, Bo Jones" two.
            let isInverted = names.count == 2 && (first.count == 1
                || ["le", "la", "de", "del", "du", "von", "van", "di", "da"].contains(first[0]))
            return (isInverted ? [first] : names).compactMap(\.last)
        }
    }

    private static func words(_ text: String) -> [String] {
        text.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "'", with: "")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
