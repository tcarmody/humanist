import Foundation
import ZIPFoundation

/// Writes a Word file with real heading styles and footnotes, for Word,
/// Google Docs, Scrivener and Ulysses.
public enum WordWriter {

    /// `bibliography` has one reference to a paragraph, and follows the text.
    public static func write(
        _ blocks: [DraftBlock], title: String?, author: String?,
        bibliography: [[DraftSpan]] = [], to url: URL
    ) throws {
        let parts = parts(blocks, title: title, author: author, bibliography: bibliography)
        // Beside the old file until it is complete.
        let new = url.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).docx")
        defer { try? FileManager.default.removeItem(at: new) }
        do {
            let archive = try Archive(url: new, accessMode: .create)
            for (path, text) in parts {
                let data = Data(text.utf8)
                try archive.addEntry(
                    with: path, type: .file, uncompressedSize: Int64(data.count),
                    compressionMethod: .deflate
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

    static func parts(
        _ blocks: [DraftBlock], title: String?, author: String?, bibliography: [[DraftSpan]] = []
    ) -> [(path: String, text: String)] {
        var body = Body()
        if let title, !title.isEmpty {
            body.text += body.paragraph("Title", [DraftSpan(title)])
        }
        if let author, !author.isEmpty {
            body.text += body.paragraph("Subtitle", [DraftSpan(author)])
        }
        for block in blocks { body.add(block) }
        if !bibliography.isEmpty {
            body.add(DraftBlock(.heading(1), "Bibliography"))
            for entry in bibliography { body.text += body.paragraph("Bibliography", entry) }
        }
        return [
            ("[Content_Types].xml", contentTypes),
            ("_rels/.rels", packageLinks),
            ("docProps/core.xml", properties(title: title, author: author)),
            ("word/document.xml", document(body.text)),
            ("word/footnotes.xml", footnotes(body.notes)),
            ("word/styles.xml", styles),
            ("word/numbering.xml", numbering(lists: body.numberedLists)),
            ("word/settings.xml", settings),
            ("word/_rels/document.xml.rels", links(body.links, withParts: true)),
            ("word/_rels/footnotes.xml.rels", links(body.noteLinks, withParts: false)),
        ]
    }

    // MARK: - Text

    private struct Body {
        var text = ""
        var notes: [String] = []
        var links: [String] = []
        var noteLinks: [String] = []
        /// Every numbered list starts at 1, so each needs an entry.
        var numberedLists = 0
        private var isInNumberedList = false
        private var isInNote = false

        mutating func add(_ block: DraftBlock) {
            if case .listItem(true, _) = block.kind {
                if !isInNumberedList { numberedLists += 1 }
                isInNumberedList = true
            } else {
                isInNumberedList = false
            }
            let added = switch block.kind {
            case .paragraph: paragraph(nil, block.spans)
            case .heading(let level): paragraph("Heading\(min(max(level, 1), 6))", block.spans)
            case .quotation: paragraph("Quote", block.spans)
            case .listItem(let isNumbered, let level):
                paragraph("ListParagraph", block.spans, extra: """
                    <w:numPr><w:ilvl w:val="\(min(level, 8))"/>\
                    <w:numId w:val="\(isNumbered ? numberedLists + 1 : 1)"/></w:numPr>
                    """)
            }
            text += added
        }

        mutating func paragraph(
            _ style: String?, _ spans: [DraftSpan], extra: String = "", start: String = ""
        ) -> String {
            let style = style.map { "<w:pStyle w:val=\"\($0)\"/>" } ?? ""
            let properties = style.isEmpty && extra.isEmpty ? "" : "<w:pPr>\(style)\(extra)</w:pPr>"
            return "<w:p>\(properties)\(start)\(runs(spans))</w:p>\n"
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
                guard let link = span.link, !link.hasPrefix("#") else {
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
                paragraphs += paragraph("FootnoteText", spans, start: number)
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

    private static func document(_ body: String) -> String {
        header + """
            <w:document \(names)><w:body>
            \(body)<w:sectPr><w:pgSz w:w="12240" w:h="15840"/>\
            <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" \
            w:header="720" w:footer="720" w:gutter="0"/></w:sectPr>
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

    private static let settings = header + """
        <w:settings \(names)><w:footnotePr><w:footnote w:id="-1"/><w:footnote w:id="0"/>\
        </w:footnotePr><w:compat><w:compatSetting w:name="compatibilityMode" \
        w:uri="http://schemas.microsoft.com/office/word" w:val="15"/></w:compat></w:settings>
        """

    private static let contentTypes: String = {
        let word = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        let parts = [
            ("document", "document.main"), ("styles", "styles"), ("numbering", "numbering"),
            ("settings", "settings"), ("footnotes", "footnotes"),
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
        } : []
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

    private static func numbering(lists: Int) -> String {
        func levels(_ format: String, _ text: (Int) -> String) -> String {
            (0..<9).map { level in
                """
                <w:lvl w:ilvl="\(level)"><w:start w:val="1"/><w:numFmt w:val="\(format)"/>\
                <w:lvlText w:val="\(text(level))"/><w:lvlJc w:val="left"/><w:pPr>\
                <w:ind w:left="\(720 * (level + 1))" w:hanging="360"/></w:pPr></w:lvl>
                """
            }.joined()
        }
        let numbered = (0..<lists).map {
            "<w:num w:numId=\"\($0 + 2)\"><w:abstractNumId w:val=\"1\"/>"
                + "<w:lvlOverride w:ilvl=\"0\"><w:startOverride w:val=\"1\"/></w:lvlOverride></w:num>\n"
        }.joined()
        return header + """
            <w:numbering \(names)>
            <w:abstractNum w:abstractNumId="0"><w:multiLevelType w:val="hybridMultilevel"/>\
            \(levels("bullet") { _ in "•" })</w:abstractNum>
            <w:abstractNum w:abstractNumId="1"><w:multiLevelType w:val="hybridMultilevel"/>\
            \(levels("decimal") { "%\($0 + 1)." })</w:abstractNum>
            <w:num w:numId="1"><w:abstractNumId w:val="0"/></w:num>
            \(numbered)</w:numbering>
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
            <w:style w:type="character" w:styleId="FootnoteReference">\
            <w:name w:val="footnote reference"/><w:rPr><w:vertAlign w:val="superscript"/></w:rPr>\
            </w:style>
            <w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/>\
            <w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr></w:style>
            </w:styles>
            """
    }()
}
