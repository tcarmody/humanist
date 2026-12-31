import Document
import Foundation

/// Writes an EPUB from chapters that are XHTML already, such as those made
/// from a paper's web page. `EPUBBuilder` is for books read page by page.
public struct PaperEPUBWriter {

    public struct Chapter: Sendable {
        public var fileName: String
        public var title: String
        /// The headings within the chapter to list in the contents.
        public var sections: [(title: String, id: String)]
        /// The `<body>` element.
        public var body: String
        public var hasMath: Bool
        public var hasDrawing: Bool

        public init(
            fileName: String, title: String, sections: [(title: String, id: String)] = [],
            body: String, hasMath: Bool = false, hasDrawing: Bool = false
        ) {
            self.fileName = fileName
            self.title = title
            self.sections = sections
            self.body = body
            self.hasMath = hasMath
            self.hasDrawing = hasDrawing
        }
    }

    public struct Image: Sendable {
        /// What the chapters call it, as in `../images/<name>`.
        public var name: String
        public var data: Data

        public init(name: String, data: Data) {
            self.name = name
            self.data = data
        }

        /// Told from the first bytes, because names on the web can't be
        /// trusted. Nil when it isn't a picture an EPUB can hold.
        public var mediaType: String? {
            let start = [UInt8](data.prefix(12))
            if start.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
            if start.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
            if start.starts(with: Array("GIF8".utf8)) { return "image/gif" }
            if start.starts(with: Array("RIFF".utf8)), start.count == 12,
               Array(start[8...]) == Array("WEBP".utf8) { return "image/webp" }
            let text = String(decoding: data.prefix(2000), as: UTF8.self)
            return text.range(of: "<svg[\\s>]", options: .regularExpression) != nil
                ? "image/svg+xml" : nil
        }
    }

    public var title: String
    public var authors: [String]
    public var language: String
    /// "2026-12-30", or a year.
    public var published: String?
    public var publisher: String?
    public var source: URL?
    public var identifier: String

    public init(
        title: String, authors: [String], language: String = "en",
        published: String? = nil, publisher: String? = nil, source: URL? = nil,
        identifier: String = "urn:uuid:\(UUID().uuidString.lowercased())"
    ) {
        self.title = title
        self.authors = authors
        self.language = language
        self.published = published
        self.publisher = publisher
        self.source = source
        self.identifier = identifier
    }

    public func write(
        chapters: [Chapter], images: [Image], modified: Date = Date(), to url: URL
    ) throws {
        let book = Book(
            title: title, language: BCP47(language), identifier: identifier,
            year: published, publisher: publisher, sourceURL: source
        )
        let pictures = images.compactMap { image in
            image.mediaType.map { (image: image, type: $0) }
        }
        let items = chapters.enumerated().map { index, chapter in
            let properties = [
                chapter.hasMath ? "mathml" : nil, chapter.hasDrawing ? "svg" : nil,
            ].compactMap { $0 }
            return OPFWriter.Item(
                id: String(format: "chapter-%03d", index + 1),
                href: "text/\(chapter.fileName)", mediaType: "application/xhtml+xml",
                properties: properties.isEmpty ? nil : properties.joined(separator: " ")
            )
        }
        let opf = OPFWriter(
            book: book, chapterItems: items,
            navItem: .init(
                id: "nav", href: "nav.xhtml", mediaType: "application/xhtml+xml",
                properties: "nav"
            ),
            cssItem: .init(
                id: "css", href: "css/book.css", mediaType: "text/css", properties: nil
            ),
            imageItems: pictures.enumerated().map { index, picture in
                .init(
                    id: "image-\(index + 1)", href: "images/\(picture.image.name)",
                    mediaType: picture.type, properties: nil
                )
            },
            modificationDate: modified, creators: authors
        ).render()
        let nav = NavWriter(
            language: book.language, title: title,
            entries: chapters.map { chapter in
                .init(
                    title: chapter.title, href: "text/\(chapter.fileName)",
                    children: chapter.sections.map {
                        .init(title: $0.title, href: "text/\(chapter.fileName)#\($0.id)")
                    }
                )
            }
        ).render()

        var entries = [
            EPUBPackager.Entry(
                path: "mimetype", data: Data(EPUBStaticFiles.mimetype.utf8), compressed: false
            ),
            .init(
                path: "META-INF/container.xml", data: Data(EPUBStaticFiles.containerXML.utf8)
            ),
            .init(path: "OEBPS/content.opf", data: Data(opf.utf8)),
            .init(path: "OEBPS/nav.xhtml", data: Data(nav.utf8)),
            .init(
                path: "OEBPS/css/book.css",
                data: Data((EPUBStaticFiles.bookCSS + "\n" + Self.css).utf8)
            ),
        ]
        for chapter in chapters {
            entries.append(.init(
                path: "OEBPS/text/\(chapter.fileName)", data: Data(page(for: chapter).utf8)
            ))
        }
        for (image, _) in pictures {
            entries.append(.init(path: "OEBPS/images/\(image.name)", data: image.data))
        }
        try EPUBPackager().write(entries, to: url)
    }

    private func page(for chapter: Chapter) -> String {
        let language = XMLEscape.attribute(language)
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(language)" lang="\(language)">
        <head>
        <meta charset="utf-8"/>
        <title>\(XMLEscape.text(chapter.title))</title>
        <link rel="stylesheet" type="text/css" href="../css/book.css"/>
        </head>
        \(chapter.body)
        </html>
        """
    }

    /// On top of the stylesheet for books. Colors are left to the reader's
    /// theme.
    private static let css = """
        .author { margin: 0; text-indent: 0; }
        .author-note { margin: 0 0 0.5em 0; text-indent: 0; font-size: 0.85em; }
        .abstract { margin: 1.5em 0; }
        .abstract h2 { font-size: 1.1em; }
        .source { margin-top: 2em; text-indent: 0; font-size: 0.85em; }
        .middle { text-align: center; text-indent: 0; }
        p.flush { text-indent: 0; }
        .small-capitals { font-variant: small-caps; }
        .medium { font-weight: normal; }
        .upright { font-style: normal; font-variant: normal; }
        .missing { font-style: italic; }
        .theorem { margin: 1em 0; }
        .theorem p:first-of-type, li p, td p, figcaption p, aside p { text-indent: 0; }
        figcaption { font-style: normal; text-align: left; }
        .wide { overflow-x: auto; margin: 1em 0; }
        .wide::-webkit-scrollbar { height: 8px; }
        .wide::-webkit-scrollbar-thumb { background: rgba(127, 127, 127, 0.5); border-radius: 4px; }
        .wide table { margin: 0 auto; }
        table.tabular { font-size: 0.85em; line-height: 1.35; }
        table.tabular th, table.tabular td { border: none; background: none; padding: 0.2em 0.5em; }
        table.tabular .above { border-top: 1px solid; }
        table.tabular .below { border-bottom: 1px solid; }
        table .right { text-align: right; }
        table .center { text-align: center; }
        table.equation { width: 100%; }
        table.equation td { border: none; padding: 0.1em 0.15em; vertical-align: middle; }
        table.equation td.pad { width: 50%; padding: 0; }
        table.equation td.number { text-align: right; white-space: nowrap; padding-left: 1em; }
        table.equation math[display="block"] { margin: 0; }
        .panels { display: flex; flex-wrap: wrap; justify-content: center; align-items: flex-end; gap: 0.6em; }
        .panel { flex: 0 1 auto; max-width: 100%; }
        .panel-2 { max-width: 48%; }
        .panel-3 { max-width: 31%; }
        .panel-4 { max-width: 23%; }
        .panel figure { margin: 0; }
        img, svg { max-width: 100%; }
        img { height: auto; }
        svg, figure img { background: #fff; }
        svg { color: #000; }
        ul.tagged, ol.tagged { list-style: none; padding-left: 1.5em; }
        .references p.reference { text-indent: -1.6em; padding-left: 1.6em; font-size: 0.9em; }
        .fn-marker { font-weight: bold; }
        """
}
