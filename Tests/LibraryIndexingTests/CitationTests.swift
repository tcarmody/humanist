import XCTest
import ZIPFoundation
@testable import LibraryIndexing

final class CitationTests: XCTestCase {
    private let foucault = BookReference(
        title: "Discipline and Punish",
        authors: [.init("Michel Foucault")], translators: [.init("Alan Sheridan")],
        publisher: "Vintage", year: "1995", isbn: "9780679752554"
    )

    func test_styles() {
        XCTAssertEqual(
            CitationStyle.chicago.cite(foucault, at: .pages("200")).markdown,
            "Michel Foucault, *Discipline and Punish*, trans. Alan Sheridan (Vintage, 1995), 200."
        )
        XCTAssertEqual(
            CitationStyle.mla.cite(foucault, at: .pages("200–201")).markdown,
            "Foucault, Michel. *Discipline and Punish*. Translated by Alan Sheridan, Vintage, "
                + "1995, pp. 200–201."
        )
        XCTAssertEqual(
            CitationStyle.apa.cite(foucault, at: .pages("200")).markdown,
            "Foucault, M. (1995). *Discipline and Punish* (A. Sheridan, Trans.; p. 200). Vintage."
        )
        XCTAssertEqual(
            CitationStyle.chicago.cite(foucault, at: .other("“Panopticism”")).plain,
            "Michel Foucault, Discipline and Punish, trans. Alan Sheridan (Vintage, 1995), "
                + "“Panopticism”."
        )
        let bare = BookReference(title: "Beowulf")
        XCTAssertEqual(CitationStyle.mla.cite(bare).markdown, "*Beowulf*.")
        XCTAssertEqual(CitationStyle.apa.cite(bare).markdown, "*Beowulf*. (n.d.).")
    }

    func test_names() {
        func inverted(_ name: String, _ filed: String? = nil) -> String {
            BookReference.Name(name, sortedAs: filed).inverted
        }
        XCTAssertEqual(inverted("Simone de Beauvoir"), "de Beauvoir, Simone")
        XCTAssertEqual(inverted("Foucault, Michel"), "Foucault, Michel")
        XCTAssertEqual(inverted("Martin Luther King Jr."), "King Jr., Martin Luther")
        XCTAssertEqual(inverted("Gabriel García Márquez", "García Márquez, Gabriel"),
                       "García Márquez, Gabriel")
        XCTAssertEqual(inverted("Hannah Arendt", "Unknown, Author"), "Arendt, Hannah")
        XCTAssertEqual(inverted("Plato"), "Plato")
        XCTAssertEqual(BookReference.Name("Foucault, Michel").full, "Michel Foucault")
        XCTAssertEqual(
            BookReference.Name.list("Gilles Deleuze & Félix Guattari").map(\.family),
            ["Deleuze", "Guattari"]
        )
    }

    func test_fieldsWithSeveralNamesOrNotes() {
        for (field, expected) in [
            ("Gilles Deleuze, Felix Guattari", ["Deleuze, Gilles", "Guattari, Felix"]),
            ("van den Broek, Antonie Gerard", ["van den Broek, Antonie Gerard"]),
            ("García Márquez, Gabriel", ["García Márquez, Gabriel"]),
            ("Michael F. Suarez, S. J.", ["Suarez, Michael F."]),
            ("Andrew Newberg, M. D.", ["Newberg, Andrew"]),
            ("Martin Luther King, Jr.", ["King Jr., Martin Luther"]),
            ("King, Martin Luther, Jr.", ["King Jr., Martin Luther"]),
            ("Hofstadter, Douglas R., 1945-", ["Hofstadter, Douglas R."]),
            ("Jung, C. G. (Carl Gustav), 1875-1961.", ["Jung, C. G. (Carl Gustav)"]),
            ("Max Weber (1864-1920)", ["Weber, Max"]),
            ("Liu, Cixin, author", ["Liu, Cixin"]),
            ("Edited by Andrew J. Mitchell", ["Mitchell, Andrew J."]),
            ("Derrida, Jacques.,Slote, Sam.,Mitchell, Andrew J.",
             ["Derrida, Jacques", "Slote, Sam", "Mitchell, Andrew J."]),
            ("Ignatius Of Loyola", ["Ignatius of Loyola"]),
            ("MICHEL FOUCAULT", ["Foucault, Michel"]),
            ("SIMONE DE BEAUVOIR", ["de Beauvoir, Simone"]),
            ("J. R. R. TOLKIEN", ["Tolkien, J. R. R."]),
            ("Smith, M. D.", ["Smith, M. D."]), ("Hirsch, Ed", ["Hirsch, Ed"]),
            ("Andrew Hurley (trans.)", ["Hurley, Andrew"]),
            ("De Bie, Erik Scott", ["De Bie, Erik Scott"]), ("Tolkien, J.R.", ["Tolkien, J.R."]),
            ("Saint Irenaeus, Bishop Of Lyon", ["Irenaeus, Saint"]),
            ("Ursula K. Le Guin", ["Le Guin, Ursula K."]),
            ("Guin, Ursula K. Le", ["Le Guin, Ursula K."]),
            ("Kolk, Bessel A. van Der", ["van Der Kolk, Bessel A."]),
            ("Beethoven, Ludwig van", ["Beethoven, Ludwig van"]),
            ("Van Morrison", ["Morrison, Van"]),
            ("Nice, Translated by Richard", ["Nice, Richard"]),
            ("J EAN R ABE", ["Rabe, Jean"]), ("Paul A. Offit M.D.", ["Offit, Paul A."]),
            ("by and about Aaron Swartz", ["Swartz, Aaron"]),
            ("Ernst Bloch et al", ["Bloch, Ernst"]), ("TSR, Inc.", ["TSR Inc"]),
            ("Original Thinkers Institute", ["Original Thinkers Institute"]),
            ("Saint Ignatius (of Loyola)", ["Saint Ignatius (of Loyola)"]),
            ("Editor", []), ("Unknown", []), ("Anonymous", []),
        ] {
            XCTAssertEqual(BookReference.Name.list(field).map(\.inverted), expected, field)
        }
    }

    func test_peopleListedTwice() throws {
        func reference(_ people: String) throws -> BookReference {
            try XCTUnwrap(BookReference(opf: Data("""
                <package xmlns:dc="d" xmlns:opf="o"><metadata>
                <dc:title>On Revolution (Penguin Classics)</dc:title>\(people)
                <dc:publisher>calibre</dc:publisher></metadata></package>
                """.utf8)))
        }
        let goethe = try reference("""
            <dc:creator>Johann Wolfgang von Goethe</dc:creator><dc:creator>Matthew Bell</dc:creator>
            <dc:creator>Matthew Bell</dc:creator><dc:contributor opf:role="edt">Matthew Bell</dc:contributor>
            """)
        XCTAssertEqual(goethe.authors.map(\.family), ["von Goethe"])
        XCTAssertEqual(goethe.editors.map(\.family), ["Bell"])
        XCTAssertEqual(goethe.title, "On Revolution")
        XCTAssertNil(goethe.publisher)
        let edited = try reference("<dc:creator>Edited by Fabienne Brion</dc:creator>")
        XCTAssertEqual(edited.editors.map(\.family), ["Brion"])
        XCTAssertEqual(edited.authors, [])
        XCTAssertEqual(goethe.corrected(title: "", author: "Unknown").authors, goethe.authors)
        let bourdieu = try reference(
            "<dc:creator>Pierre Bourdieu, Translated by Richard Nice</dc:creator>"
        )
        XCTAssertEqual(bourdieu.authors.map(\.full), ["Pierre Bourdieu"])
        XCTAssertEqual(bourdieu.translators.map(\.full), ["Richard Nice"])
        let lectures = try reference("""
            <dc:creator>Foucault, Michel; Brion, edited by Fabienne; Sawyer, translated by Stephen W.</dc:creator>
            """)
        XCTAssertEqual(lectures.authors.map(\.full), ["Michel Foucault"])
        XCTAssertEqual(lectures.editors.map(\.full), ["Fabienne Brion"])
        XCTAssertEqual(lectures.translators.map(\.full), ["Stephen W. Sawyer"])
        // The library has the translator as the author.
        let letters = try reference("""
            <dc:creator>Timothy Sean Quinn</dc:creator><dc:creator>Ernst Jünger</dc:creator>
            <dc:contributor opf:role="trl">Timothy Sean Quinn</dc:contributor>
            """)
        XCTAssertEqual(
            letters.corrected(title: "", author: "Timothy Sean Quinn").authors.map(\.family), ["Jünger"]
        )
        for (name, sorted, family) in [
            ("Andrew J. Mitchell", "Mitchell, Edited by Andrew J.", "Mitchell"),
            ("W. E. B. Du Bois", "Bois, W. E. B. Du", "Du Bois"), ("TSR Inc", "Inc, TSR", "TSR Inc"),
        ] {
            XCTAssertEqual(BookReference.Name(name, sortedAs: sorted).family, family)
        }
        XCTAssertEqual(BookReference.withoutSeries("Ethics (2nd edition)"), "Ethics (2nd edition)")
    }

    func test_packageFile() throws {
        let opf = """
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"
             xmlns:opf="http://www.idpf.org/2007/opf">
            <dc:title>Discipline and Punish</dc:title>
            <dc:creator id="a">Michel Foucault</dc:creator>
            <meta refines="#a" property="role">aut</meta>
            <meta refines="#a" property="file-as">Foucault, Michel</meta>
            <dc:contributor opf:role="trl">Alan Sheridan</dc:contributor>
            <dc:contributor opf:role="bkp">calibre</dc:contributor>
            <dc:date opf:event="modification">2020-01-02</dc:date>
            <dc:date opf:event="publication">1995-04-25T00:00:00+00:00</dc:date>
            <dc:publisher>Vintage</dc:publisher>
            <dc:identifier id="id">urn:isbn:978-0-679-75255-4</dc:identifier>
            </metadata></package>
            """
        var expected = foucault
        expected.authors = [.init("Michel Foucault", sortedAs: "Foucault, Michel")]
        XCTAssertEqual(BookReference(opf: Data(opf.utf8)), expected)
        // Written by tools that don't know the date.
        let undated = opf.replacingOccurrences(of: "1995-04-25", with: "0101-01-01")
        XCTAssertNil(try XCTUnwrap(BookReference(opf: Data(undated.utf8))).year)
        let stamped = opf.replacingOccurrences(
            of: "1995-04-25T00:00:00+00:00", with: "2024-08-28T16:52:46.206020+00:00"
        )
        XCTAssertNil(try XCTUnwrap(BookReference(opf: Data(stamped.utf8))).year)
        // The library's names win, but not over a fuller list.
        XCTAssertEqual(
            expected.corrected(title: "Surveiller", author: "Michel Foucault").translators,
            expected.translators
        )
        XCTAssertEqual(
            expected.corrected(title: "", author: "Hannah Arendt").authors.map(\.full),
            ["Hannah Arendt"]
        )
    }

    func test_referenceFiles() {
        var second = foucault
        second.title = "Discipline & Punish"
        let bib = ReferenceFile.bibTeX.text(for: [foucault, second])
        XCTAssertTrue(bib.hasPrefix("@book{foucault1995discipline,\n"), bib)
        XCTAssertTrue(bib.contains("@book{foucault1995discipline-2,"))
        XCTAssertTrue(bib.contains("  author = {Foucault, Michel},"))
        XCTAssertTrue(bib.contains("title = {Discipline \\& Punish}"))
        XCTAssertEqual(ReferenceFile.ris.text(for: [foucault]).components(separatedBy: "\r\n"), [
            "TY  - BOOK", "AU  - Foucault, Michel", "A4  - Sheridan, Alan",
            "TI  - Discipline and Punish", "PB  - Vintage", "PY  - 1995",
            "SN  - 9780679752554", "ER  - ", "",
        ])
    }

    // MARK: - Pages

    private func pages(_ xhtml: String, lists: [String: String] = [:]) -> PrintedPages {
        PrintedPages(chapters: [("t/a.xhtml", xhtml)], lists: lists)
    }

    private func label(_ pages: PrintedPages, at text: String, in xhtml: String) -> String? {
        pages.page(chapter: 0, at: (xhtml as NSString).range(of: text).location)?.label
    }

    func test_markedPages() {
        let xhtml = """
            <html><body><h1>One</h1><p>before
            <span epub:type="pagebreak" id="x1" title="12"/>twelfth
            <span role="doc-pagebreak" aria-label=" Page 13. "></span>thirteenth
            <a epub:type="pagebreak">14</a>fourteenth</p></body></html>
            """
        let pages = pages(xhtml)
        XCTAssertEqual(label(pages, at: "before", in: xhtml), "11")
        XCTAssertEqual(label(pages, at: "twelfth", in: xhtml), "12")
        XCTAssertEqual(label(pages, at: "thirteenth", in: xhtml), "13")
        XCTAssertEqual(label(pages, at: "fourteenth", in: xhtml), "14")
        XCTAssertNil(pages.page(chapter: 5, at: 0))
    }

    func test_whereAPageBegins() {
        let xhtml = "<body><p>one</p><p>two <span epub:type=\"pagebreak\" title=\"12\"/>three</p>"
            + "<span epub:type=\"pagebreak\" title=\"xiii\"/><p>four</p></body>"
        let pages = pages(xhtml)
        for (label, paragraph) in [("12", 1), ("XIII", 1)] {
            let place = pages.place(of: label, isOfScan: false)
            XCTAssertEqual(place.map { ParagraphExtractor.paragraph(in: xhtml, at: $0.location) }, paragraph)
        }
        XCTAssertNil(pages.place(of: "12", isOfScan: true))
        XCTAssertNil(pages.place(of: "99", isOfScan: false))
    }

    func test_aChapterBetweenTwoPages() {
        let marks = { (page: Int) in "<body><span epub:type=\"pagebreak\" title=\"\(page)\"/>x</body>" }
        func page(before: Int, after: Int) -> String? {
            PrintedPages(
                chapters: [("a", marks(before)), ("b", "<body>x</body>"), ("c", marks(after))],
                lists: [:]
            ).page(chapter: 1, at: 7)?.label
        }
        XCTAssertEqual(page(before: 8, after: 9), "8")
        XCTAssertNil(page(before: 8, after: 12))
    }

    func test_pagesFromAConvertedPDFAreNamedSo() {
        let xhtml = "<body><span id=\"hu-page-34\" epub:type=\"pagebreak\" aria-label=\"Page 35\">"
            + "</span><p>text</p></body>"
        XCTAssertEqual(pages(xhtml).page(chapter: 0, at: 90),
                       .init(label: "35", isOfScan: true))
        XCTAssertEqual(CitationPlace(.init(label: "35", isOfScan: true), to: nil).labeled,
                       "PDF p. 35")
    }

    func test_pageLists() {
        let nav = """
            <nav epub:type="toc"><a href="../t/a.xhtml">Chapter</a></nav>
            <nav epub:type="page-list"><ol><li><a href="../t/a.xhtml#p7">vii</a></li>
            <li><a href="../t/b%20c.xhtml">8</a></li></ol></nav>
            """
        let list = PrintedPages.list(in: nav, path: "OPS/nav/nav.xhtml")
        XCTAssertEqual(list, ["OPS/t/a.xhtml#p7": "vii", "OPS/t/b c.xhtml": "8"])
        let ncx = """
            <pageList><pageTarget id="x" type="normal" value="3"><navLabel><text>3</text></navLabel>
            <content src="t/a.xhtml#p3"/></pageTarget></pageList>
            """
        XCTAssertEqual(PrintedPages.list(in: ncx, path: "toc.ncx"), ["t/a.xhtml#p3": "3"])
        let xhtml = "<body><p>one <a id=\"p3\"></a>three</p></body>"
        XCTAssertEqual(
            label(pages(xhtml, lists: ["t/a.xhtml#p3": "3"]), at: "three", in: xhtml), "3"
        )
    }

    func test_idsAloneCountOnlyWhenTheyCountUp() {
        let rising = (1...12).map { "<a id=\"page_\($0)\"></a>text\($0)." }.joined()
        XCTAssertEqual(label(pages(rising), at: "text7.", in: rising), "7")
        let few = "<a id=\"page_1\"></a>one<a id=\"page_2\"></a>two"
        XCTAssertTrue(pages(few).isEmpty)
        let mixed = (1...12).map { "<a id=\"page_\($0 * 7 % 12 + 1)\"></a>text" }.joined()
        XCTAssertTrue(pages(mixed).isEmpty)
    }

    func test_placesByVisibleCharacters() {
        let xhtml = "<html><head><title>No</title></head><body>\n <p>a&nbsp;&amp; <!-- x > y -->"
            + "b<i>c</i>\n d</p></body></html>"
        // "a&bcd" is what counts.
        for (count, text) in [(0, "a&nbsp"), (1, "&amp;"), (2, "b<i>"), (3, "c</i>"), (4, "d</p>")] {
            XCTAssertEqual(
                PrintedPages.location(after: count, in: xhtml),
                (xhtml as NSString).range(of: text).location, text
            )
        }
    }

    func test_wholeBook() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cite-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try Archive(url: url, accessMode: .create)
        let files = [
            "META-INF/container.xml": """
                <container><rootfiles><rootfile full-path="OPS/p.opf"/></rootfiles></container>
                """,
            "OPS/p.opf": """
                <package><metadata><title>T</title><creator>A B</creator></metadata><manifest>
                <item id="c" href="c.xhtml" media-type="application/xhtml+xml"/>
                <item id="n" href="n.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                </manifest><spine><itemref idref="c"/></spine></package>
                """,
            "OPS/n.xhtml": """
                <nav epub:type="page-list"><a href="c.xhtml#b">5</a><a href="c.xhtml#d">6</a></nav>
                """,
            "OPS/c.xhtml": """
                <html><body><p id="hu-p-0-0"><a id="b"></a>First words <a id="d"></a>second.</p>
                <p>Third paragraph.</p></body></html>
                """,
        ]
        for (path, text) in files {
            let data = Data(text.utf8)
            try archive.addEntry(
                with: path, type: .file, uncompressedSize: Int64(data.count)
            ) { data.subdata(in: Int($0)..<Int($0) + $1) }
        }
        let book = try CitableBook(epubURL: url)
        XCTAssertEqual(book.reference?.title, "T")
        XCTAssertEqual(CitableBook.reference(epubURL: url), book.reference)
        // "Firstwords" is ten characters.
        XCTAssertEqual(book.place(chapter: 0, from: 0, to: 10), .pages("5"))
        XCTAssertEqual(book.place(chapter: 0, from: 5, to: 14), .pages("5–6"))
        XCTAssertEqual(book.place(chapter: 0, paragraph: 1), .pages("6"))
        XCTAssertEqual(
            book.place(chapter: 0, elementID: "hu-p-0-0", offset: 12), .pages("6")
        )
        XCTAssertEqual(book.paragraphs(), [["First words second.", "Third paragraph."]])
        let pages = try XCTUnwrap(book.pages(from: (0, 0), to: (0, 0)))
        XCTAssertEqual([pages.first.label, pages.last.label], ["5", "6"])
        XCTAssertNil(book.pages(from: (0, 0), to: (1, 0)))
    }
}
