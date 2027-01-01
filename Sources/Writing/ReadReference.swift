import Foundation

/// Takes apart a reference from a Chicago bibliography, to write its notes.
/// What can't be told apart is left as it is, for the user to correct.
enum ReadReference {

    /// "Ong, Walter J.", with the period.
    static func author(in text: String) -> String {
        authorAndRest(text).author
    }

    static func forms(of reference: String) -> SourceForms {
        // A remark after the reference, such as "(Check the year.)", stays
        // in the list of sources only.
        let text = reference.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing(#/(\.[”"]?) \([^()]*\)\.?$/#) { String($0.1) }
        let parts = authorAndRest(text)
        let people = People(parts.author)
        let work = work(parts.rest)
        let entry = text.hasSuffix(".") || text.hasSuffix("/") ? text : text + "."
        return SourceForms(
            note: people.inNote + work.note,
            short: people.inShort + work.short,
            entry: italic(work.italics, in: entry, after: parts.author)
        )
    }

    // MARK: - Author

    private static func authorAndRest(_ text: String) -> (author: String, rest: String) {
        guard text.first.map({ !"\u{201C}\"".contains($0) }) == true else { return ("", text) }
        let words = text.split(separator: " ")
        for (index, word) in words.enumerated() where word.hasSuffix(".") && index + 1 < words.count {
            let before = words[..<index], next = words[index + 1]
            let core = word.dropLast()
            let isInitial = core.count == 1 || core.contains(#/^\p{Lu}(?:[.\-]+\p{Lu})+$/#)
            if isInitial {
                // "Ong, Walter J. Orality", but not "Wolf, Maryanne, and
                // Walter J. Ong", "Tolkien, J. R. R." or "Fitzgerald, F.
                // Scott. The Great Gatsby".
                // Only the first name is inverted.
                guard before.count(where: { $0.hasSuffix(",") }) == 1,
                      !before.contains(where: { $0 == "and" || $0 == "&" }),
                      !next.contains(#/^\p{Lu}\./#) else { continue }
                if next.hasSuffix("."), next.dropLast().allSatisfy(\.isLetter), index + 2 < words.count,
                   !words[index + 2].hasSuffix(":") { continue }
            } else if ["St", "Dr", "Mr", "Mrs", "Ms", "Vol", "No"].contains(core) {
                continue
            }
            let author = words[...index].joined(separator: " ")
            let rest = words[(index + 1)...].joined(separator: " ")
            // "The Epic of Gilgamesh. Translated by Andrew George."
            if !author.contains(","), rest.contains(#/^(?:Translated|Edited|Trans\.|Ed\.)\s|^[^.]*: [^.]*, \d{4}\.?$/#) {
                return ("", text)
            }
            return (author, rest)
        }
        return ("", text)
    }

    private struct People {
        /// "Michel Foucault, ", with a comma unless it is empty.
        var inNote = ""
        /// "Foucault, "
        var inShort = ""

        init(_ author: String) {
            var text = author
            var role = ""
            if let found = text.firstMatch(of: #/,? (ed|eds|trans|editors?)\.$/#) {
                role = found.1.hasPrefix("ed") ? (found.1.hasSuffix("s") ? ", eds." : ", ed.") : ", trans."
                text = String(text[..<found.range.lowerBound])
            }
            var helper = ""
            if let found = text.firstMatch(of: #/,? (with .+?)\.?$/#) {
                helper = " " + found.1
                text = String(text[..<found.range.lowerBound])
            }
            let hasMore = text.contains(#/,? et al\.?$/#)
            text = text.replacing(#/,? et al\.?$/#, with: "")
            if text.hasSuffix("."), !text.contains(#/\p{Lu}\.$|\b[JS]r\.$/#) { text.removeLast() }
            guard !text.isEmpty else { return }
            var names: [(full: String, family: String)] = []
            if text.contains(",") {
                let split = text.split(separator: #/,? (?:and|&) /#, maxSplits: .max).map(String.init)
                var parts = split[0].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                let family = parts.removeFirst()
                var first = parts.isEmpty ? family : "\(parts.removeFirst()) \(family)"
                if let ending = parts.first, ["Jr.", "Sr.", "Jr", "Sr", "II", "III"].contains(ending) {
                    first += " " + parts.removeFirst()
                }
                names = [(first, family)]
                    + (parts + split.dropFirst()).filter { !$0.isEmpty }.map { ($0, Self.family(of: $0)) }
            } else {
                // An organization, or a name of one word.
                names = [(text, text)]
            }
            func list(_ names: [String]) -> String {
                hasMore || names.count > 2 ? names[0] + " et al." : names.joined(separator: " and ")
            }
            inNote = list(names.map(\.full)) + helper + role + ", "
            inShort = list(names.map(\.family)) + ", "
        }

        private static func family(of name: String) -> String {
            var words = name.split(separator: " ").map(String.init)
            while words.count > 1, let last = words.last, ["Jr.", "Sr.", "Jr", "Sr", "II", "III"].contains(last) {
                words.removeLast()
            }
            var out = words.popLast() ?? name
            while words.count > 1, let word = words.last,
                  ["von", "van", "de", "der", "den", "di", "du", "la", "le", "del", "da"].contains(word.lowercased()) {
                out = words.removeLast() + " " + out
            }
            return out
        }
    }

    // MARK: - Work

    private struct Work {
        var note: String
        var short: String
        /// What is in italics, in order.
        var italics: [String]
    }

    private static func work(_ text: String) -> Work {
        if let title = text.firstMatch(of: #/^(?:“(.+?)”|"(.+?)")(?=[\s.,]|$)/#) {
            return part(String(title.1 ?? title.2 ?? ""), in: String(text[title.range.upperBound...]))
        }
        var parts = sentences(text)
        if parts.count == 1, let found = parts[0].firstMatch(of: #/^(.+?[?!]) ([^?!]+, (?:\d{4}|forthcoming|n\.d)\.?)$/#) {
            parts = [String(found.1), String(found.2)]
        }
        guard !parts.isEmpty else { return Work(note: "", short: "", italics: []) }
        let title = parts.removeFirst()
        return Work(
            note: italic(title) + rest(parts), short: italic(shortTitle(title)), italics: [title]
        )
    }

    /// An article, a chapter, a page or a thesis.
    private static func part(_ title: String, in rest: String) -> Work {
        let end = title.last.map { ".,".contains($0) } == true && !title.hasSuffix(" Esq.") ? String(title.dropLast()) : title
        let comma = end.last.map { "?!".contains($0) } == true ? "" : ","
        let start = "\u{201C}\(SourceForms.escaped(end))\(comma)\u{201D}"
        let short = "\u{201C}\(SourceForms.escaped(shortTitle(end)))\u{201D}"
        var rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " .,"))
        // "Translated by Ann Smith. Journal 12 …"
        var helpers = ""
        while rest.contains(#/^(?:Translated|Edited|Introduced|Revised|With) /#), case let parts = sentences(rest), parts.count > 1 {
            helpers += helper(parts[0]) + ", "
            guard let end = rest.range(of: parts[0])?.upperBound else { break }
            rest = rest[end...].trimmingCharacters(in: CharacterSet(charactersIn: " .,"))
        }
        func work(_ note: String, _ italics: [String]) -> Work {
            Work(
                note: note.isEmpty ? "\u{201C}\(SourceForms.escaped(end))\u{201D}" : "\(start) \(helpers)\(note)",
                short: short, italics: italics
            )
        }
        if rest.lowercased().hasPrefix("in ") {
            var parts = sentences(String(rest.dropFirst(3)))
            guard !parts.isEmpty else { return work("", []) }
            // "Book Title, edited by Ann Smith, 1–20".
            let first = parts.removeFirst().replacing(#/,? (?:pp?\. ?)?\d+[-–]\d+$/#, with: "")
            let helpers = first.firstMatch(of: #/, (edited|translated|ed\.|eds\.|trans\.)/#.ignoresCase())
            let book = String(first[..<(helpers?.range.lowerBound ?? first.endIndex)])
            let others = helpers.map { [first[$0.range.lowerBound...].dropFirst(2).capitalizedFirst] } ?? []
            return work("in " + italic(book) + Self.rest(others + parts), [book])
        }
        // "Journal 12, no. 3 (2010): 40–60. https://doi.org/…"
        if let found = rest.firstMatch(of: #/^(.+?)(,? (?:\d|vol\.|no\.|ser\.|n\.s\.|new ser).*?)? ?(\([^()]*\d{4}[^()]*\))(?:: ?[^ ]+)?/#) {
            let journal = String(found.1)
            let number = found.2.map(String.init) ?? ""
            return work("\(italic(journal))\(number) \(found.3):", [journal])
        }
        let pieces = sentences(rest).joined(separator: ", ")
        if rest.contains(#/^(?:Ph\.? ?D|M\.?A|Master|Doctoral)/#) {
            let bare = work("", []).note
            return Work(note: "\(bare) (\(SourceForms.escaped(pieces)))", short: short, italics: [])
        }
        guard let end = pieces.firstIndex(of: ",") else { return work(SourceForms.escaped(pieces), []) }
        let name = String(pieces[..<end])
        return work(italic(name) + SourceForms.escaped(String(pieces[end...])), [name])
    }

    /// What follows a book's title, as a note has it.
    private static func rest(_ parts: [String]) -> String {
        var parts = parts.filter { !$0.hasPrefix("http") }
        var made = ""
        if let last = parts.lastIndex(where: { $0.contains(#/\b(?:1[4-9]|20)\d\d\b|forthcoming|n\.d/#) }) {
            made = " (\(SourceForms.escaped(parts[last])))"
            parts = Array(parts[..<last])
        }
        let middle = parts.compactMap { part -> String? in
            if part.contains(#/^(?:Foreword|Introduc|Afterword|Preface|With |Original|First pub|Reprint)/#) { return nil }
            return helper(part)
        }
        return middle.map { ", " + $0 }.joined() + made
    }

    /// "Translated by Ann Smith" as a note has it.
    private static func helper(_ part: String) -> String {
        SourceForms.escaped(part
                .replacing(#/^Edited and translated by /#, with: "ed. and trans. ")
                .replacing(#/^Translated and edited by /#, with: "trans. and ed. ")
                .replacing(#/^(?:Translated by|Trans\.) /#, with: "trans. ")
                .replacing(#/^(?:Edited by|Ed\.|Eds\.) /#, with: "ed. ")
                .replacing(#/^Vol\. /#, with: "vol. ")
                .replacing(#/^Rev\. ed$/#, with: "rev. ed")
                .replacing(#/ ed$/#, with: " ed.")
                .replacing(#/^(?:Translat(?:ed|ion)|Edited|Revised|Selected|Compiled|Illustrated|Abridged|Introduced|With)\b/#) {
                    $0.output.lowercased()
                })
    }

    /// Parts that end with a period, without it. An abbreviation doesn't end
    /// one.
    private static func sentences(_ text: String) -> [String] {
        var out: [String] = [], part: [Substring] = []
        let words = text.split(separator: " ")
        for (index, word) in words.enumerated() {
            part.append(word)
            guard word.hasSuffix("."), index + 1 < words.count else { continue }
            let core = word.dropLast(), before = part.dropLast().last
            let isEdition = core == "ed" && before?.contains(#/^(?:\d+(?:st|nd|rd|th|d)|[Rr]ev\.|[Ee]nlarged|[Ee]xpanded)$/#) == true
            // "The Autobiography of Malcolm X. Grove Press, 1965."
            let isLast = before?.contains(#/^\p{Lu}\.$/#) == false && core.contains(#/^(?:[A-TV-Z]|[JS]r)$/#)
                && words[(index + 1)...].joined(separator: " ").contains(#/^[^.]*, (?:\d{4}|forthcoming)\b/#)
            if !isEdition, !isLast, core.contains(#/^(?:\p{Lu}|[A-Z](?:\.[A-Z])+|[Vv]ols?|[Nn]os?|[Ee]ds?|[Tt]rans|[Rr]ev|[Ss]t|Dr|Mrs?|Ms|[JS]r|diss|Univ|Inc|Co|vs|[Pp]p?|[Cc]h(?:ap)?)$/#) {
                continue
            }
            out.append(part.joined(separator: " "))
            part = []
        }
        if !part.isEmpty { out.append(part.joined(separator: " ")) }
        return out.map { $0.hasSuffix(".") && !$0.hasSuffix(" Jr.") && !$0.hasSuffix(" Sr.") && !$0.hasSuffix(" Esq.") ? String($0.dropLast()) : $0 }.filter { !$0.isEmpty }
    }

    private static func italic(_ text: String) -> String { "*\(SourceForms.escaped(text))*" }

    private static func italic(_ titles: [String], in entry: String, after author: String) -> String {
        var out = "", rest = entry[...]
        if rest.hasPrefix(author) {
            out = SourceForms.escaped(author)
            rest = rest.dropFirst(author.count)
        }
        // A journal comes after the title of the article, which can have its
        // name in it.
        if let end = rest.firstMatch(of: #/^ ?[“"].+?[”"](?=[\s.,]|$)/#)?.range.upperBound {
            out += SourceForms.escaped(String(rest[..<end]))
            rest = rest[end...]
        }
        for title in titles {
            guard !title.isEmpty, let found = rest.range(of: title) else { continue }
            out += SourceForms.escaped(String(rest[..<found.lowerBound])) + italic(title)
            rest = rest[found.upperBound...]
        }
        return out + SourceForms.escaped(String(rest))
    }

    /// The title without its subtitle and first article, and at most about
    /// four words of it.
    static func shortTitle(_ title: String) -> String {
        let main = title.split(separator: #/: |; | [–—] /#, maxSplits: 1).first.map(String.init) ?? title
        var words = main.split(separator: " ").map(String.init)
        if words.count > 2, ["the", "a", "an"].contains(words[0].lowercased()) {
            words.removeFirst()
            words[0] = words[0].capitalizedFirst
        }
        guard words.count > 4 else { return words.joined(separator: " ") }
        let small: Set = [
            "a", "an", "and", "as", "at", "but", "by", "for", "from", "in", "into", "is", "of", "on", "or",
            "the", "through", "to", "under", "with", "without",
        ]
        // Words that a title doesn't stop at, and can go on with.
        let open = small.union([
            "after", "against", "before", "between", "during", "its", "over", "their", "toward", "towards",
        ])
        func end(before index: Int) -> Int {
            var end = index
            while end > 0, open.contains(words[end - 1].lowercased()) { end -= 1 }
            return end
        }
        let cuts = words.indices.filter { $0 >= 2 && $0 < 4 && small.contains(words[$0].lowercased()) }
            + (words.count > 5 ? [4] : [])
        guard let end = cuts.map(end).first(where: { $0 >= 2 }) else { return words.joined(separator: " ") }
        return words[..<end].joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ","))
    }
}

private extension StringProtocol {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

extension SourceForms {

    public struct Person: Sendable {
        let full: String
        let inverted: String
        let family: String

        public init(full: String, inverted: String, family: String) {
            self.full = full
            self.inverted = inverted
            self.family = family
        }
    }

    /// A reference from a bibliography in Chicago style.
    public init(reference: String) { self = ReadReference.forms(of: reference) }

    /// A book. `made` is "Vintage, 1995".
    public init(
        title: String, authors: [Person] = [], editors: [Person] = [], translators: [Person] = [],
        made: String = ""
    ) {
        func listed(_ names: [String]) -> String {
            switch names.count {
            case 0, 1: names.first ?? ""
            case 2: names.joined(separator: " and ")
            default: names.dropLast().joined(separator: ", ") + ", and " + (names.last ?? "")
            }
        }
        /// Notes name two people at most.
        func inNote(_ names: [String]) -> String {
            Self.escaped(names.count > 2 ? names[0] + " et al." : listed(names))
        }
        let isEdited = authors.isEmpty && !editors.isEmpty
        let people = isEdited ? editors : authors
        let title = title.trimmingCharacters(in: .whitespaces)
        var note = "", short = "", entry = ""
        if let first = people.first {
            let role = isEdited ? (people.count > 1 ? ", eds." : ", ed.") : ""
            note = inNote(people.map(\.full)) + role + ", "
            short = inNote(people.map(\.family)) + ", "
            // The bibliography names six, or three of more.
            let others = people.dropFirst().prefix(people.count > 6 ? 2 : 5).map(\.full)
            entry = ([first.inverted] + others.dropLast()).joined(separator: ", ")
            if let last = others.last { entry += people.count > 6 ? ", \(last), et al." : ", and \(last)" }
            entry = Self.escaped(entry + role)
            entry += entry.hasSuffix(".") ? " " : ". "
        }
        let italic = "*\(Self.escaped(title))*"
        note += italic
        short += "*\(Self.escaped(ReadReference.shortTitle(title)))*"
        entry += italic + (title.last.map { ".?!".contains($0) } == true ? "" : ".")
        if !isEdited, !editors.isEmpty {
            note += ", ed. " + inNote(editors.map(\.full))
            entry += " Edited by \(Self.escaped(listed(editors.map(\.full))))."
        }
        if !translators.isEmpty {
            note += ", trans. " + inNote(translators.map(\.full))
            entry += " Translated by \(Self.escaped(listed(translators.map(\.full))))."
        }
        if !made.isEmpty {
            note += " (\(Self.escaped(made)))"
            entry += " \(Self.escaped(made))" + (made.hasSuffix(".") ? "" : ".")
        }
        self.init(note: note, short: short, entry: entry)
    }
}
