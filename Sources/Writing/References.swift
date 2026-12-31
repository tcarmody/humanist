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
            } else if let end = text.firstMatch(of: #/\p{Ll}{2}\.\s/#) {
                // "Wolf, Maryanne. Proust and the Squid." An initial isn't
                // the end of a name.
                author = String(text[..<end.range.upperBound]).trimmingCharacters(in: .whitespaces)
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
            self.names = names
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

    private static func words(_ text: String) -> [String] {
        text.replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "'", with: "")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}
