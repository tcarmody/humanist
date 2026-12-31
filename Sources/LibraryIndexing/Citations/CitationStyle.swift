import Foundation

/// A citation, with its title in italics.
public struct CitationText: Sendable, Equatable {
    struct Part: Sendable, Equatable {
        let text: String
        var isItalic = false
    }
    var parts: [Part] = []

    public var plain: String { parts.map(\.text).joined() }

    public var markdown: String {
        parts.map { $0.isItalic ? "*\($0.text)*" : $0.text }.joined()
    }

    public var html: String {
        parts.map { part in
            let text = Self.escaped(part.text)
            return part.isItalic ? "<i>\(text)</i>" : text
        }.joined()
    }

    public static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    mutating func add(_ text: String, italic: Bool = false) {
        parts.append(Part(text: text, isItalic: italic))
    }

    /// Ends a sentence, unless the text already does, as in "M."
    mutating func stop() {
        guard let last = plain.last(where: { $0 != "\u{201D}" }) else { return }
        if !".?!".contains(last) { add(".") }
    }
}

/// Where in a book a passage is.
public enum CitationPlace: Sendable, Equatable {
    /// Page numbers of the printed book: "201" or "201–203".
    case pages(String)
    /// Anything else, as it should read: "PDF p. 35".
    case other(String)

    init(_ page: PrintedPages.Page, to last: PrintedPages.Page?) {
        let last = last.flatMap { $0 == page || $0.isOfScan != page.isOfScan ? nil : $0 }
        let numbers = page.label + (last.map { "\u{2013}\($0.label)" } ?? "")
        self = page.isOfScan
            ? .other("PDF \(last == nil ? "p." : "pp.") \(numbers)") : .pages(numbers)
    }

    /// With "p." in front, for use outside a citation.
    public var labeled: String {
        switch self {
        case .pages(let numbers):
            (numbers.contains("\u{2013}") ? "pp. " : "p. ") + numbers
        case .other(let text): text
        }
    }
}

public enum CitationStyle: String, CaseIterable, Sendable, Identifiable {
    case chicago, mla, apa

    public static let userDefaultsKey = "humanist.citations.style"
    public static var current: CitationStyle {
        UserDefaults.standard.string(forKey: userDefaultsKey)
            .flatMap(CitationStyle.init(rawValue:)) ?? .chicago
    }

    public var id: Self { self }
    public var name: String {
        switch self {
        case .chicago: "Chicago (notes)"
        case .mla: "MLA"
        case .apa: "APA"
        }
    }

    public func cite(_ book: BookReference, at place: CitationPlace? = nil) -> CitationText {
        switch self {
        case .chicago: chicago(book, place)
        case .mla: mla(book, place)
        case .apa: apa(book, place)
        }
    }

    /// Michel Foucault, *Discipline and Punish*, trans. Alan Sheridan
    /// (Vintage, 1995), 201.
    private func chicago(_ book: BookReference, _ place: CitationPlace?) -> CitationText {
        var out = CitationText()
        if !book.authors.isEmpty {
            out.add(Self.list(book.authors.map(\.full), and: "and", most: 3) + ", ")
        } else if !book.editors.isEmpty {
            let ed = book.editors.count > 1 ? "eds." : "ed."
            out.add(Self.list(book.editors.map(\.full), and: "and", most: 3) + ", \(ed), ")
        }
        out.add(book.title, italic: true)
        if !book.authors.isEmpty, !book.editors.isEmpty {
            out.add(", ed. " + Self.list(book.editors.map(\.full), and: "and", most: 3))
        }
        if !book.translators.isEmpty {
            out.add(", trans. " + Self.list(book.translators.map(\.full), and: "and", most: 3))
        }
        let made = [book.publisher, book.year].compactMap(\.self).joined(separator: ", ")
        if !made.isEmpty { out.add(" (\(made))") }
        switch place {
        case .pages(let text), .other(let text): out.add(", " + text)
        case nil: break
        }
        out.stop()
        return out
    }

    /// Foucault, Michel. *Discipline and Punish*. Translated by Alan
    /// Sheridan, Vintage, 1995, p. 201.
    private func mla(_ book: BookReference, _ place: CitationPlace?) -> CitationText {
        var out = CitationText()
        let isEdited = book.authors.isEmpty && !book.editors.isEmpty
        let names = isEdited ? book.editors : book.authors
        if let first = names.first {
            switch names.count {
            case 1: out.add(first.inverted)
            case 2: out.add("\(first.inverted), and \(names[1].full)")
            default: out.add("\(first.inverted), et al.")
            }
            if isEdited { out.add(names.count > 1 ? ", editors" : ", editor") }
            out.stop()
            out.add(" ")
        }
        out.add(book.title, italic: true)
        out.stop()
        var rest: [String] = []
        if !isEdited, !book.editors.isEmpty {
            rest.append("Edited by " + Self.list(book.editors.map(\.full), and: "and", most: 2))
        }
        if !book.translators.isEmpty {
            rest.append((rest.isEmpty ? "Translated by " : "translated by ")
                + Self.list(book.translators.map(\.full), and: "and", most: 2))
        }
        rest += [book.publisher, book.year, place?.labeled].compactMap(\.self)
        if !rest.isEmpty {
            out.add(" " + rest.joined(separator: ", "))
            out.stop()
        }
        return out
    }

    /// Foucault, M. (1995). *Discipline and Punish* (A. Sheridan, Trans.;
    /// p. 201). Vintage.
    private func apa(_ book: BookReference, _ place: CitationPlace?) -> CitationText {
        var out = CitationText()
        let isEdited = book.authors.isEmpty && !book.editors.isEmpty
        let names = isEdited ? book.editors : book.authors
        let year = "(\(book.year ?? "n.d."))"
        if !names.isEmpty {
            out.add(Self.list(names.map(\.initialed), and: "&", most: 20, commaForTwo: true))
            if isEdited { out.add(names.count > 1 ? " (Eds.)" : " (Ed.)") }
            out.stop()
            out.add(" \(year). ")
        }
        out.add(book.title, italic: true)
        var notes: [String] = []
        if !book.translators.isEmpty {
            let names = book.translators.map { name in
                let parts = name.initialed.components(separatedBy: ", ")
                return parts.count == 2 ? "\(parts[1]) \(parts[0])" : name.full
            }
            notes.append(Self.list(names, and: "&", most: 20) + ", Trans.")
        }
        if let place { notes.append(place.labeled) }
        if !notes.isEmpty { out.add(" (\(notes.joined(separator: "; ")))") }
        out.stop()
        if names.isEmpty { out.add(" \(year).") }
        if let publisher = book.publisher {
            out.add(" " + publisher)
            out.stop()
        }
        return out
    }

    private static func list(
        _ names: [String], and: String, most: Int, commaForTwo: Bool = false
    ) -> String {
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        if names.count > most { return names[0] + " et al." }
        if names.count == 2, !commaForTwo { return "\(names[0]) \(and) \(last)" }
        return names.dropLast().joined(separator: ", ") + ", \(and) \(last)"
    }
}
