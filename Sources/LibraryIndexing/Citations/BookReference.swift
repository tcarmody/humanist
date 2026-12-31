import EPUB
import Foundation

/// What a bibliography says about a book.
public struct BookReference: Sendable, Equatable {

    public struct Name: Sendable, Equatable {
        /// "Michel Foucault"
        public let full: String
        /// "Foucault"
        public let family: String
        /// "Michel". Nil for one-word names and organizations.
        public let given: String?

        /// "Foucault, Michel"
        public var inverted: String { given.map { "\(family), \($0)" } ?? family }

        /// "Foucault, M."
        var initialed: String {
            guard let given else { return family }
            let initials = given.split(whereSeparator: { $0 == " " || $0 == "." }).map { part in
                part.split(separator: "-").compactMap { $0.first.map { "\($0)." } }
                    .joined(separator: "-")
            }
            return "\(family), \(initials.joined(separator: " "))"
        }

        /// `sortedAs` is how the book files the name, if it says.
        public init(_ name: String, sortedAs: String? = nil) {
            let name = Self.tidied(name)
            let ending = ["jr", "jr.", "sr", "sr.", "ii", "iii", "iv", "phd", "ph.d.", "md"]
            func inTwo(_ text: String) -> (String, String)? {
                let parts = text.split(separator: ",").map { Self.tidied(String($0)) }
                guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
                      !ending.contains(parts[1].lowercased()) else { return nil }
                return (parts[0], parts[1])
            }
            if let (family, given) = inTwo(name) {
                self.family = family
                self.given = given
                full = "\(given) \(family)"
                return
            }
            full = name
            // Only when it is the same name: some books file every author
            // under "Unknown".
            if let (family, given) = sortedAs.flatMap(inTwo), name.contains(family) {
                self.family = family
                self.given = given
                return
            }
            var words = name.split(separator: " ").map(String.init)
            var last: [String] = []
            while words.count > 1, let word = words.last, ending.contains(word.lowercased()) {
                last.insert(words.removeLast(), at: 0)
            }
            // "Ignatius of Loyola" is filed under Ignatius.
            guard words.count > 1, let first = words.first?.lowercased(), first != "the",
                  !words.contains("of") else {
                family = name
                given = nil
                return
            }
            last.insert(words.removeLast(), at: 0)
            // "Simone de Beauvoir" is filed under de Beauvoir.
            while words.count > 1, let word = words.last, word.first?.isLowercase == true {
                last.insert(words.removeLast(), at: 0)
            }
            family = last.joined(separator: " ")
            given = words.joined(separator: " ")
        }

        private static func tidied(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        /// The names in a field that may hold several, along with dates and
        /// other notes from library catalogs.
        static func list(_ text: String, sortedAs: String? = nil) -> [Name] {
            let names = NameField.people(in: text)
            return names.map { Name($0, sortedAs: names.count == 1 ? sortedAs : nil) }
        }
    }

    public var title: String
    public var authors: [Name]
    public var editors: [Name]
    public var translators: [Name]
    public var publisher: String?
    /// Of this edition, as the EPUB gives it.
    public var year: String?
    public var isbn: String?
    public var language: String?

    public init(
        title: String, authors: [Name] = [], editors: [Name] = [],
        translators: [Name] = [], publisher: String? = nil, year: String? = nil,
        isbn: String? = nil, language: String? = nil
    ) {
        self.title = title
        self.authors = authors
        self.editors = editors
        self.translators = translators
        self.publisher = publisher
        self.year = year
        self.isbn = isbn
        self.language = language
    }

    /// For a book known only by its title and author.
    public init(title: String, author: String?) {
        self.init(title: title, authors: author.map { Name.list($0) } ?? [])
    }

    /// The title and author as the library has them, which the user may
    /// have corrected, with the rest from the file.
    public func corrected(title: String, author: String?) -> BookReference {
        var out = self
        if !title.isEmpty { out.title = Self.withoutSeries(title) }
        if let author, !author.isEmpty {
            let names = Name.list(author)
            // The library keeps the first author only.
            if let first = names.first, first.family != authors.first?.family {
                out.authors = names
            }
        }
        return out
    }

    // MARK: - Reading the package file

    /// Nil when the file can't be parsed or names no title.
    public init?(opf: Data) {
        guard let document = try? XMLDocument(data: opf) else { return nil }
        func elements(_ name: String) -> [XMLElement] {
            ((try? document.nodes(forXPath: "//*[local-name()='\(name)']")) ?? [])
                .compactMap { $0 as? XMLElement }
        }
        func attribute(_ name: String, of element: XMLElement) -> String? {
            element.attributes?.first { $0.localName == name }?.stringValue
        }
        func text(_ element: XMLElement?) -> String? {
            let words = element?.stringValue?.split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
            return words?.isEmpty == false ? words : nil
        }
        // EPUB 3 says these in elements of their own.
        var refinements: [String: [String: String]] = [:]
        for meta in elements("meta") {
            guard let target = attribute("refines", of: meta),
                  let property = attribute("property", of: meta),
                  let value = text(meta) else { continue }
            refinements[String(target.drop { $0 == "#" }), default: [:]][property] = value
        }
        func refined(_ property: String, of element: XMLElement) -> String? {
            attribute("id", of: element).flatMap { refinements[$0]?[property] }
        }

        let titles = elements("title")
        guard let title = text(titles.first {
            refined("title-type", of: $0) == "main"
        } ?? titles.first) else { return nil }
        self.init(title: Self.withoutSeries(title))

        for (kind, usualRole) in [("creator", "aut"), ("contributor", "")] {
            for element in elements(kind) {
                guard let name = text(element) else { continue }
                let role = NameField.role(in: name)
                    ?? (attribute("role", of: element) ?? refined("role", of: element)
                        ?? usualRole).lowercased()
                let names = Name.list(
                    name, sortedAs: attribute("file-as", of: element)
                        ?? refined("file-as", of: element)
                )
                switch role {
                case "aut", "author": authors += names
                case "edt", "editor": editors += names
                case "trl", "translator": translators += names
                default: break
                }
            }
        }
        authors = Self.once(authors)
        editors = Self.once(editors)
        translators = Self.once(translators)
        // Some files list everyone as an author too.
        let helpers = Set((editors + translators).map(\.full))
        let writers = authors.filter { !helpers.contains($0.full) }
        if !writers.isEmpty { authors = writers }

        publisher = text(elements("publisher").first).flatMap {
            ["unknown", "calibre"].contains($0.lowercased()) ? nil : $0
        }
        language = text(elements("language").first)

        let dates = elements("date")
        let date = dates.first { attribute("event", of: $0)?.contains("publication") == true }
            ?? dates.first { attribute("event", of: $0) == nil }
        // Some tools write the year 101 when they don't know it.
        // Fractions of a second mean the moment a file was made.
        year = text(date).flatMap { text in
            text.contains(/\.\d{3}/) ? nil : text.firstMatch(of: /\b(1[4-9]\d\d|20\d\d)\b/).map { String($0.1) }
        }

        isbn = elements("identifier").lazy.compactMap { element -> String? in
            guard let value = text(element) else { return nil }
            let digits = value.uppercased().filter { $0.isNumber || $0 == "X" }
            let says = value.lowercased().contains("isbn")
                || attribute("scheme", of: element)?.lowercased() == "isbn"
            let looksLikeOne = digits.count == 13
                && (digits.hasPrefix("978") || digits.hasPrefix("979"))
                && value.count <= 17
            guard says ? [10, 13].contains(digits.count) : looksLikeOne else { return nil }
            return digits
        }.first
    }

    private static func once(_ names: [Name]) -> [Name] {
        var seen = Set<String>()
        return names.filter {
            seen.insert($0.full.folding(
                options: [.caseInsensitive, .diacriticInsensitive], locale: nil
            )).inserted
        }
    }

    /// "On Revolution (Penguin Classics)" is On Revolution. Other brackets,
    /// such as "(2nd edition)", stay.
    static func withoutSeries(_ title: String) -> String {
        let short = title.replacingOccurrences(
            of: #"\s*[\(\[][^()\[\]]*(?:\b(?:classics?|library|series|collection|kindle edition|english edition)\b|#\s?\d)[^()\[\]]*[\)\]]\s*$"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        return short.isEmpty ? title : short
    }
}

/// Takes apart what EPUBs and library catalogs put in a name field.
enum NameField {

    /// "Edited by Andrew J. Mitchell", "Liu, Cixin, author".
    static func role(in text: String) -> String? {
        let text = text.lowercased()
        if text.hasPrefix("edited by ") { return "edt" }
        if text.hasPrefix("translated by ") { return "trl" }
        guard let note = text.range(of: roleNote, options: .regularExpression) else { return nil }
        return switch text[note].first(where: \.isLetter) {
        case "e": "edt"
        case "t": "trl"
        default: "aut"
        }
    }

    /// ", editor", "(ed.)". Not ", Ed", which can be a given name.
    private static let roleNote = #"(?i)(?:,\s*(?:editors?|translators?|authors?|eds|(?:ed|trans|tr)(?=\.))|\((?:editors?|translators?|eds?\.?|trans\.?|tr\.?)\))\.?(?=\s*(?:$|[,;]))"#

    /// Each person, as "Michel Foucault" or "Foucault, Michel".
    static func people(in text: String) -> [String] {
        var text = " " + text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for (pattern, replacement) in [
            // "1945-", "(1864-1920)", "ca. 1225-1274"
            (#",?\s*[\(\[]?(?:\b(?:b|d|ca|c|fl)\.\s*)?\b\d{3,4}\??\s?[-–—]\s?(?:\d{3,4}\b\??)?[\)\]]?\.?"#, ""),
            (#"(?i)^\s*(?:edited|translated|written)?\s*\bby\s"#, ""),
            (roleNote, ""),
            // "Slote, Sam.,Mitchell, Andrew J."
            (#"\.,(?=\p{Lu})"#, ";"),
            (#"\s(?:and|&)\s"#, ";"),
        ] {
            text = text.replacingOccurrences(
                of: pattern, with: replacement, options: .regularExpression
            )
        }
        return text.split(separator: ";").flatMap { separate(String($0)) }
            .map(tidied).filter { !$0.isEmpty && !nobody.contains($0.lowercased()) }
    }

    private static let nobody: Set<String> = [
        "unknown", "unknown author", "author unknown", "unknown, author", "anonymous", "anon", "various",
        "various authors", "author", "authors", "editor", "editors", "translator",
        "n/a", "none",
    ]
    private static let degrees: Set<String> = ["phd", "md", "sj", "op", "osb", "ma", "dphil"]
    private static let generations: Set<String> = ["jr", "sr", "ii", "iii", "iv"]

    /// Commas stand between family and given name, before "Jr.", and also
    /// between people.
    private static func separate(_ text: String) -> [String] {
        var parts: [String] = []
        for part in text.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) })
        where !part.isEmpty {
            let letters = part.lowercased().filter(\.isLetter)
            if !parts.isEmpty, generations.contains(letters) {
                // "King, Martin Luther, Jr." is King Jr., Martin Luther.
                parts[max(0, parts.count - 2)] += " \(part)"
            } else if degrees.contains(letters), part.count < 8,
                      parts.count > 1 || parts.last?.contains(" ") == true {
                // Titles aren't cited. "Smith, M. D." is a name, though.
                continue
            } else {
                parts.append(part)
            }
        }
        func words(_ part: String) -> [Substring] {
            part.split(separator: " ").filter { !generations.contains($0.lowercased().filter(\.isLetter)) }
        }
        var people: [String] = [], index = 0
        while index < parts.count {
            let part = parts[index]
            if index + 1 < parts.count {
                let own = words(part), next = words(parts[index + 1])
                let endsInInitial = next.last.map { $0.count == 2 && $0.hasSuffix(".") } ?? false
                if own.count == 1 || next.count == 1 || endsInInitial
                    || own.first?.first?.isLowercase == true {
                    people.append("\(part), \(parts[index + 1])")
                    index += 2
                    continue
                }
            }
            people.append(part)
            index += 1
        }
        return people
    }

    private static func tidied(_ name: String) -> String {
        var name = name.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        // The full stop at the end of a catalog entry, but not of "Jr." or "J."
        if name.hasSuffix("."), let last = name.dropLast().split(separator: " ").last,
           last.count > 2, !last.contains(".") { name.removeLast() }
        let words = name.split(separator: " ").map(String.init)
        let isShouted = words.count > 1 && !name.contains(where: \.isLowercase)
            && words.contains { $0.filter(\.isLetter).count > 3 }
        let particles: Set<String> = ["de", "du", "da", "di", "von", "van", "der", "den", "la", "of"]
        return words.enumerated().map { index, word in
            if index > 0, word == "Of" { return "of" }
            guard isShouted else { return word }
            if particles.contains(word.lowercased()) { return word.lowercased() }
            let letters = word.filter(\.isLetter)
            guard letters.count > 2, !word.dropLast().contains("."),
                  !generations.contains(letters.lowercased()) else { return word }
            if word.hasPrefix("MC"), word.count > 4 {
                return "Mc" + word.dropFirst(2).capitalized
            }
            return word.capitalized
        }.joined(separator: " ")
    }
}
