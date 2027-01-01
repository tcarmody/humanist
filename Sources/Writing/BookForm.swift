import Foundation

/// What a section of a book's outline is in the finished book.
public enum BookRole: String, CaseIterable, Sendable {
    /// Has a number of its own, and chapters in it.
    case part
    /// Counted from the first to the last, also across parts.
    case chapter
    /// An introduction, a conclusion or the like.
    case unnumbered
    /// A dedication or an epigraph: on a page of its own, without its title
    /// and not in the contents.
    case page
}

/// A role with the number that goes with it.
public struct BookPlace: Equatable, Sendable {
    public let role: BookRole
    /// Nil if the role has none.
    public let number: Int?
    /// The title says the number itself, as in "Chapter 3: Rivers".
    public let isNumberInTitle: Bool

    /// "Part II" or "Chapter 3".
    public var label: String? {
        switch (role, number) {
        case (.part, let number?): "Part \(Self.roman(number))"
        case (.chapter, let number?): "Chapter \(number)"
        default: nil
        }
    }

    /// "II" or "3", for a list.
    public var shortNumber: String {
        number.map { role == .part ? Self.roman($0) : String($0) } ?? ""
    }

    static func roman(_ number: Int) -> String {
        var rest = number, out = ""
        for (value, letters) in [
            (100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"),
            (9, "IX"), (5, "V"), (4, "IV"), (1, "I"),
        ] {
            while rest >= value { out += letters; rest -= value }
        }
        return out
    }
}

extension WritingProject {

    public enum Form: String, CaseIterable, Sendable {
        /// One text with headings.
        case essay
        /// Has a title page, contents and chapters.
        case book
    }

    /// What was chosen, or else what the length says.
    public var form: Form {
        formName.flatMap { Form(rawValue: $0.value) }
            ?? ((target.value ?? 0) >= 40_000 ? .book : .essay)
    }

    public mutating func setForm(_ form: Form, by mac: String) {
        if formName == nil {
            formName = Stamped(form.rawValue, by: mac)
        } else {
            formName?.set(form.rawValue, by: mac)
        }
    }

    /// The place in the book of everything at the top of the outline and
    /// directly inside a part. Sections inside chapters have none, and so
    /// has everything in an essay.
    public var bookPlaces: [UUID: BookPlace] {
        guard form == .book else { return [:] }
        var places: [UUID: BookPlace] = [:]
        var parts = 0, chapters = 0
        func place(_ nodes: [Node], inPart: Bool) {
            for node in nodes {
                let title = node.item.title.value
                var role = node.item.role ?? .guessed(from: title)
                // A part in a part would need a third kind of number.
                if inPart, role == .part { role = .chapter }
                let number: Int?
                switch role {
                case .part: parts += 1; number = parts
                case .chapter: chapters += 1; number = chapters
                case .unnumbered, .page: number = nil
                }
                places[node.id] = BookPlace(
                    role: role, number: number,
                    isNumberInTitle: number != nil && BookRole.hasNumber(title)
                )
                if role == .part { place(node.children, inPart: true) }
            }
        }
        place(outline, inPart: false)
        return places
    }
}

extension OutlineItem {
    public var role: BookRole? { roleName.flatMap { BookRole(rawValue: $0.value) } }

    public mutating func setRole(_ role: BookRole, by mac: String) {
        if roleName == nil {
            roleName = Stamped(role.rawValue, by: mac)
        } else {
            roleName?.set(role.rawValue, by: mac)
        }
    }
}

extension BookRole {

    /// What a title says about the section, until the user decides.
    static func guessed(from title: String) -> BookRole {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.wholeMatch(of: #/(?i)(?:dedication|epigraph|copyright)\.?/#) != nil { return .page }
        if title.firstMatch(of: partNumber) != nil { return .part }
        // "Introduction: Why Read", but not "Introduction to Logic".
        let names = #/
            (?i) (?: introduction | preface | foreword | prologue | epilogue | conclusions?
                | afterword | postscript | coda | interlude | intermezzo
                | acknowledge?ments? | abbreviations | glossary | chronology | bibliography
                | notes | index | appendix (?: \s+ (?: [a-z] | \d+ ) )?
                | (?: a \s+ )? note \s+ on \s+ .* | about \s+ the \s+ author s? )
            \s* (?: [:.\u{2013}\u{2014}] .* )?
            /#
        return title.wholeMatch(of: names) != nil ? .unnumbered : .chapter
    }

    private static var partNumber: Regex<Substring> {
        #/(?i)^part\s+(?:\d+|[ivxl]+|one|two|three|four|five|six|seven|eight|nine|ten)\b/#
    }

    /// "Chapter 3: Rivers", "3. Rivers" or "Part One", but not "1984".
    static func hasNumber(_ title: String) -> Bool {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.firstMatch(of: partNumber) != nil { return true }
        if title.firstMatch(of: #/(?i)^chapter\s+(?:\d+|[ivxl]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty)\b/#) != nil {
            return true
        }
        return title.firstMatch(of: #/^(?:\d{1,2}|[IVXL]+)[.:)](?:\s|$)/#) != nil
    }
}
