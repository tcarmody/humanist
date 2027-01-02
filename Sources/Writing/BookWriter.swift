import Foundation
import ZIPFoundation

/// Writes an EPUB with a title page, contents, a file for each chapter and
/// notes that lead back to the text.
public enum BookWriter {

    /// - Parameter cover: A JPEG.
    public static func write(_ manuscript: Manuscript, cover: Data? = nil, to url: URL) throws {
        var parts = files(manuscript, hasCover: cover != nil).map { ($0.path, Data($0.text.utf8)) }
        if let cover { parts.append(("EPUB/cover.jpg", cover)) }
        try Package.write(parts, to: url)
    }

    private struct Page {
        let name: String
        let title: String
        /// What the file holds, in the words EPUB has for it.
        let type: String
        let body: String
        /// Lines of the contents. The first is the page itself.
        var entries: [Entry] = []
    }

    private struct Entry {
        /// 1 is the highest.
        let level: Int
        let text: String
        let link: String
    }

    static func files(
        _ manuscript: Manuscript, hasCover: Bool = false, at date: Date = Date()
    ) -> [(path: String, text: String)] {
        var pages: [Page] = []
        if manuscript.hasTitlePage {
            pages.append(Page(
                name: "title", title: manuscript.title, type: "titlepage", body: title(manuscript)
            ))
        }
        func add(_ piece: Manuscript.Piece, _ number: Int) {
            pages.append(page(piece, named: "text-\(number)", in: manuscript))
        }
        let opening = manuscript.opening, rest = manuscript.rest
        for index in opening.indices { add(opening[index], index + 1) }
        let beforeContents = pages.count
        for index in rest.indices { add(rest[index], index + 1) }
        if !manuscript.bibliography.isEmpty {
            var writer = Inline()
            let entries = manuscript.bibliography.map { "<p>\(writer.html($0))</p>" }.joined(separator: "\n")
            pages.append(Page(
                name: "bibliography", title: "Bibliography", type: "bibliography",
                body: "<h1>Bibliography</h1>\n\(entries)",
                entries: [Entry(level: 1, text: "Bibliography", link: "bibliography.xhtml")]
            ))
        }

        // The contents are a page to read only in a book with a list of them.
        var order = pages.map(\.name)
        if manuscript.hasContents { order.insert("contents", at: beforeContents) }
        return [
            ("mimetype", "application/epub+zip"),
            ("META-INF/container.xml", container),
            ("EPUB/book.opf", package(
                manuscript, pages.map(\.name), order: order, hasCover: hasCover, at: date
            )),
            ("EPUB/contents.xhtml", contents(pages, manuscript)),
            ("EPUB/book.css", style),
        ] + (hasCover ? [("EPUB/cover.xhtml", coverPage(manuscript))] : []) + pages.map {
            ("EPUB/\($0.name).xhtml", html(title: $0.title, type: $0.type, body: $0.body))
        }
    }

    // MARK: - Pages

    /// The picture as large as the screen, whatever its shape.
    private static func coverPage(_ manuscript: Manuscript) -> String {
        let name = DraftXHTML.escaped(manuscript.title.isEmpty ? "Untitled" : manuscript.title)
        return html(
            title: manuscript.title, type: "cover", body: "<img src=\"cover.jpg\" alt=\"Cover: \(name)\"/>"
        )
    }

    private static func title(_ manuscript: Manuscript) -> String {
        "<h1>\(DraftXHTML.escaped(manuscript.title))</h1>"
            + (manuscript.author.isEmpty
                ? "" : "\n<p class=\"author\">\(DraftXHTML.escaped(manuscript.author))</p>")
    }

    private static func page(
        _ piece: Manuscript.Piece, named name: String, in manuscript: Manuscript
    ) -> Page {
        var body = "", entries: [Entry] = []
        let isWhole = piece.place == nil && piece.title == nil
        // A chapter's own title is always the highest heading of its file.
        // The sections of an essay go below the essay's.
        let shift = isWhole ? 1 : 1 - piece.level
        var title = manuscript.title
        if isWhole {
            body = self.title(manuscript)
            entries = [Entry(level: 1, text: title, link: "\(name).xhtml")]
        } else if let own = piece.title {
            title = own
            let number = piece.label.map { "<span class=\"number\">\($0)</span> " } ?? ""
            body = "<h1>\(number)\(DraftXHTML.escaped(own))</h1>"
            entries = [Entry(
                level: piece.level,
                text: [piece.label, own].compactMap(\.self).joined(separator: ". "),
                link: "\(name).xhtml"
            )]
        }
        var writer = Inline(), sections = 0, lines: [String] = []
        var index = 0
        while index < piece.blocks.count {
            let block = piece.blocks[index]
            switch block.kind {
            case .paragraph:
                lines.append("<p>\(writer.html(block.spans))</p>")
            case .heading(let level):
                let tag = "h\(min(max(level + shift, 1), 6))"
                sections += 1
                lines.append("<\(tag) id=\"s\(sections)\">\(writer.html(block.spans))</\(tag)>")
                let isShown = isWhole ? level <= 2 : level == piece.level + 1
                if isShown, !block.text.isEmpty {
                    entries.append(Entry(
                        level: level + (isWhole ? 1 : 0),
                        text: block.text, link: "\(name).xhtml#s\(sections)"
                    ))
                }
            case .quotation, .listItem:
                // Everything of the same kind goes in one element.
                var end = index + 1
                while end < piece.blocks.count, isTogether(block, piece.blocks[end]) { end += 1 }
                let group = piece.blocks[index..<end]
                if block.kind == .quotation {
                    let paragraphs = group.map { "<p>\(writer.html($0.spans))</p>" }
                    lines.append("<blockquote>\(paragraphs.joined(separator: "\n"))</blockquote>")
                } else {
                    lines.append(list(group, &writer))
                }
                index = end
                continue
            }
            index += 1
        }
        body += (body.isEmpty ? "" : "\n") + lines.joined(separator: "\n") + writer.notesHTML
        return Page(name: name, title: title, type: type(of: piece), body: body, entries: entries)
    }

    private static func isTogether(_ a: DraftBlock, _ b: DraftBlock) -> Bool {
        switch (a.kind, b.kind) {
        case (.quotation, .quotation), (.listItem, .listItem): true
        default: false
        }
    }

    /// Lists inside lists, and not only set in, so that the numbers are
    /// right.
    private static func list(_ items: ArraySlice<DraftBlock>, _ writer: inout Inline) -> String {
        var out = "", open: [String] = []
        for item in items {
            guard case .listItem(let isNumbered, let level) = item.kind else { continue }
            let tag = isNumbered ? "ol" : "ul"
            // A level can't be skipped.
            let depth = min(level, open.count) + 1
            while open.count > depth { out += "</li></\(open.removeLast())>" }
            if open.count == depth {
                out += "</li>"
                if open[depth - 1] != tag {
                    out += "</\(open[depth - 1])><\(tag)>"
                    open[depth - 1] = tag
                }
            } else {
                out += "<\(tag)>"
                open.append(tag)
            }
            out += "<li>\(writer.html(item.spans))"
        }
        while let last = open.popLast() { out += "</li></\(last)>" }
        return out
    }

    private static func type(of piece: Manuscript.Piece) -> String {
        let word = (piece.title ?? "").lowercased().prefix { $0.isLetter }
        switch piece.place?.role {
        case .part: return "part"
        case .chapter: return "chapter"
        case .unnumbered:
            let known = [
                "introduction", "preface", "foreword", "prologue", "epilogue", "conclusion",
                "afterword", "appendix", "glossary",
            ]
            if known.contains(String(word)) { return String(word) }
            return word.hasPrefix("acknowl") ? "acknowledgments" : "chapter"
        case .page: return "dedication"
        case nil: return "chapter"
        }
    }

    // MARK: - Words

    private struct Inline {
        private var notes: [[[DraftSpan]]] = []
        private var isInNote = false

        mutating func html(_ spans: [DraftSpan]) -> String {
            var out = ""
            for span in spans {
                if let note = span.note {
                    guard !isInNote else { continue }
                    notes.append(note)
                    let number = notes.count
                    out += """
                        <a epub:type="noteref" role="doc-noteref" id="ref\(number)" \
                        href="#fn\(number)">\(number)</a>
                        """
                    continue
                }
                // Callers put the words of citations in place first.
                var text = DraftXHTML.look(span.citation.map { DraftSpan($0.text) } ?? span)
                if let link = span.link, DraftSpan.isWebAddress(link) {
                    text = "<a href=\"\(DraftXHTML.escaped(link))\">\(text)</a>"
                }
                out += text
            }
            return out
        }

        /// The notes, for the end of the page. Apps that can show them where
        /// they are read, and not here.
        var notesHTML: String {
            guard !notes.isEmpty else { return "" }
            var writer = Inline()
            writer.isInNote = true
            var out = ""
            for (index, note) in notes.enumerated() {
                let number = index + 1
                let paragraphs = (note.isEmpty ? [[]] : note).enumerated().map { line, spans in
                    let back = line > 0 ? "" : """
                        <a role="doc-backlink" class="back" href="#ref\(number)">\(number).</a>\u{20}
                        """
                    return "<p>\(back)\(writer.html(spans))</p>"
                }.joined()
                out += """

                    <aside epub:type="footnote" role="doc-footnote" id="fn\(number)">\(paragraphs)</aside>
                    """
            }
            return "\n<hr class=\"notes\"/>" + out
        }
    }

    // MARK: - The book's own files

    private static func html(title: String, type: String, body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" \
        lang="en" xml:lang="en">
        <head>
        <meta charset="UTF-8"/>
        <title>\(DraftXHTML.escaped(title.isEmpty ? "Untitled" : title))</title>
        <link rel="stylesheet" type="text/css" href="book.css"/>
        </head>
        <body>
        <section epub:type="\(type)" class="\(type)">
        \(body)
        </section>
        </body>
        </html>

        """
    }

    private static func contents(_ pages: [Page], _ manuscript: Manuscript) -> String {
        var out = "", open = 0
        for entry in pages.flatMap(\.entries) {
            let level = min(entry.level, open + 1)
            while open > level { out += "</li></ol>"; open -= 1 }
            if open == level { out += "</li>\n" } else { out += "<ol>"; open += 1 }
            let text = entry.text.isEmpty ? "Untitled" : entry.text
            out += "<li><a href=\"\(entry.link)\">\(DraftXHTML.escaped(text))</a>"
        }
        while open > 0 { out += "</li></ol>"; open -= 1 }
        if out.isEmpty, let first = pages.first {
            // The format doesn't allow an empty list.
            out = "<ol><li><a href=\"\(first.name).xhtml\">\(DraftXHTML.escaped(first.title))</a></li></ol>"
        }
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" \
            lang="en" xml:lang="en">
            <head>
            <meta charset="UTF-8"/>
            <title>Contents</title>
            <link rel="stylesheet" type="text/css" href="book.css"/>
            </head>
            <body>
            <nav epub:type="toc" role="doc-toc" id="toc">
            <h1>Contents</h1>
            \(out)
            </nav>
            </body>
            </html>

            """
    }

    private static func package(
        _ manuscript: Manuscript, _ pages: [String], order: [String],
        hasCover: Bool, at date: Date
    ) -> String {
        let modified = date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .omitted))
        let front = hasCover ? ["cover"] : []
        let items = (front + pages).map {
            "<item id=\"\($0)\" href=\"\($0).xhtml\" media-type=\"application/xhtml+xml\"/>"
        }.joined(separator: "\n")
        let spine = (front + order).map { "<itemref idref=\"\($0)\"/>" }.joined(separator: "\n")
        let title = manuscript.title.isEmpty ? "Untitled" : manuscript.title
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id" xml:lang="en">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:identifier id="id">urn:uuid:\(manuscript.id.uuidString.lowercased())</dc:identifier>
            <dc:title>\(DraftXHTML.escaped(title))</dc:title>
            <dc:language>en</dc:language>
            \(manuscript.author.isEmpty ? "" : "<dc:creator>\(DraftXHTML.escaped(manuscript.author))</dc:creator>\n")\
            <meta property="dcterms:modified">\(modified)</meta>\
            \(hasCover ? "\n<meta name=\"cover\" content=\"cover-image\"/>" : "")
            </metadata>
            <manifest>
            <item id="contents" href="contents.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="css" href="book.css" media-type="text/css"/>\
            \(hasCover ? coverItem : "")
            \(items)
            </manifest>
            <spine>
            \(spine)
            </spine>
            </package>

            """
    }

    private static let coverItem = """

        <item id="cover-image" href="cover.jpg" media-type="image/jpeg" properties="cover-image"/>
        """

    private static let container = """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
        <rootfiles>
        <rootfile full-path="EPUB/book.opf" media-type="application/oebps-package+xml"/>
        </rootfiles>
        </container>

        """

    private static let style = """
        body { margin: 0 5%; line-height: 1.5; }
        p { margin: 0; text-indent: 1.5em; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.6em 0 0.6em; break-after: avoid; }
        h1 { margin: 2.5em 0 1.5em; }
        h1 .number { display: block; font-size: 0.6em; font-weight: normal; margin-bottom: 0.5em; }
        h1 + p, h2 + p, h3 + p, h4 + p, h5 + p, h6 + p { text-indent: 0; }
        blockquote { margin: 1em 2em; }
        blockquote p:first-child { text-indent: 0; }
        ol, ul { margin: 1em 0; }
        a[role~="doc-noteref"] { font-size: 0.75em; vertical-align: super; line-height: 0; text-decoration: none; }
        hr.notes { width: 25%; margin: 2em 0 1em; border: 0; border-top: 1px solid; opacity: 0.5; }
        aside { font-size: 0.85em; margin: 0 0 0.5em; }
        aside p { text-indent: 0; }
        a.back { text-decoration: none; }
        .small-caps { font-variant: small-caps; }
        .cover { margin: 0 -5%; text-align: center; }
        .cover img { max-width: 100%; max-height: 98vh; }
        .titlepage, .part { text-align: center; margin-top: 25%; }
        .author { text-indent: 0; margin-top: 1.5em; text-align: center; }
        .dedication { margin: 30% 10% 0; text-align: center; font-style: italic; }
        .dedication p { text-indent: 0; margin: 0.5em 0; }
        .part p { text-align: left; }
        .bibliography p { text-indent: -2em; margin: 0 0 0.6em 2em; }
        nav ol { list-style: none; padding-left: 0; }
        nav ol ol { padding-left: 1.5em; margin: 0.2em 0; }
        nav li { margin: 0.3em 0; }
        nav a { text-decoration: none; }

        """
}

/// A file made of other files, as Word's and EPUB's are.
enum Package {
    static func write(_ parts: [(path: String, text: String)], to url: URL) throws {
        try write(parts.map { ($0.path, Data($0.text.utf8)) }, to: url)
    }

    static func write(_ parts: [(path: String, data: Data)], to url: URL) throws {
        // Beside the old file until it is complete.
        let new = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).\(url.pathExtension)")
        defer { try? FileManager.default.removeItem(at: new) }
        do {
            let archive = try Archive(url: new, accessMode: .create)
            for (path, data) in parts {
                // An EPUB says what it is in plain bytes at the start.
                try archive.addEntry(
                    with: path, type: .file, uncompressedSize: Int64(data.count),
                    compressionMethod: path == "mimetype" ? .none : .deflate
                ) { position, size in
                    let start = data.startIndex + Int(position)
                    return data.subdata(in: start..<min(start + size, data.endIndex))
                }
            }
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: new)
        } else {
            try FileManager.default.moveItem(at: new, to: url)
        }
    }
}
