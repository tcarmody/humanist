import Foundation

/// Counts where some text appears in each chapter of one book, for the
/// reader's find bar.
///
/// The page on screen does its own search to mark the matches, in
/// `ReaderPageScripts.find`. Both read a chapter the same way, so that the
/// third match here is the third match there: change them together.
public struct BookFinder: Sendable {
    /// Nothing matches across the start or end of these.
    public static let blocks = """
    address article aside blockquote body caption dd details div dl dt \
    fieldset figcaption figure footer form h1 h2 h3 h4 h5 h6 header hr legend \
    li main nav ol p pre section summary table tbody td tfoot th thead tr ul
    """
    /// Elements whose text isn't shown.
    public static let skipped = "script style template title head"

    private static let blockNames = Set(blocks.split(separator: " ").map(String.init))
    private static let skippedNames = Set(skipped.split(separator: " ").map(String.init))

    private let chapters: [[UInt16]]

    /// - Parameter chapters: XHTML, in reading order.
    public init(chapters: [String?]) {
        self.chapters = chapters.map { $0.map(Self.text) ?? [] }
    }

    /// The text to look for, without case, accents, soft hyphens or the
    /// difference between straight and curly quotes. Empty when nothing is
    /// left.
    public static func needle(_ query: String) -> String {
        var folder = Folder()
        folder.append(query)
        return String(decoding: folder.text, as: UTF16.self)
            .trimmingCharacters(in: .whitespaces)
    }

    /// How often `needle` appears in each chapter.
    public func counts(of needle: String) -> [Int] {
        let needle = Array(needle.utf16)
        guard let first = needle.first else { return chapters.map { _ in 0 } }
        return chapters.map { chapter in
            chapter.withUnsafeBufferPointer { text in
                needle.withUnsafeBufferPointer { needle in
                    var count = 0
                    var at = 0
                    while at + needle.count <= text.count {
                        if text[at] == first, needle.indices.allSatisfy({
                            text[at + $0] == needle[$0]
                        }) {
                            count += 1
                            at += needle.count
                        } else {
                            at += 1
                        }
                    }
                    return count
                }
            }
        }
    }

    /// A chapter's text, folded, with a line break between blocks.
    static func text(of xhtml: String) -> [UInt16] {
        let bytes = Array(xhtml.utf8)
        var folder = Folder()
        var at = xhtml.range(of: "<body", options: .caseInsensitive)
            .map { xhtml.utf8.distance(from: xhtml.startIndex, to: $0.lowerBound) } ?? 0

        func find(_ end: String, from: Int) -> Int {
            let end = Array(end.utf8)
            var index = from
            while index + end.count <= bytes.count {
                if bytes[index] == end[0], bytes[index..<(index + end.count)].elementsEqual(end) {
                    return index
                }
                index += 1
            }
            return bytes.count
        }
        func starts(with prefix: String) -> Bool {
            bytes[at...].starts(with: prefix.utf8)
        }

        while at < bytes.count {
            guard bytes[at] == UInt8(ascii: "<") else {
                let end = find("<", from: at)
                folder.append(HTMLEntities.decode(String(decoding: bytes[at..<end], as: UTF8.self)))
                at = end
                continue
            }
            if starts(with: "<!--") {
                at = find("-->", from: at) + 3
                continue
            }
            if starts(with: "<![CDATA[") {
                let end = find("]]>", from: at)
                folder.append(String(decoding: bytes[min(at + 9, end)..<end], as: UTF8.self))
                at = end + 3
                continue
            }
            // To the end of the tag, past any ">" inside quotes.
            var end = at + 1
            var quote: UInt8?
            while end < bytes.count, quote != nil || bytes[end] != UInt8(ascii: ">") {
                if quote == bytes[end] {
                    quote = nil
                } else if quote == nil, bytes[end] == UInt8(ascii: "\"") || bytes[end] == UInt8(ascii: "'") {
                    quote = bytes[end]
                }
                end += 1
            }
            let tag = String(decoding: bytes[(at + 1)..<min(end, bytes.count)], as: UTF8.self)
            at = end + 1
            let isClosing = tag.hasPrefix("/")
            let name = tag.drop { $0 == "/" }
                .prefix { !$0.isWhitespace && $0 != "/" }
                .split(separator: ":").last.map { $0.lowercased() } ?? ""
            if name == "body", isClosing { break }
            if blockNames.contains(name) {
                folder.appendBreak()
            } else if name == "br" {
                folder.append(" ")
            } else if skippedNames.contains(name), !isClosing, !tag.hasSuffix("/") {
                at = find("</\(tag.prefix { !$0.isWhitespace })", from: at)
            }
        }
        return folder.text
    }

    /// Text in the form that is compared.
    private struct Folder {
        var text: [UInt16] = []
        private var known: [Unicode.Scalar: [UInt16]] = [:]

        mutating func appendBreak() {
            if text.last != 10 { text.append(10) }
        }

        mutating func append(_ string: String) {
            for scalar in string.unicodeScalars {
                if scalar.isASCII {
                    switch scalar.value {
                    case 9...13, 32: appendSpace()
                    case 65...90: text.append(UInt16(scalar.value + 32))
                    default: text.append(UInt16(scalar.value))
                    }
                    continue
                }
                let folded: [UInt16]
                if let found = known[scalar] {
                    folded = found
                } else {
                    folded = Self.fold(scalar)
                    known[scalar] = folded
                }
                for unit in folded {
                    if unit == 32 { appendSpace() } else { text.append(unit) }
                }
            }
        }

        private mutating func appendSpace() {
            if text.last != 32 { text.append(32) }
        }

        private static func fold(_ scalar: Unicode.Scalar) -> [UInt16] {
            var out = String.UnicodeScalarView()
            for part in String(scalar).decomposedStringWithCompatibilityMapping
                .lowercased().decomposedStringWithCompatibilityMapping.unicodeScalars {
                switch part.properties.generalCategory {
                case .nonspacingMark, .spacingMark, .enclosingMark: continue
                default: break
                }
                switch part {
                case "\u{AD}", "\u{200B}"..."\u{200D}", "\u{2060}", "\u{FEFF}": continue
                case "ς": out.append("σ")
                case "‘", "’", "‚", "‛", "′": out.append("'")
                case "“", "”", "„", "‟", "″": out.append("\"")
                case _ where part.properties.isWhitespace: out.append(" ")
                default: out.append(part)
                }
            }
            return Array(String(out).utf16)
        }
    }
}
