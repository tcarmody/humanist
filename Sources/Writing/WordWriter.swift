import Foundation

/// Writes a Word file with real heading styles and footnotes, for Word,
/// Google Docs, Scrivener and Ulysses.
public enum WordWriter {

    /// `bibliography` has one reference to a paragraph, and follows the text.
    public static func write(
        _ blocks: [DraftBlock], title: String?, author: String?,
        bibliography: [[DraftSpan]] = [], to url: URL
    ) throws {
        try Package.write(
            parts(blocks, title: title, author: author, bibliography: bibliography), to: url
        )
    }

    /// A book gets a title page, a list of its contents, each chapter on a
    /// new page with a number that Word counts itself, and page numbers.
    public static func write(_ manuscript: Manuscript, to url: URL) throws {
        try Package.write(parts(manuscript), to: url)
    }

    static func parts(
        _ blocks: [DraftBlock], title: String?, author: String?, bibliography: [[DraftSpan]] = []
    ) -> [(path: String, text: String)] {
        parts(Manuscript(
            id: UUID(), title: title ?? "", author: author ?? "", hasTitlePage: false,
            hasContents: false, isBook: false,
            pieces: [.init(place: nil, title: nil, level: 0, blocks: blocks)],
            bibliography: bibliography
        ))
    }

    static func parts(_ manuscript: Manuscript) -> [(path: String, text: String)] {
        var body = Body()
        let isWhole = manuscript.hasTitlePage || manuscript.pieces.contains {
            $0.place == nil && $0.title == nil
        }
        // A part begins with its own heading.
        if isWhole {
            if !manuscript.title.isEmpty { body.add("Title", [DraftSpan(manuscript.title)]) }
            if !manuscript.author.isEmpty { body.add("Subtitle", [DraftSpan(manuscript.author)]) }
        }
        if manuscript.hasTitlePage { body.endSection(isTitlePage: true) }
        func add(_ piece: Manuscript.Piece) {
            if let title = piece.title { body.addTitle(title, of: piece) }
            let isPage = piece.place?.role == .page
            for block in piece.blocks {
                body.add(isPage && block.kind == .paragraph ? "PageOfItsOwn" : nil, block)
            }
            if manuscript.isBook { body.endSection() }
        }
        manuscript.opening.forEach(add)
        if manuscript.hasContents {
            body.addContents(
                of: manuscript.rest, hasBibliography: !manuscript.bibliography.isEmpty
            )
            body.endSection()
        }
        manuscript.rest.forEach(add)
        if !manuscript.bibliography.isEmpty {
            body.addHeading("Bibliography")
            for entry in manuscript.bibliography { body.add("Bibliography", entry) }
            if manuscript.isBook { body.endSection() }
        }
        return [
            ("[Content_Types].xml", contentTypes),
            ("_rels/.rels", packageLinks),
            ("docProps/core.xml", properties(title: manuscript.title, author: manuscript.author)),
            ("word/document.xml", document(body)),
            ("word/footnotes.xml", footnotes(body.notes)),
            ("word/footer1.xml", footer),
            ("word/styles.xml", styles),
            ("word/numbering.xml", numbering(body.counted)),
            ("word/settings.xml", settings(updatesFields: manuscript.hasContents)),
            ("word/_rels/document.xml.rels", links(body.links, withParts: true)),
            ("word/_rels/footnotes.xml.rels", links(body.noteLinks, withParts: false)),
        ]
    }

    // MARK: - Text

    private struct Body {
        /// Paragraphs, and lists of contents. The properties are apart,
        /// because the last paragraph of a section has the section's too.
        /// The contents, which are an element of their own, have none.
        private var paragraphs: [(properties: String?, content: String)] = []
        /// How the last section ended. The document's own end has it, if
        /// nothing follows.
        private var end: Section?

        private enum Section { case titlePage, chapter }
        var notes: [String] = []
        var links: [String] = []
        var noteLinks: [String] = []
        /// Everything Word counts, with its kind and first number: each
        /// numbered list, and runs of parts or chapters. A title that says
        /// its number itself isn't in a run, and the next one starts a new one.
        private(set) var counted: [(kind: Counted, start: Int)] = []
        private var currentList = 1
        private var lastNumbers: [BookRole: (list: Int, number: Int)] = [:]
        private var bookmarks = 0
        private var isInNumberedList = false
        private var isInNote = false

        var text: String {
            paragraphs.map { paragraph in
                paragraph.properties.map { Self.element($0, paragraph.content) } ?? paragraph.content
            }.joined() + properties(of: end)
        }

        private static func element(_ properties: String, _ content: String) -> String {
            "<w:p>\(properties.isEmpty ? "" : "<w:pPr>\(properties)</w:pPr>")\(content)</w:p>\n"
        }

        private func properties(of section: Section?) -> String {
            """
            <w:sectPr><w:footerReference w:type="default" r:id="footer1"/>\
            \(section == nil ? "" : Self.newPage)\
            <w:pgSz w:w="12240" w:h="15840"/>\
            <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" \
            w:header="720" w:footer="720" w:gutter="0"/>\
            \(section == .titlePage ? "<w:titlePg/>" : "")</w:sectPr>
            """
        }

        private static let newPage = """
            <w:footnotePr><w:numRestart w:val="eachSect"/></w:footnotePr><w:type w:val="nextPage"/>
            """

        /// What follows starts on a new page, and its notes at 1.
        mutating func endSection(isTitlePage: Bool = false) {
            closeSection()
            end = isTitlePage ? .titlePage : .chapter
        }

        /// Only once something follows is a section not the last one.
        private mutating func closeSection() {
            guard let end else { return }
            self.end = nil
            if paragraphs.last?.properties == nil { paragraphs.append(("", "")) }
            let properties = properties(of: end)
            paragraphs[paragraphs.count - 1].properties? += properties
        }

        mutating func add(_ style: String, _ spans: [DraftSpan]) {
            append(paragraph(style, spans))
        }

        /// Returns the number that paragraphs name it by. Points have 1.
        private mutating func count(_ kind: Counted, from start: Int) -> Int {
            counted.append((kind, start))
            return counted.count + 1
        }

        private mutating func append(_ paragraph: (properties: String, content: String)) {
            closeSection()
            paragraphs.append(paragraph)
        }

        // MARK: Titles and contents

        mutating func addTitle(_ title: String, of piece: Manuscript.Piece) {
            var number = ""
            if piece.label != nil, let place = piece.place, let value = place.number {
                let last = lastNumbers[place.role].flatMap { $0.number == value - 1 ? $0.list : nil }
                let list = last ?? count(place.role == .part ? .part : .chapter, from: value)
                lastNumbers[place.role] = (list, value)
                number = """
                    <w:numPr><w:ilvl w:val="0"/>\
                    <w:numId w:val="\(list)"/></w:numPr>
                    """
            }
            addHeading(title, level: piece.level, extra: number)
        }

        mutating func addHeading(_ title: String, level: Int = 1, extra: String = "") {
            var heading = paragraph(Self.style(ofHeading: level), [DraftSpan(title)], extra: extra)
            if level <= 2 { heading.content = bookmarked(heading.content) }
            append(heading)
        }

        private static func style(ofHeading level: Int) -> String { "Heading\(min(max(level, 1), 6))" }

        private mutating func bookmarked(_ content: String) -> String {
            bookmarks += 1
            return """
                <w:bookmarkStart w:id="\(bookmarks)" w:name="_Toc\(bookmarks)"/>\(content)\
                <w:bookmarkEnd w:id="\(bookmarks)"/>
                """
        }

        /// Filled in, for apps that don't make the list themselves. Only
        /// Word knows the page numbers, and adds them when it updates it.
        mutating func addContents(of pieces: ArraySlice<Manuscript.Piece>, hasBibliography: Bool) {
            var entries: [(level: Int, text: String)] = []
            for piece in pieces {
                if let title = piece.title {
                    entries.append((piece.level, [piece.label, title].compactMap(\.self).joined(separator: ". ")))
                }
                entries += piece.blocks.compactMap { block in
                    block.headingLevel.map { ($0, block.text) }
                }
            }
            if hasBibliography { entries.append((1, "Bibliography")) }
            entries.removeAll { $0.level > 2 }
            func field(_ kind: String) -> String { "<w:r><w:fldChar w:fldCharType=\"\(kind)\"/></w:r>" }
            func code(_ text: String) -> String {
                "<w:r><w:instrText xml:space=\"preserve\"> \(text) </w:instrText></w:r>"
            }
            var lines = Self.element("<w:pStyle w:val=\"TOCHeading\"/>", "<w:r><w:t>Contents</w:t></w:r>")
            let start = field("begin") + code(#"TOC \o "1-2" \h \z \u"#) + field("separate")
            for (index, entry) in entries.enumerated() {
                // The bookmarks of the titles that follow.
                let name = "_Toc\(bookmarks + index + 1)"
                lines += Self.element("<w:pStyle w:val=\"TOC\(entry.level)\"/>", """
                    \(index == 0 ? start : "")<w:hyperlink w:anchor="\(name)" w:history="1">\
                    <w:r><w:t xml:space="preserve">\(DraftXHTML.escaped(entry.text))</w:t></w:r>\
                    <w:r><w:tab/></w:r>\(field("begin"))\(code("PAGEREF \(name) \\h"))\
                    \(field("separate"))\(field("end"))</w:hyperlink>\
                    \(index == entries.count - 1 ? field("end") : "")
                    """)
            }
            closeSection()
            paragraphs.append((nil, """
                <w:sdt><w:sdtPr><w:docPartObj><w:docPartGallery w:val="Table of Contents"/>\
                <w:docPartUnique/></w:docPartObj></w:sdtPr><w:sdtContent>
                \(lines)</w:sdtContent></w:sdt>

                """))
        }

        // MARK: Text

        /// `style` is for paragraphs without one of their own.
        mutating func add(_ style: String? = nil, _ block: DraftBlock) {
            if case .listItem(true, _) = block.kind {
                if !isInNumberedList { currentList = count(.list, from: 1) }
                isInNumberedList = true
            } else if case .listItem(false, 1...) = block.kind {
                // Points below a number are inside its list.
            } else {
                isInNumberedList = false
            }
            var added = switch block.kind {
            case .paragraph: paragraph(style, block.spans)
            case .heading(let level): paragraph(Self.style(ofHeading: level), block.spans)
            case .quotation: paragraph("Quote", block.spans)
            case .listItem(let isNumbered, let level):
                paragraph("ListParagraph", block.spans, extra: """
                    <w:numPr><w:ilvl w:val="\(min(level, 8))"/>\
                    <w:numId w:val="\(isNumbered ? currentList : 1)"/></w:numPr>
                    """)
            }
            if let level = block.headingLevel, level <= 2 { added.content = bookmarked(added.content) }
            append(added)
        }

        private mutating func paragraph(
            _ style: String?, _ spans: [DraftSpan], extra: String = "", start: String = ""
        ) -> (properties: String, content: String) {
            let style = style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? ""
            return (style + extra, start + runs(spans))
        }

        private mutating func runs(_ spans: [DraftSpan]) -> String {
            var out = ""
            for span in spans {
                // Callers put the words of citations in place first.
                if let citation = span.citation {
                    out += run(DraftSpan(citation.text))
                    continue
                }
                if let note = span.note {
                    guard !isInNote else { continue }
                    out += reference(to: note)
                    continue
                }
                let run = run(span)
                guard let link = span.link, DraftSpan.isWebAddress(link) else {
                    out += run
                    continue
                }
                let id: Int
                if isInNote {
                    noteLinks.append(link)
                    id = noteLinks.count
                } else {
                    links.append(link)
                    id = links.count
                }
                out += "<w:hyperlink r:id=\"link\(id)\">\(run)</w:hyperlink>"
            }
            return out
        }

        private func run(_ span: DraftSpan) -> String {
            var look = ""
            // In the order the format asks for.
            for (part, element) in [
                (DraftSpan.Look.bold, "<w:b/>"), (.italic, "<w:i/>"),
                (.smallCaps, "<w:smallCaps/>"), (.struckOut, "<w:strike/>"),
                (.underlined, "<w:u w:val=\"single\"/>"),
                (.superscript, "<w:vertAlign w:val=\"superscript\"/>"),
                (.subscript, "<w:vertAlign w:val=\"subscript\"/>"),
            ] where span.look.contains(part) { look += element }
            if span.link != nil { look = "<w:rStyle w:val=\"Hyperlink\"/>" + look }
            let text = span.text.components(separatedBy: "\n").map {
                "<w:t xml:space=\"preserve\">\(DraftXHTML.escaped($0))</w:t>"
            }.joined(separator: "<w:br/>")
            return "<w:r>\(look.isEmpty ? "" : "<w:rPr>\(look)</w:rPr>")\(text)</w:r>"
        }

        private mutating func reference(to note: [[DraftSpan]]) -> String {
            isInNote = true
            var paragraphs = ""
            for (index, spans) in note.enumerated() {
                let number = index > 0 ? "" : """
                    <w:r><w:rPr><w:rStyle w:val="FootnoteReference"/></w:rPr>\
                    <w:footnoteRef/></w:r><w:r><w:t xml:space="preserve"> </w:t></w:r>
                    """
                let paragraph = paragraph("FootnoteText", spans, start: number)
                paragraphs += Self.element(paragraph.properties, paragraph.content)
            }
            isInNote = false
            notes.append(paragraphs)
            return """
                <w:r><w:rPr><w:rStyle w:val="FootnoteReference"/></w:rPr>\
                <w:footnoteReference w:id="\(notes.count)"/></w:r>
                """
        }
    }

    // MARK: - Parts

    private static let header = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n"
    private static let names = """
        xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        """
    private static let relations =
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private static func document(_ body: Body) -> String {
        header + """
            <w:document \(names)><w:body>
            \(body.text)
            </w:body></w:document>
            """
    }

    private static func footnotes(_ notes: [String]) -> String {
        let texts = notes.enumerated().map {
            "<w:footnote w:id=\"\($0.offset + 1)\">\($0.element)</w:footnote>\n"
        }.joined()
        return header + """
            <w:footnotes \(names)>
            <w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>
            <w:footnote w:type="continuationSeparator" w:id="0"><w:p><w:r>\
            <w:continuationSeparator/></w:r></w:p></w:footnote>
            \(texts)</w:footnotes>
            """
    }

    /// The page number, below the text in the middle.
    private static let footer = header + """
        <w:ftr \(names)><w:p><w:pPr><w:pStyle w:val="Footer"/></w:pPr>\
        <w:r><w:fldChar w:fldCharType="begin"/></w:r>\
        <w:r><w:instrText xml:space="preserve"> PAGE </w:instrText></w:r>\
        <w:r><w:fldChar w:fldCharType="separate"/></w:r><w:r><w:t>1</w:t></w:r>\
        <w:r><w:fldChar w:fldCharType="end"/></w:r></w:p></w:ftr>
        """

    private static func settings(updatesFields: Bool) -> String { header + """
        <w:settings \(names)>\(updatesFields ? "<w:updateFields w:val=\"true\"/>" : "")<w:footnotePr><w:footnote w:id="-1"/><w:footnote w:id="0"/>\
        </w:footnotePr><w:compat><w:compatSetting w:name="compatibilityMode" \
        w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat></w:settings>
        """
    }

    private static let contentTypes: String = {
        let word = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        let parts = [
            ("document", "document.main"), ("styles", "styles"), ("numbering", "numbering"),
            ("settings", "settings"), ("footnotes", "footnotes"),
            ("footer1", "footer"),
        ].map {
            "<Override PartName=\"/word/\($0.0).xml\" ContentType=\"\(word).\($0.1)+xml\"/>"
        }.joined(separator: "\n")
        return header + """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Default Extension="xml" ContentType="application/xml"/>
            \(parts)
            <Override PartName="/docProps/core.xml" \
            ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
            </Types>
            """
    }()

    private static let packageLinks = header + """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="\(relations)/officeDocument" Target="word/document.xml"/>
        <Relationship Id="rId2" Target="docProps/core.xml" \
        Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties"/>
        </Relationships>
        """

    private static func links(_ links: [String], withParts: Bool) -> String {
        let parts = withParts ? ["styles", "numbering", "settings", "footnotes"].map {
            "<Relationship Id=\"\($0)\" Type=\"\(relations)/\($0)\" Target=\"\($0).xml\"/>\n"
        } + ["<Relationship Id=\"footer1\" Type=\"\(relations)/footer\" Target=\"footer1.xml\"/>\n"] : []
        let targets = links.enumerated().map {
            "<Relationship Id=\"link\($0.offset + 1)\" Type=\"\(relations)/hyperlink\" "
                + "Target=\"\(DraftXHTML.escaped($0.element))\" TargetMode=\"External\"/>\n"
        }
        return header + """
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            \((parts + targets).joined())</Relationships>
            """
    }

    private static func properties(title: String?, author: String?) -> String {
        header + """
            <cp:coreProperties \
            xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" \
            xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>\(DraftXHTML.escaped(title ?? ""))</dc:title>
            <dc:creator>\(DraftXHTML.escaped(author ?? ""))</dc:creator>
            </cp:coreProperties>
            """
    }

    /// The value is the number of its definition.
    private enum Counted: Int { case list = 1, part, chapter }

    private static func numbering(_ counted: [(kind: Counted, start: Int)]) -> String {
        func levels(_ format: String, _ text: (Int) -> String) -> String {
            (0..<9).map { level in
                """
                <w:lvl w:ilvl="\(level)"><w:start w:val="1"/><w:numFmt w:val="\(format)"/>\
                <w:lvlText w:val="\(text(level))"/><w:lvlJc w:val="left"/><w:pPr>\
                <w:ind w:left="\(720 * (level + 1))" w:hanging="360"/></w:pPr></w:lvl>
                """
            }.joined()
        }
        let lists = counted.enumerated().map { index, list in
            """
            <w:num w:numId="\(index + 2)"><w:abstractNumId w:val="\(list.kind.rawValue)"/>\
            <w:lvlOverride w:ilvl="0"><w:startOverride w:val="\(list.start)"/></w:lvlOverride></w:num>

            """
        }.joined()
        // Parts and chapters are counted by Word, so that they stay right
        // when something is moved there.
        func title(_ word: String, _ format: String) -> String {
            """
            <w:lvl w:ilvl="0"><w:start w:val="1"/>\
            <w:numFmt w:val="\(format)"/><w:suff w:val="space"/><w:lvlText w:val="\(word) %1."/>\
            <w:lvlJc w:val="left"/><w:pPr><w:ind w:left="0" w:firstLine="0"/></w:pPr></w:lvl>
            """
        }
        return header + """
            <w:numbering \(names)>
            <w:abstractNum w:abstractNumId="0"><w:multiLevelType w:val="hybridMultilevel"/>\
            \(levels("bullet") { _ in "•" })</w:abstractNum>
            <w:abstractNum w:abstractNumId="1"><w:multiLevelType w:val="hybridMultilevel"/>\
            \(levels("decimal") { "%\($0 + 1)." })</w:abstractNum>
            <w:abstractNum w:abstractNumId="2"><w:multiLevelType w:val="singleLevel"/>\
            \(title("Part", "upperRoman"))</w:abstractNum>
            <w:abstractNum w:abstractNumId="3"><w:multiLevelType w:val="singleLevel"/>\
            \(title("Chapter", "decimal"))</w:abstractNum>
            <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
            \(lists)</w:numbering>
            """
    }

    /// Twelve-point Times with double spacing, as manuscripts are sent.
    private static let styles: String = {
        func paragraph(
            _ id: String, _ name: String, _ look: String, text: String = "",
            basedOn: String? = "Normal", next: String? = nil
        ) -> String {
            """
            <w:style w:type="paragraph" w:styleId="\(id)"\(id == "Normal" ? " w:default=\"1\"" : "")>\
            <w:name w:val="\(name)"/>\
            \(basedOn.map { "<w:basedOn w:val=\"\($0)\"/>" } ?? "")\
            \(next.map { "<w:next w:val=\"\($0)\"/>" } ?? "")<w:qFormat/>\
            <w:pPr>\(look)</w:pPr><w:rPr>\(text)</w:rPr></w:style>

            """
        }
        let single = #"w:line="240" w:lineRule="auto""#
        let headings = (1...6).map { level in
            paragraph(
                "Heading\(level)", "heading \(level)",
                "<w:keepNext/><w:spacing w:before=\"\(level == 1 ? 480 : 240)\" w:after=\"120\" "
                    + "\(single)/><w:ind w:firstLine=\"0\"/><w:outlineLvl w:val=\"\(level - 1)\"/>",
                text: (level == 3 ? "<w:i/>" : "<w:b/>")
                    + "<w:sz w:val=\"\(level == 1 ? 32 : level == 2 ? 28 : 24)\"/>",
                next: "Normal"
            )
        }.joined()
        func contents(_ level: Int) -> String {
            paragraph(
                "TOC\(level)", "toc \(level)",
                "<w:tabs><w:tab w:val=\"right\" w:leader=\"dot\" w:pos=\"9350\"/></w:tabs>"
                    + "<w:spacing w:after=\"100\" \(single)/>"
                    + "<w:ind w:left=\"\((level - 1) * 360)\" w:right=\"720\" w:firstLine=\"0\"/>",
                next: "Normal"
            )
        }
        return header + """
            <w:styles \(names)>
            <w:docDefaults><w:rPrDefault><w:rPr>\
            <w:rFonts w:ascii="Times New Roman" w:hAnsi="Times New Roman" \
            w:eastAsia="Times New Roman" w:cs="Times New Roman"/>\
            <w:sz w:val="24"/><w:szCs w:val="24"/><w:lang w:val="en-US"/>\
            </w:rPr></w:rPrDefault></w:docDefaults>
            \(paragraph(
                "Normal", "Normal",
                "<w:spacing w:line=\"480\" w:lineRule=\"auto\"/><w:ind w:firstLine=\"720\"/>",
                basedOn: nil
            ))\
            \(paragraph(
                "Title", "Title",
                "<w:spacing w:before=\"2400\" w:after=\"240\" \(single)/>"
                    + "<w:ind w:firstLine=\"0\"/><w:jc w:val=\"center\"/>",
                text: "<w:b/><w:sz w:val=\"40\"/>", next: "Subtitle"
            ))\
            \(paragraph(
                "Subtitle", "Subtitle",
                "<w:spacing w:after=\"480\" \(single)/><w:ind w:firstLine=\"0\"/>"
                    + "<w:jc w:val=\"center\"/>",
                next: "Normal"
            ))\
            \(headings)\
            \(paragraph(
                "Quote", "Quote",
                "<w:spacing w:before=\"120\" w:after=\"240\" \(single)/>"
                    + "<w:ind w:left=\"720\" w:right=\"720\" w:firstLine=\"0\"/>",
                next: "Normal"
            ))\
            \(paragraph(
                "Bibliography", "Bibliography",
                "<w:spacing w:after=\"240\" \(single)/><w:ind w:left=\"720\" w:hanging=\"720\"/>"
            ))\
            \(paragraph("ListParagraph", "List Paragraph", "<w:ind w:left=\"720\" w:firstLine=\"0\"/>"))\
            \(paragraph(
                "FootnoteText", "footnote text",
                "<w:spacing \(single)/><w:ind w:firstLine=\"0\"/>", text: "<w:sz w:val=\"20\"/>"
            ))\
            \(paragraph(
                "PageOfItsOwn", "Dedication",
                "<w:spacing w:before=\"240\" w:after=\"240\" \(single)/>"
                    + "<w:ind w:firstLine=\"0\"/><w:jc w:val=\"center\"/>"
            ))\
            \(paragraph(
                "TOCHeading", "TOC Heading",
                "<w:spacing w:before=\"480\" w:after=\"240\" \(single)/><w:ind w:firstLine=\"0\"/>",
                text: "<w:b/><w:sz w:val=\"32\"/>", next: "Normal"
            ))\
            \(contents(1))\(contents(2))\
            \(paragraph(
                "Footer", "footer",
                "<w:spacing \(single)/><w:ind w:firstLine=\"0\"/><w:jc w:val=\"center\"/>"
            ))\
            <w:style w:type="character" w:styleId="FootnoteReference">\
            <w:name w:val="footnote reference"/><w:rPr><w:vertAlign w:val="superscript"/></w:rPr>\
            </w:style>
            <w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/>\
            <w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr></w:style>
            </w:styles>
            """
    }()
}
