import AI
import EPUB
import LibraryIndexing
import PDFKit
import XCTest
@testable import Humanist

/// From a list to the library. The paper is made up, in the form of
/// arXiv's web pages.
@MainActor
final class PaperAdderTests: XCTestCase {

    private var folder: URL!
    private var library: LibraryStore!
    private var shelf: PaperShelf!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PaperAdder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        library = LibraryStore(storeURL: folder.appendingPathComponent("library.json"))
        shelf = PaperShelf(
            store: ReadingStore(directory: folder.appendingPathComponent("Reading")), sync: nil
        )
        shelf.follow(library)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private struct OnesBackend: EmbeddingBackend {
        var identifier: String { "ones.papers" }
        var dimension: Int { 3 }
        func embed(_ texts: [String]) async throws -> [[Float]] {
            texts.map { [Float($0.count), 1, 1] }
        }
    }

    private nonisolated static let picture = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
    )!

    private nonisolated static let page = #"""
    <!DOCTYPE html><html lang="en"><head><title>x</title>
    <base href="/html/2612.00001v1/"></head><body><nav>Menu</nav>
    <article class="ltx_document"><p class="ltx_p">Scrap.</p>
    <h1 class="ltx_title ltx_title_document">On <math><semantics><mi>x</mi><annotation encoding="application/x-tex">x</annotation></semantics></math></h1>
    <div class="ltx_authors"><span class="ltx_creator ltx_role_author"><span class="ltx_personname">Ann Author<br class="ltx_break">University</span><span class="ltx_author_notes"><span class="ltx_contact"><span class="ltx_contact_name">Affiliation: </span>[ </span><span class="ltx_contact"><span class="ltx_contact_name">Affiliation: </span>Here
    </span>
    <span class="ltx_contact"><span class="ltx_contact_name">Affiliation: </span>There</span></span></span></div>
    <div class="ltx_abstract"><h6 class="ltx_title ltx_title_abstract">Abstract</h6><p class="ltx_p">What it says.</p></div>
    <section id="S1" class="ltx_section"><h2 class="ltx_title ltx_title_section"><span class="ltx_tag ltx_tag_section">1 </span>Introduction</h2>
    <div id="S1.p1" class="ltx_para"><p id="S1.p1.1" class="ltx_p">Text<span id="footnote1" class="ltx_note ltx_role_footnote"><sup class="ltx_note_mark">1</sup><span class="ltx_note_outer"><span class="ltx_note_content"><sup class="ltx_note_mark">1</sup><span class="ltx_tag ltx_tag_note">1</span>A <span class="ltx_text ltx_font_bold">note</span>.</span></span></span> after <cite class="ltx_cite">[<a href="#bib.bib1" class="ltx_ref">7</a>]</cite>, <a href="https://arxiv.org/html/2612.00001v1#S2.F1" class="ltx_ref">1</a> &amp; more.<span class="ltx_ERROR undefined">\oops</span></p></div>
    <section id="S1.SS1" class="ltx_subsection"><h3 class="ltx_title ltx_title_subsection">Details</h3>
    <div class="ltx_para"><p class="ltx_p">FILLER</p><script>alert(1)</script></div>
    <table id="S1.E1" class="ltx_equation ltx_eqn_table"><tbody><tr><td class="ltx_eqn_cell ltx_eqn_center_padleft"></td><td class="ltx_eqn_cell"><math display="block"><mn>1</mn></math></td><td class="ltx_eqn_cell ltx_eqn_eqno">(1)</td></tr></tbody></table>
    </section></section>
    <section id="S2" class="ltx_section"><h2 class="ltx_title ltx_title_section">Results</h2>
    <figure id="S2.F1" class="ltx_figure"><img src="x1.png" onerror="alert(2)" width="40" height="30" alt="Refer to caption"><img src="gone.png"><figcaption class="ltx_caption"><span class="ltx_tag ltx_tag_figure">Figure 1: </span>A picture.</figcaption></figure>
    <span class="ltx_tabular"><span class="ltx_tbody"><span class="ltx_tr"><span class="ltx_td ltx_border_t">A</span><span class="ltx_td ltx_align_right">2</span></span></span></span>
    <div class="ltx_listing"><div class="ltx_listing_data"><a href="data:text/plain;base64,eA==">⬇</a></div>
    <div class="ltx_listingline"><span class="ltx_text">if</span> a:</div>
    <div class="ltx_listingline"><span class="ltx_text ltx_lst_space">    </span>b &lt; 3</div>
    <div class="ltx_listingline">
        <span class="ltx_tag ltx_tag_listingline">3:</span>
          
        Input <math><mi>y</mi></math>
        end</div></div>
    <div class="ltx_para ltx_noindent"><p class="ltx_p">Flush.</p></div><div class="ltx_para ltx_noindent"><span class="ltx_inline-block"><svg width="7" height="7"><foreignObject width="5" height="5"><span class="ltx_item"><span class="ltx_tag ltx_tag_item">2</span> <span class="ltx_para"><span class="ltx_p">Step <math><mrow><mo>(</mo><mrow><mn>4</mn><mo>%</mo></mrow><mo>)</mo></mrow></math></span></span></span></foreignObject></svg></span></div><p class="ltx_p"><span class="ltx_text ltx_font_bold">Must.<span class="ltx_text ltx_font_medium"> May.</span></span> <span class="ltx_inline-block">Label</span><span class="ltx_text">Name</span></p>
    <figure class="ltx_figure"><object data="logo.svg" width="36.4" height="12"></object><figcaption><span class="ltx_tag">Figure 2: </span>One</figcaption><img src="x1.png"><figcaption><span class="ltx_tag">Figure 3: </span>Two</figcaption></figure>
    <svg class="ltx_picture" width="9" height="9"><foreignObject width="5" height="5"><span class="ltx_text ltx_font_sansserif">One line</span></foreignObject><foreignObject width="5" height="5"><span class="ltx_p"></span><span class="ltx_p"><span class="ltx_text ltx_font_bold">In a box</span></span></foreignObject></svg></section>
    <section id="bib" class="ltx_bibliography"><h2 class="ltx_title ltx_title_bibliography">References</h2><ul class="ltx_biblist"><li id="bib.bib1" class="ltx_bibitem"><span class="ltx_tag ltx_tag_bibitem">[7]</span><span class="ltx_bibblock">C. Third. A book.</span></li></ul></section>
    </article><footer>Generated</footer></body></html>
    """#.replacingOccurrences(of: "FILLER", with: String(repeating: "Words in a row. ", count: 120))

    private let listed = ListedPaper(
        arxivID: "2612.00001", title: "On x: a/b", authors: ["Ann Author", "Bob Writer"],
        abstract: "What it says.", published: PaperDate.date("2026-12-20"),
        link: ArXivID.page("2612.00001")
    )

    private func adder(
        _ web: FakeWeb, backend: (any EmbeddingBackend)? = OnesBackend()
    ) -> PaperAdder {
        PaperAdder(
            downloader: PaperDownloader(session: web.session, pause: .zero, picturePause: .zero),
            shelf: shelf, folder: folder.appendingPathComponent("Papers"),
            sidecars: EmbeddingsSidecarStore(
                baseDirectory: folder.appendingPathComponent("Embeddings")
            ),
            backend: {
                .init(backend: backend, failureMessage: "No Ollama", fallbackNote: nil)
            }
        )
    }

    private func finish(_ adder: PaperAdder) async throws {
        let deadline = Date(timeIntervalSinceNow: 60)
        while adder.isBusy || adder.isIndexing {
            guard Date() < deadline else { return XCTFail("The papers weren't added") }
            try await Task.sleep(for: .milliseconds(20))
        }
        await adder.index()
    }

    func test_webVersionBecomesAnEPUB() async throws {
        let web = FakeWeb { url in
            switch url.path {
            case "/html/2612.00001": (200, Data(Self.page.utf8))
            case "/html/2612.00001v1/x1.png": (200, Self.picture)
            case "/html/2612.00001v1/logo.svg":
                (200, Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8))
            default: (404, Data("Not here".utf8))
            }
        }
        defer { web.stop() }
        let adder = adder(web)
        adder.add([listed, listed], to: library)
        try await finish(adder)

        XCTAssertEqual(adder.states, [:])
        XCTAssertNil(adder.indexProblem)
        let entry = try XCTUnwrap(library.entries.first)
        XCTAssertEqual(library.entries.count, 1)
        XCTAssertEqual(entry.title, "On x: a/b")
        XCTAssertEqual(entry.author, "Ann Author; Bob Writer")
        XCTAssertEqual(entry.epubURL.lastPathComponent, "On x- a-b (2612.00001).epub")
        XCTAssertEqual(shelf.bookIDs, [entry.id])
        XCTAssertEqual(shelf.files["2612.00001"], entry.epubURL)
        XCTAssertEqual(
            EmbeddingsSidecarStore(baseDirectory: folder.appendingPathComponent("Embeddings"))
                .read(for: entry.epubURL, libraryID: entry.id)?.paragraphs.isEmpty, false
        )

        let book = try EPUBBook.open(epubURL: entry.epubURL)
        let chapters = book.spine.compactMap { book.resourcesByID[$0]?.text }
        XCTAssertEqual(chapters.count, 4)
        for chapter in chapters { _ = try XMLDocument(xmlString: chapter) }
        let all = chapters.joined()
        for unwanted in ["script", "onerror", "alert", "oops", "ltx_", "annotation", "Menu",
                         "Generated", "⬇"] {
            XCTAssertFalse(all.contains(unwanted), unwanted)
        }
        XCTAssertTrue(chapters[0].contains("Ann Author<br />University"), chapters[0])
        XCTAssertTrue(chapters[0].contains("What it says."))
        let start = try XCTUnwrap(chapters[0].range(of: "<h1"))
        XCTAssertFalse(chapters[0][..<start.lowerBound].contains("Scrap."))
        XCTAssertTrue(chapters[0].contains("Scrap."))
        XCTAssertTrue(chapters[1].contains(
            ##"<a href="#fn-1" epub:type="noteref" role="doc-noteref">1</a> after [<a "##
        ), chapters[1])
        XCTAssertTrue(chapters[1].contains(##"href="chapter-004.xhtml#bib.bib1""##))
        XCTAssertTrue(chapters[1].contains(##"href="chapter-003.xhtml#S2.F1""##))
        XCTAssertTrue(chapters[1].contains("A <b>note</b>."))
        XCTAssertTrue(chapters[1].contains("<h2"))
        XCTAssertTrue(chapters[2].contains(##"src="../images/image-001.png""##))
        XCTAssertTrue(chapters[2].contains(##"alt="Figure 1""##))
        XCTAssertTrue(chapters[2].contains("[This picture couldn\u{2019}t be downloaded]"))
        XCTAssertFalse(chapters[2].contains("image-002"))
        XCTAssertTrue(chapters[2].contains(##"<td class="right">2</td>"##), chapters[2])
        XCTAssertTrue(chapters[2].contains("if a:\n    b &lt; 3\n3:  Input <math"), chapters[2])
        XCTAssertTrue(chapters[2].contains("</math> end</code></pre>"), chapters[2])
        XCTAssertTrue(chapters[2].contains(
            ##"<b>Must.<span class="medium"> May.</span></b> Label Name"##
        ), chapters[2])
        XCTAssertTrue(chapters[2].contains(##"width="36" height="12" alt="Figure 2""##), chapters[2])
        XCTAssertTrue(chapters[2].contains(##"alt="Figure 3""##))
        XCTAssertTrue(chapters[2].contains("<span><b>In a box</b></span></div></foreignObject>"), chapters[2])
        XCTAssertFalse(chapters[2].contains("<br"))
        XCTAssertTrue(chapters[2].contains("white-space:nowrap"))
        XCTAssertTrue(chapters[2].contains(##"class="flush"><svg "##), chapters[2])
        XCTAssertTrue(chapters[2].contains(##"<mo lspace="0" rspace="0">%</mo>"##), chapters[2])
        XCTAssertTrue(chapters[2].contains("display:flex"))
        XCTAssertTrue(chapters[2].contains(##"class="flush">Flush.</p>"##), chapters[2])
        XCTAssertTrue(chapters[0].contains("Affiliation: Here; Affiliation: There<"), chapters[0])
        XCTAssertTrue(chapters[3].contains(##"id="bib.bib1""##))
        XCTAssertTrue(chapters[1].contains("<p id=\"hu-p-1-0\""))

        let cited = try CitableBook(epubURL: entry.epubURL)
        XCTAssertEqual(cited.reference?.authors.map(\.family), ["Author", "Writer"])
        XCTAssertEqual(cited.reference?.year, "2026")

        let asked = web.requests.count
        adder.add([listed], to: library)
        XCTAssertFalse(adder.isBusy, "It's in the library.")
        XCTAssertEqual(web.requests.count, asked)
    }

    func test_paperWithoutAWebVersionIsAddedAsAPDF() async throws {
        let page = try XCTUnwrap(PDFPage(image: NSImage(size: .init(width: 80, height: 80), flipped: false) {
            NSColor.white.setFill(); $0.fill(); return true
        }))
        let document = PDFDocument()
        document.insert(page, at: 0)
        let pdf = try XCTUnwrap(document.dataRepresentation())
        let web = FakeWeb { url in
            url.path.hasPrefix("/pdf/") ? (200, pdf) : (404, Data())
        }
        defer { web.stop() }
        let adder = adder(web, backend: nil)
        adder.add([listed], to: library)
        try await finish(adder)
        XCTAssertEqual(adder.states, [:])
        let entry = try XCTUnwrap(library.entries.first)
        XCTAssertTrue(entry.isPDF)
        XCTAssertEqual(entry.title, "On x: a/b")
        XCTAssertEqual(entry.author, "Ann Author; Bob Writer")
        XCTAssertEqual(shelf.bookIDs, [entry.id])
    }

    func test_problemsAreShownAndCanBeRetried() async throws {
        let web = FakeWeb { _ in (503, Data()) }
        defer { web.stop() }
        let adder = adder(web)
        adder.add([listed], to: library)
        try await finish(adder)
        XCTAssertEqual(
            adder.states["2612.00001"], .failed("arxiv.org is busy. Try again in a few minutes.")
        )
        XCTAssertTrue(library.entries.isEmpty)
        XCTAssertTrue(shelf.bookIDs.isEmpty)
    }

    func test_papersWaitForTheModelTheyAreIndexedWith() async throws {
        let web = FakeWeb { url in
            url.path == "/html/2612.00001" ? (200, Data(Self.page.utf8)) : (404, Data())
        }
        defer { web.stop() }
        let adder = adder(web, backend: nil)
        adder.add([listed], to: library)
        try await finish(adder)
        XCTAssertEqual(shelf.bookIDs.count, 1)
        XCTAssertEqual(adder.indexProblem, "No Ollama")
        XCTAssertEqual(adder.papersToIndex, 1)
    }

    func test_papersStayOutOfChatAndCollections() throws {
        for (name, author) in [("P", "A"), ("Q", "A"), ("R", "A"), ("S", "B")] {
            library.recordConversion(
                epubURL: folder.appendingPathComponent("\(name).epub"), title: name,
                languages: ["en"], conversionType: .digital, author: author
            )
        }
        let paper = try XCTUnwrap(library.entries.first { $0.title == "P" })
        shelf.add(PaperRecord(
            bookID: paper.id, arxivID: "2612.00001", title: "P", authors: ["A"], abstract: ""
        ))
        let saved = UserDefaults.standard.object(forKey: PaperShelf.inChatKey)
        defer { UserDefaults.standard.set(saved, forKey: PaperShelf.inChatKey) }
        UserDefaults.standard.set(false, forKey: PaperShelf.inChatKey)
        XCTAssertEqual(shelf.leftOutOfChat, [paper.epubURL])
        UserDefaults.standard.set(true, forKey: PaperShelf.inChatKey)
        XCTAssertEqual(shelf.leftOutOfChat, [])

        let result = LibraryAutoCollections.refresh(library: library, papers: shelf.bookIDs)
        XCTAssertEqual(result.authorCount, 0, "Two books by A aren't enough.")
        library.remove(paper.id)
        XCTAssertEqual(shelf.bookIDs, [])
        XCTAssertNil(shelf.files["2612.00001"], "It can be added again.")
    }
}
