import Foundation

/// One paragraph of a draft. Kept to what Word, Google Docs, an EPUB and the
/// editor all have, so that nothing is lost between them.
public struct DraftBlock: Equatable, Sendable {

    public enum Kind: Equatable, Sendable {
        case paragraph
        /// 1 is the highest.
        case heading(Int)
        /// A quotation set off from the text.
        case quotation
        /// `level` counts from 0.
        case listItem(isNumbered: Bool, level: Int)
    }

    public var kind: Kind
    public var spans: [DraftSpan]

    public init(_ kind: Kind = .paragraph, _ spans: [DraftSpan]) {
        self.kind = kind
        self.spans = spans
    }

    public init(_ kind: Kind = .paragraph, _ text: String) {
        self.init(kind, [DraftSpan(text)])
    }

    /// The words, without the notes.
    public var text: String { spans.map(\.text).joined() }

    public var headingLevel: Int? {
        if case .heading(let level) = kind { level } else { nil }
    }
}

/// Words with one look, or a note between words.
public struct DraftSpan: Equatable, Sendable {

    public struct Look: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let bold = Look(rawValue: 1)
        public static let italic = Look(rawValue: 2)
        public static let smallCaps = Look(rawValue: 4)
        public static let superscript = Look(rawValue: 8)
        public static let `subscript` = Look(rawValue: 16)
        public static let struckOut = Look(rawValue: 32)
        public static let underlined = Look(rawValue: 64)
    }

    /// A line break inside a paragraph is "\n".
    public var text: String
    public var look: Look
    public var link: String?
    /// The paragraphs of a footnote. `text` is empty then.
    public var note: [[DraftSpan]]?
    /// `text` is empty then too.
    public var citation: Citation?

    /// Not words, but something between them.
    var isObject: Bool { note != nil || citation != nil }

    public init(_ text: String, _ look: Look = [], link: String? = nil) {
        self.text = text
        self.look = look
        self.link = link
    }

    public static func note(_ paragraphs: [[DraftSpan]]) -> DraftSpan {
        var span = DraftSpan("")
        span.note = paragraphs
        return span
    }

    public static func cite(_ citation: Citation) -> DraftSpan {
        var span = DraftSpan("")
        span.citation = citation
        return span
    }

    /// Whether a link leads anywhere outside the draft. Files can't have
    /// links to what isn't an address.
    static func isWebAddress(_ link: String) -> Bool {
        guard let parts = URLComponents(string: link), let scheme = parts.scheme?.lowercased() else {
            return false
        }
        return scheme == "mailto" || (["http", "https"].contains(scheme) && parts.host?.isEmpty == false)
    }

    /// Neighbors that look the same as one, without empty ones.
    public static func joined(_ spans: [DraftSpan]) -> [DraftSpan] {
        spans.reduce(into: []) { out, span in
            if span.isObject {
                out.append(span)
            } else if span.text.isEmpty {
                return
            } else if let last = out.last, !last.isObject,
                      last.look == span.look, last.link == span.link {
                out[out.count - 1].text += span.text
            } else {
                out.append(span)
            }
        }
    }

    /// Without the white space at both ends.
    public static func trimmed(_ spans: [DraftSpan]) -> [DraftSpan] {
        var spans = joined(spans)
        while let first = spans.first, !first.isObject {
            spans[0].text = String(first.text.drop(while: \.isWhitespace))
            if !spans[0].text.isEmpty { break }
            spans.removeFirst()
        }
        while let last = spans.last, !last.isObject {
            var text = last.text
            while text.last?.isWhitespace == true { text.removeLast() }
            spans[spans.count - 1].text = text
            if !text.isEmpty { break }
            spans.removeLast()
        }
        return spans
    }
}

extension [DraftBlock] {
    /// Words in the text, as Word counts them without notes.
    public var wordCount: Int {
        reduce(0) { $0 + DraftWords.count(in: $1.text) }
    }

    public var noteCount: Int {
        reduce(0) { $0 + $1.spans.count { $0.note != nil } }
    }
}

public enum DraftWords {
    /// Runs of characters between white space that hold a letter or number.
    public static func count(in text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace)
            .count { $0.contains { $0.isLetter || $0.isNumber } }
    }
}
