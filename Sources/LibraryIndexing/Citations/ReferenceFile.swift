import Foundation

/// Files that Zotero and other reference managers import.
public enum ReferenceFile: String, CaseIterable, Sendable, Identifiable {
    case bibTeX, ris

    public var id: Self { self }
    public var name: String { self == .bibTeX ? "BibTeX" : "RIS" }
    public var fileExtension: String { self == .bibTeX ? "bib" : "ris" }

    public func text(for books: [BookReference]) -> String {
        switch self {
        case .bibTeX: Self.bibTeX(books)
        case .ris: books.map(Self.ris).joined(separator: "\r\n")
        }
    }

    // MARK: - BibTeX

    private static func bibTeX(_ books: [BookReference]) -> String {
        var used: Set<String> = []
        return books.map { book in
            let base = key(for: book)
            var name = base
            var number = 2
            while !used.insert(name).inserted {
                name = "\(base)-\(number)"
                number += 1
            }
            func names(_ names: [BookReference.Name]) -> String? {
                names.isEmpty ? nil : names.map { name in
                    // Braces keep an organization's name in one piece.
                    name.given == nil ? "{\(escaped(name.family))}" : escaped(name.inverted)
                }.joined(separator: " and ")
            }
            let fields: [(String, String?)] = [
                ("author", names(book.authors)),
                ("editor", names(book.editors)),
                ("translator", names(book.translators)),
                ("title", escaped(book.title)),
                ("publisher", book.publisher.map(escaped)),
                ("year", book.year),
                ("isbn", book.isbn),
                ("language", book.language.map(escaped)),
            ]
            let lines = fields.compactMap { field, value in
                value.map { "  \(field) = {\($0)}" }
            }
            return "@book{\(name),\n\(lines.joined(separator: ",\n"))\n}\n"
        }.joined(separator: "\n")
    }

    /// foucault1995discipline
    private static func key(for book: BookReference) -> String {
        func plain(_ text: String) -> String {
            String((text.applyingTransform(.toLatin, reverse: false) ?? text)
                .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .unicodeScalars
                .filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
                .map(Character.init))
        }
        let small: Set = ["a", "an", "the", "on", "of", "in", "and", "to", "le", "la", "der", "die", "das"]
        let words = book.title.split(whereSeparator: \.isWhitespace)
            .map { plain(String($0)) }.filter { !$0.isEmpty }
        let word = words.first { !small.contains($0) } ?? words.first ?? "book"
        let name = (book.authors.first ?? book.editors.first).map { plain($0.family) } ?? ""
        return name + (book.year ?? "") + word
    }

    private static func escaped(_ text: String) -> String {
        text.reduce(into: "") { out, character in
            switch character {
            case "\\": out += "\\textbackslash{}"
            case "{", "}", "&", "%", "$", "#", "_": out += "\\\(character)"
            default: out.append(character)
            }
        }
    }

    // MARK: - RIS

    private static func ris(_ book: BookReference) -> String {
        var lines = ["TY  - BOOK"]
        func add(_ tag: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            lines.append("\(tag)  - \(value)")
        }
        book.authors.forEach { add("AU", $0.inverted) }
        book.editors.forEach { add("ED", $0.inverted) }
        book.translators.forEach { add("A4", $0.inverted) }
        add("TI", book.title)
        add("PB", book.publisher)
        add("PY", book.year)
        add("SN", book.isbn)
        add("LA", book.language)
        lines.append("ER  - ")
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}
