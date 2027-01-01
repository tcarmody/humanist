import Foundation

/// A place in the text that names a source of the project. What it says,
/// the whole reference or the short form, depends on what comes before it,
/// so that isn't stored.
public struct Citation: Hashable, Sendable {
    /// A `CitedSource`.
    public var source: UUID
    /// "201" or "201–203". Empty for the work as a whole.
    public var pages: String
    /// Shown where the source isn't known, as in another app.
    public var text: String

    public init(_ source: UUID, pages: String = "", text: String = "") {
        self.source = source
        self.pages = Self.tidied(pages)
        self.text = text
    }

    /// "pp. 45-46" is 45–46. Anything else, such as "chap. 3", stays.
    public static func tidied(_ pages: String) -> String {
        pages.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(#/^pp?\.?\s*(?=\d)/#, with: "")
            .replacing(#/(\d)\s*[-–—]+\s*(?=\d)/#) { "\($0.1)\u{2013}" }
    }

    // MARK: - As a link

    private static let scheme = "humanist-cite"

    /// How a citation is stored. Versions of Humanist from before there were
    /// citations keep it, as they keep any link.
    var link: String {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.path = source.uuidString
        if !pages.isEmpty { parts.queryItems = [URLQueryItem(name: "pages", value: pages)] }
        return parts.string ?? "\(Self.scheme):\(source.uuidString)"
    }

    init?(link: String, text: String) {
        guard link.hasPrefix(Self.scheme + ":"), let parts = URLComponents(string: link),
              let source = UUID(uuidString: parts.path) else { return nil }
        self.init(
            source, pages: parts.queryItems?.first { $0.name == "pages" }?.value ?? "", text: text
        )
    }
}

/// How a source is written in the three places where Chicago style names
/// it. Titles are between asterisks, for italics.
public struct SourceForms: Codable, Hashable, Sendable {
    /// In the first note. One that ends with a colon has it before the
    /// pages, as articles do.
    public var note: String
    /// In later notes.
    public var short: String
    /// In the bibliography.
    public var entry: String

    public init(note: String, short: String, entry: String) {
        self.note = note
        self.short = short
        self.entry = entry
    }

    public func spans(isFirst: Bool, pages: String) -> [DraftSpan] {
        let form = isFirst ? note : short, pages = Self.escaped(pages)
        guard form.hasSuffix(":") else {
            return DraftSpan.marked(pages.isEmpty ? form : "\(form), \(pages)")
        }
        return DraftSpan.marked(pages.isEmpty ? String(form.dropLast()) : "\(form) \(pages)")
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "*", with: "\\*")
    }
}

extension DraftSpan {
    /// Text with its italics between asterisks.
    public static func marked(_ text: String) -> [DraftSpan] {
        var out: [DraftSpan] = [], look: Look = [], part = "", isEscaped = false
        for character in text {
            if isEscaped {
                if character != "*" { part.append("\\") }
                part.append(character)
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
            } else if character == "*" {
                out.append(DraftSpan(part, look))
                part = ""
                look.formSymmetricDifference(.italic)
            } else {
                part.append(character)
            }
        }
        if isEscaped { part.append("\\") }
        return joined(out + [DraftSpan(part, look)])
    }
}

/// A book or anything else that the project cites or has gathered.
public struct CitedSource: Codable, Equatable, Sendable, Identifiable {
    /// The library's id for a book, and otherwise that of the material, so
    /// that two Macs name the same source alike.
    public let id: UUID
    /// Worked out from the book or from an imported reference.
    public private(set) var found: Stamped<SourceForms>
    /// The user's own wording, which wins.
    public private(set) var own: Stamped<SourceForms?>

    public var forms: SourceForms { own.value ?? found.value }

    init(_ id: UUID, _ forms: SourceForms, by mac: String) {
        self.id = id
        found = Stamped(forms, by: mac)
        own = Stamped(nil, by: mac)
    }

    mutating func setFound(_ forms: SourceForms, by mac: String) { found.set(forms, by: mac) }
    mutating func setOwn(_ forms: SourceForms?, by mac: String) { own.set(forms, by: mac) }

    mutating func merge(_ other: CitedSource) {
        found.merge(other.found)
        own.merge(other.own)
    }
}

extension ProjectMaterial {
    /// What a citation of this names. Nil for a note of the user's own.
    public var sourceID: UUID? {
        switch kind {
        case .book, .mark, .source: bookID ?? id
        case .note, nil: nil
        }
    }
}

extension WritingProject {

    /// Keep how a source is written. Returns whether that is new.
    @discardableResult
    public mutating func setForms(_ forms: SourceForms, of id: UUID, by mac: String) -> Bool {
        guard let known = sources[id] else {
            sources[id] = CitedSource(id, forms, by: mac)
            return true
        }
        guard known.found.value != forms else { return false }
        sources[id]?.setFound(forms, by: mac)
        return true
    }

    /// The user's own wording for a source, or nil to go back.
    public mutating func setOwnForms(_ forms: SourceForms?, of id: UUID, by mac: String) {
        sources[id]?.setOwn(forms, by: mac)
    }

    /// Take a source as another project has it.
    public mutating func add(_ source: CitedSource) {
        if sources[source.id] == nil { sources[source.id] = source }
    }

    public struct BibliographyEntry: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let text: [DraftSpan]
        /// How many times the draft cites it.
        public let count: Int
    }

    /// Everything that is cited, by author. With `isComplete`, what was
    /// gathered and isn't cited is there too.
    public func bibliography(of citations: [Citation], isComplete: Bool = false) -> [BibliographyEntry] {
        var counts: [UUID: Int] = [:]
        for citation in citations { counts[citation.source, default: 0] += 1 }
        if isComplete {
            for material in allMaterials {
                if let id = material.sourceID { counts[id, default: 0] += 0 }
            }
        }
        return counts.compactMap { id, count -> (String, BibliographyEntry)? in
            guard let entry = sources[id]?.forms.entry, !entry.isEmpty else { return nil }
            let spans = DraftSpan.marked(entry)
            return (Self.sortKey(spans), BibliographyEntry(id: id, text: spans, count: count))
        }
        .sorted { ($0.0, $0.1.id.uuidString) < ($1.0, $1.1.id.uuidString) }
        .map(\.1)
    }

    private static func sortKey(_ entry: [DraftSpan]) -> String {
        var text = entry.map(\.text).joined()
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        // Without an author it is filed under the title.
        if entry.first?.look.contains(.italic) == true || "\u{201C}\"".contains(text.first ?? " ") {
            text = text.replacing(#/^[“"]?(?:(?:the|an?)\s)?/#, with: "")
        }
        // "Ong, Walter" comes before "Ongaro, Ann".
        return text.filter { $0.isLetter || $0.isNumber || $0 == " " }
    }
}

extension [DraftBlock] {
    /// Every citation, in the order they are read.
    public var citations: [Citation] {
        flatMap { block in
            block.spans.flatMap { span in
                (span.note?.joined().compactMap(\.citation) ?? []) + [span.citation].compactMap(\.self)
            }
        }
    }

    /// With the words of the citations in place, for other apps and for
    /// reading: the whole reference the first time, then the short form.
    public func withCitations(from sources: [UUID: CitedSource]) -> [DraftBlock] {
        var seen: Set<UUID> = []
        func words(_ spans: [DraftSpan]) -> [DraftSpan] {
            DraftSpan.joined(spans.flatMap { span -> [DraftSpan] in
                if let note = span.note { return [.note(note.map(words))] }
                guard let citation = span.citation else { return [span] }
                guard let forms = sources[citation.source]?.forms else {
                    return [DraftSpan(citation.text)]
                }
                return forms.spans(
                    isFirst: seen.insert(citation.source).inserted, pages: citation.pages
                )
            })
        }
        return map { DraftBlock($0.kind, words($0.spans)) }
    }
}
