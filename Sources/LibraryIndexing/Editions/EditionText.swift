import Foundation

/// A book as a row of paragraphs, to show and match beside another edition.
public struct EditionText: Sendable {

    public struct Paragraph: Sendable {
        public let chapter: Int
        /// Within the chapter, as `ParagraphExtractor` counts.
        public let index: Int
        public let text: String
        /// The text with its italics and the like, and nothing else of the
        /// book's own page.
        public let html: String
        /// 1 to 6 for a heading.
        public let heading: Int?
    }

    /// A line of the contents.
    public struct Heading: Sendable {
        public let paragraph: Int
        public internal(set) var title: String
        public let level: Int
    }

    public let book: CitableBook
    public let paragraphs: [Paragraph]

    /// Opens the EPUB, so call it off the main thread.
    public init(epubURL: URL) throws {
        book = try CitableBook(epubURL: epubURL)
        var all: [Paragraph] = []
        for (chapter, xhtml) in book.chapters.enumerated() {
            guard let xhtml else { continue }
            let texts = ParagraphExtractor.searchablePassages(in: xhtml).map(\.text)
            for (index, (text, source)) in zip(texts, ParagraphExtractor.sources(in: xhtml)).enumerated() {
                all.append(Paragraph(
                    chapter: chapter, index: index, text: text,
                    html: Self.plainHTML(source), heading: Self.heading(source)
                ))
            }
        }
        paragraphs = all
    }

    /// Where these paragraphs are: their printed pages, or else the heading
    /// they are under.
    public func place(of range: Range<Int>) -> CitationPlace? {
        guard let first = paragraphs[range].first, let last = paragraphs[range].last else { return nil }
        if let place = book.place(
            from: (first.chapter, first.index), to: (last.chapter, last.index)
        ) { return place }
        let heading = paragraphs[...range.lowerBound].last { $0.heading != nil }
        return .other(heading.map { "\u{201C}\($0.text)\u{201D}" } ?? "ch. \(first.chapter + 1)")
    }

    /// The headings, or for a book without them the beginning of each file.
    public var contents: [Heading] {
        var out: [Heading] = []
        for (at, paragraph) in paragraphs.enumerated() {
            guard let level = paragraph.heading, level <= 3 else { continue }
            if let last = out.last, at == last.paragraph + 1, paragraphs[last.paragraph].heading == level {
                // "Chapter One" and its title below it.
                out[out.count - 1].title += " \(paragraph.text)"
            } else {
                out.append(Heading(paragraph: at, title: paragraph.text, level: level))
            }
        }
        if out.count > 1 { return out }
        out = []
        for (at, paragraph) in paragraphs.enumerated()
        where at == 0 || paragraphs[at - 1].chapter != paragraph.chapter {
            out.append(Heading(paragraph: at, title: String(paragraph.text.prefix(60)), level: 1))
        }
        return out
    }

    private static func heading(_ source: String) -> Int? {
        source.prefixMatch(of: #/<[hH]([1-6])\b/#).flatMap { Int($0.1) }
    }

    private static let kept: Set<String> = ["i", "em", "b", "strong", "cite", "sup", "sub", "small"]
    private static let breaking: Set<String> = ["p", "div", "li", "tr", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6"]

    /// Keeps the letters and a few inline elements without attributes, so a
    /// book can't bring scripts, pictures or styles into the page.
    static func plainHTML(_ source: String) -> String {
        var out = "", open: [String] = []
        var rest = source[...]
        var endsInBreak = true
        func addBreak() {
            if !endsInBreak { out += "<br>" }
            endsInBreak = true
        }
        while let start = rest.firstIndex(of: "<") {
            add(rest[..<start])
            guard let end = rest[start...].firstIndex(of: ">") else {
                rest = ""
                break
            }
            var tag = rest[rest.index(after: start)..<end]
            rest = rest[rest.index(after: end)...]
            let closes = tag.first == "/"
            if closes { tag = tag.dropFirst() }
            let name = tag.prefix { $0.isLetter || $0.isNumber }.lowercased()
            if name == "br" {
                out += "<br>"
                endsInBreak = true
            } else if breaking.contains(name) {
                addBreak()
            } else if kept.contains(name), tag.last != "/" {
                if !closes {
                    open.append(name)
                    out += "<\(name)>"
                } else if open.contains(name) {
                    // A piece of a page can end with elements still open.
                    while let last = open.popLast() {
                        out += "</\(last)>"
                        if last == name { break }
                    }
                }
            }
        }
        add(rest)
        for name in open.reversed() { out += "</\(name)>" }
        while out.hasSuffix("<br>") { out.removeLast(4) }
        return out

        func add(_ text: Substring) {
            guard !text.isEmpty else { return }
            out += text.replacing(">", with: "&gt;")
            if text.contains(where: { !$0.isWhitespace }) { endsInBreak = false }
        }
    }
}
