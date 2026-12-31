import Foundation
import XCTest
@testable import Writing

final class WordTests: XCTestCase {

    private let draft: [DraftBlock] = [
        .init(.heading(1), "What Is Reading?"),
        .init(.paragraph, [
            DraftSpan("He read "), DraftSpan("The Wall Street Journal", .italic),
            DraftSpan(" out loud."),
            .note([[DraftSpan("Tim, "), DraftSpan("Memory", .italic), DraftSpan(", 12.")], [DraftSpan("And later.")]]),
            DraftSpan(" Twice."),
        ]),
        .init(.quotation, "Don’t think, but look & <see>."),
        .init(.listItem(isNumbered: true, level: 0), "One"),
        .init(.listItem(isNumbered: true, level: 1), "Below one"),
        .init(.listItem(isNumbered: false, level: 0), "A point"),
        .init(.paragraph, [
            DraftSpan("Line one\nline two"), DraftSpan("2", .superscript),
            DraftSpan("a site", link: "https://example.org/?a=1&b=2"),
            DraftSpan("AD", [.smallCaps, .bold]),
        ]),
    ]

    func test_throughWordAndBack() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).docx")
        defer { try? FileManager.default.removeItem(at: file) }
        try WordWriter.write([], title: "Old", author: nil, to: file)
        try WordWriter.write(draft, title: "A Book", author: "A Writer", to: file)
        let read = try WordReader.read(file)
        XCTAssertEqual(read.title, "A Book")
        XCTAssertEqual(read.author, "A Writer")
        // The author's line is a paragraph in the file.
        XCTAssertEqual(read.blocks.first?.text, "A Writer")
        XCTAssertEqual(Array(read.blocks.dropFirst()), draft)
        XCTAssertEqual(read.leftOut, .init())
    }

    func test_theWriterMakesGoodXML() throws {
        for (path, text) in WordWriter.parts(draft, title: "A & B", author: "“C”") {
            XCTAssertNoThrow(try XMLDocument(data: Data(text.utf8)), path)
        }
    }

    func test_throughAPageAndBack() throws {
        let page = DraftXHTML.page(draft, title: "A & B")
        XCTAssertEqual(try DraftXHTML.blocks(in: DraftXHTML.document(Data(page.utf8))), draft)
        XCTAssertThrowsError(try DraftXHTML.blocks(in: DraftXHTML.document(Data("half <".utf8))))
    }

    private func read(_ body: String, _ parts: [String: String] = [:]) throws -> WordReader.Draft {
        func root(_ name: String, _ content: String) -> Data {
            Data("<w:\(name) xmlns:w=\"w\" xmlns:r=\"r\" xmlns:mc=\"mc\">\(content)</w:\(name)>".utf8)
        }
        return try WordReader.read { path in
            if path == "word/document.xml" { return root("document", "<w:body>\(body)</w:body>") }
            return parts[path].map { root("part", $0) }
        }
    }

    func test_aGoogleDocsFile() throws {
        let draft = try read("""
            <w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:rPr><w:b w:val="1"/></w:rPr><w:t>Hard Cases</w:t></w:r></w:p>
            <w:p><w:pPr><w:ind w:left="720" w:firstLine="0"/></w:pPr><w:r><w:t>Set in.</w:t></w:r></w:p>
            <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="3"/></w:numPr><w:ind w:left="720" w:hanging="360"/></w:pPr><w:r><w:t>Item</w:t></w:r></w:p>
            <w:p><w:pPr><w:ind w:firstLine="720"/></w:pPr><w:r><w:rPr><w:i w:val="0"/></w:rPr><w:t xml:space="preserve">Plain </w:t></w:r><w:r><w:rPr><w:rStyle w:val="Em"/></w:rPr><w:t>stressed</w:t></w:r></w:p>
            """, [
                "word/styles.xml": """
                    <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/></w:style>
                    <w:style w:type="character" w:styleId="Em"><w:name w:val="Emphasis"/><w:rPr><w:i/></w:rPr></w:style>
                    """,
                "word/numbering.xml": """
                    <w:abstractNum w:abstractNumId="7"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/></w:lvl></w:abstractNum>
                    <w:num w:numId="3"><w:abstractNumId w:val="7"/></w:num>
                    """,
            ])
        XCTAssertEqual(draft.blocks, [
            .init(.heading(2), "Hard Cases"), .init(.quotation, "Set in."),
            .init(.listItem(isNumbered: false, level: 0), "Item"),
            .init(.paragraph, [DraftSpan("Plain "), DraftSpan("stressed", .italic)]),
        ])
    }

    func test_trackedChangesTablesAndPictures() throws {
        let draft = try read("""
            <w:p><w:r><w:t xml:space="preserve">Kept </w:t></w:r><w:ins w:id="1"><w:r><w:t>added</w:t></w:r></w:ins>\
            <w:del w:id="2"><w:r><w:delText>gone</w:delText></w:r></w:del></w:p>
            <w:tbl><w:tr><w:tc><w:p><w:r><w:t>Cell</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
            <w:p><w:r><w:drawing/></w:r></w:p>
            """)
        XCTAssertEqual(draft.blocks.map(\.text), ["Kept added", "Cell"])
        XCTAssertEqual(draft.leftOut, .init(pictures: 1, tables: 1, trackedChanges: 2))
    }

    func test_notAWordFile() throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).docx")
        try Data("text".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try WordReader.read(file))
    }

    func test_words() {
        XCTAssertEqual(DraftWords.count(in: "Don’t think — but look.\nTwice, in 1953."), 7)
        XCTAssertEqual(draft.noteCount, 1)
    }
}
