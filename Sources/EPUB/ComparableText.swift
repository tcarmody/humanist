import Foundation

/// Turns book text into word lists that can be compared fairly.
///
/// Differences that are typesetting choices rather than reading errors
/// are evened out: curly or straight quotes, dash styles, ligatures,
/// non-breaking spaces, soft hyphens. Case, accents, breathings,
/// spelling and punctuation are kept, because getting those wrong is a
/// real error.
public enum ComparableText {

    /// Words of every spine document, in reading order.
    public static func words(inEPUB url: URL) throws -> [String] {
        let book = try EPUBBook.open(epubURL: url)
        var out: [String] = []
        for id in book.spine {
            guard let resource = book.resourcesByID[id],
                  resource.isText, let xhtml = resource.text
            else { continue }
            out += words(in: plainText(fromXHTML: xhtml))
        }
        return out
    }

    /// Normalized, whitespace-separated words.
    public static func words(in text: String) -> [String] {
        var mapped = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            // Apostrophes and single quotes, including the Greek elision
            // marks. Must come before compatibility mapping, which would
            // split those into a space plus an accent.
            case 0x2018, 0x2019, 0x201A, 0x201B, 0x2032, 0x02BC, 0x02B9,
                 0x1FBD, 0x1FBF, 0x0060, 0x00B4:
                mapped.append("'")
            case 0x201C, 0x201D, 0x201E, 0x201F, 0x2033:
                mapped.append("\"")
            case 0x2010, 0x2011, 0x2012, 0x2013, 0x2212:
                mapped.append("-")
            // Publishers differ on spacing around em dashes.
            case 0x2014, 0x2015:
                mapped.append(contentsOf: " \u{2014} ".unicodeScalars)
            // Invisible characters, and arrows on footnote back-links.
            case 0x00AD, 0x200B...0x200F, 0x2060, 0xFEFF, 0xFE0E, 0xFE0F,
                 0x21A9:
                continue
            default:
                mapped.append(scalar)
            }
        }
        return String(mapped)
            .precomposedStringWithCompatibilityMapping
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }

    // MARK: - XHTML

    /// Elements that sit inside a word or line, so removing their tags
    /// must not add a space ("<em>word</em>," stays "word,"). `sup` is
    /// left out on purpose: note numbers should be words of their own.
    private static let inlineElements: Set<String> = [
        "a", "abbr", "b", "bdi", "bdo", "big", "cite", "code", "data",
        "del", "dfn", "em", "font", "i", "ins", "kbd", "mark", "q", "s",
        "samp", "small", "span", "strike", "strong", "sub", "time", "tt",
        "u", "var", "wbr",
        // MathML tokens
        "mi", "mn", "mo", "mrow", "mstyle", "msup", "msub",
    ]

    /// Elements whose contents a reader never sees as body text.
    private static let skippedElements: Set<String> = [
        "head", "script", "style", "nav", "svg", "annotation",
        "annotation-xml",
    ]

    /// Visible text of an XHTML document.
    public static func plainText(fromXHTML xhtml: String) -> String {
        let source = Array(xhtml.unicodeScalars)
        var out = String.UnicodeScalarView()
        var skipping: String?
        var skipDepth = 0
        var i = 0

        func find(_ text: String, from start: Int) -> Int? {
            let wanted = Array(text.unicodeScalars)
            var at = start
            while at + wanted.count <= source.count {
                if source[at] == wanted[0],
                   source[at..<(at + wanted.count)].elementsEqual(wanted) {
                    return at
                }
                at += 1
            }
            return nil
        }
        func starts(_ text: String) -> Bool {
            source[i...].starts(with: text.unicodeScalars)
        }

        while i < source.count {
            let scalar = source[i]
            if scalar == "<" {
                if starts("<!--") {
                    i = find("-->", from: i + 4).map { $0 + 3 } ?? source.count
                    continue
                }
                if starts("<![CDATA[") {
                    let end = find("]]>", from: i + 9) ?? source.count
                    if skipping == nil {
                        out.append(contentsOf: source[(i + 9)..<end])
                    }
                    i = min(source.count, end + 3)
                    continue
                }
                // A ">" may appear inside a quoted attribute value.
                var end = i + 1
                var quote: Unicode.Scalar?
                while end < source.count {
                    let c = source[end]
                    if let open = quote {
                        if c == open { quote = nil }
                    } else if c == "\"" || c == "'" {
                        quote = c
                    } else if c == ">" {
                        break
                    }
                    end += 1
                }
                let tag = source[(i + 1)..<min(end, source.count)]
                i = min(source.count, end + 1)

                let closing = tag.first == "/"
                let selfClosing = tag.last == "/"
                let qualified = tag.drop { $0 == "/" }
                    .prefix { !$0.properties.isWhitespace && $0 != "/" }
                var view = String.UnicodeScalarView()
                view.append(contentsOf: qualified)
                let name = String(view).lowercased()
                    .split(separator: ":").last.map(String.init) ?? ""

                if let skipped = skipping {
                    if name == skipped, !selfClosing {
                        skipDepth += closing ? -1 : 1
                        if skipDepth == 0 { skipping = nil }
                    }
                } else if skippedElements.contains(name) {
                    out.append(" ")
                    if !closing, !selfClosing {
                        skipping = name
                        skipDepth = 1
                    }
                } else if !inlineElements.contains(name) {
                    out.append(" ")
                }
                continue
            }
            if skipping != nil {
                i += 1
                continue
            }
            if scalar == "&",
               let end = source[i...].prefix(12).firstIndex(of: ";"),
               let decoded = entity(source[(i + 1)..<end]) {
                out.append(decoded)
                i = end + 1
                continue
            }
            out.append(scalar)
            i += 1
        }
        return String(out)
    }

    private static func entity(
        _ body: ArraySlice<Unicode.Scalar>
    ) -> Unicode.Scalar? {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: body)
        let name = String(view)
        if name.hasPrefix("#x") || name.hasPrefix("#X") {
            return UInt32(name.dropFirst(2), radix: 16)
                .flatMap(Unicode.Scalar.init)
        }
        if name.hasPrefix("#") {
            return UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init)
        }
        return namedEntities[name]
    }

    /// The five XML names plus the HTML ones older EPUBs use most.
    private static let namedEntities: [String: Unicode.Scalar] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'",
        "nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ",
        "shy": "\u{AD}", "mdash": "\u{2014}", "ndash": "\u{2013}",
        "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}",
        "rdquo": "\u{201D}", "hellip": "\u{2026}", "middot": "\u{B7}",
        "bull": "\u{2022}", "copy": "\u{A9}", "reg": "\u{AE}",
        "trade": "\u{2122}", "deg": "\u{B0}", "sect": "\u{A7}",
        "para": "\u{B6}", "laquo": "\u{AB}", "raquo": "\u{BB}",
        "times": "\u{D7}", "eacute": "\u{E9}", "egrave": "\u{E8}",
        "ecirc": "\u{EA}", "euml": "\u{EB}", "agrave": "\u{E0}",
        "aacute": "\u{E1}", "acirc": "\u{E2}", "auml": "\u{E4}",
        "ccedil": "\u{E7}", "iacute": "\u{ED}", "icirc": "\u{EE}",
        "iuml": "\u{EF}", "ntilde": "\u{F1}", "oacute": "\u{F3}",
        "ocirc": "\u{F4}", "ouml": "\u{F6}", "uacute": "\u{FA}",
        "ucirc": "\u{FB}", "ugrave": "\u{F9}", "uuml": "\u{FC}",
        "aelig": "\u{E6}", "oelig": "\u{153}", "szlig": "\u{DF}",
    ]
}
