import XCTest
import ZIPFoundation
@testable import LibraryIndexing

final class FullTextIndexTests: XCTestCase {

    private var tempDir: URL!
    private var index: FullTextIndex!

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FullTextIndexTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempDir, withIntermediateDirectories: true
        )
        index = try FullTextIndex(url: indexURL)
    }

    override func tearDown() async throws {
        index = nil
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    private var indexURL: URL { tempDir.appendingPathComponent("Search/passages.sqlite") }

    /// Zips a minimal EPUB. Chapter file names contain a space, which
    /// the OPF percent-encodes.
    private func writeBook(_ name: String, chapters: [String]) throws -> URL {
        let url = tempDir.appendingPathComponent("\(name).epub")
        try? FileManager.default.removeItem(at: url)
        let archive = try Archive(url: url, accessMode: .create)
        func add(_ path: String, _ text: String) throws {
            let data = Data(text.utf8)
            try archive.addEntry(
                with: path, type: .file, uncompressedSize: Int64(data.count)
            ) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        try add("META-INF/container.xml", """
            <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="OEBPS/pkg/content.opf"/></rootfiles></container>
            """)
        // The spine opens with an image, as cover pages sometimes do.
        var manifest = #"<item id="cover" href="cover.svg" media-type="image/svg+xml"/>"#
        var spine = #"<itemref idref="cover"/>"#
        for (i, body) in chapters.enumerated() {
            manifest += #"<item id="c\#(i)" href="../text/ch%20\#(i).xhtml" media-type="application/xhtml+xml"/>"#
            spine += #"<itemref idref="c\#(i)"/>"#
            try add("OEBPS/text/ch \(i).xhtml", "<html><body>\(body)</body></html>")
        }
        try add("OEBPS/pkg/content.opf", """
            <package xmlns="http://www.idpf.org/2007/opf"><manifest>\(manifest)</manifest>\
            <spine>\(spine)</spine></package>
            """)
        return url
    }

    @discardableResult
    private func addBook(_ name: String, _ chapters: String...) async throws -> UUID {
        let id = UUID()
        _ = try await index.update(id, epubURL: writeBook(name, chapters: chapters))
        return id
    }

    private func count(_ input: String) async throws -> Int {
        let query = try XCTUnwrap(FullTextQuery(input), input)
        return try await index.books(matching: query).reduce(0) { $0 + $1.count }
    }

    // MARK: - Queries

    func test_everyWordIsRequiredAndQuotesNeedTheExactPhrase() async throws {
        try await addBook("a", """
            <p>The act of a speech.</p><p>A speech act does things.</p><p>Only speech here.</p>
            """)
        let words = try await count("speech act ")
        let phrase = try await count("\"speech act\"")
        let curly = try await count("“Speech Act”")
        XCTAssertEqual(words, 2)
        XCTAssertEqual(phrase, 1)
        XCTAssertEqual(curly, 1)
    }

    func test_lastWordMatchesAsPrefixUntilASpaceFollows() async throws {
        try await addBook("a", "<p>An introduction to something.</p>")
        let typing = try await count("intro")
        let finished = try await count("intro ")
        XCTAssertEqual(typing, 1)
        XCTAssertEqual(finished, 0)
    }

    func test_accentsCaseLigaturesAndFinalSigmaAreIgnored() async throws {
        try await addBook(
            "a", "<p>Écrits de l’œuvre.</p><p>μῆνιν ἄειδε θεὰ</p><p>ὁ λόγος</p><p>an o\u{FB03}ce, co\u{AD}operate</p>"
        )
        for input in ["ecrits ", "μηνιν ", "ΛΟΓΟΣ ", "office ", "cooperate "] {
            let n = try await count(input)
            XCTAssertEqual(n, 1, input)
        }
    }

    func test_punctuationAndSearchOperatorsAreJustText() async throws {
        try await addBook("a", "<p>Don't use NOT or NEAR in C++ (ever).</p>")
        for input in ["don't ", "c++ ", "NOT ", "NEAR(use", "use* ", "text:use OR", "\"use", "(ever)"] {
            let query = try XCTUnwrap(FullTextQuery(input), input)
            _ = try await index.books(matching: query)
        }
        let n = try await count("don't NOT NEAR ")
        XCTAssertEqual(n, 1)
        XCTAssertNil(FullTextQuery(" \"\" -- "))
    }

    func test_matchRangesCoverTheOriginalText() throws {
        let text = "The Écrits, and more écrits."
        let query = try XCTUnwrap(FullTextQuery("ecri"))
        XCTAssertEqual(query.matchRanges(in: text).map { String(text[$0]) }, ["Écrits", "écrits"])
        let phrase = try XCTUnwrap(FullTextQuery("\"and more\""))
        XCTAssertEqual(phrase.matchRanges(in: text).map { String(text[$0]) }, ["and more"])
    }

    // MARK: - Passages

    func test_passagesCarrySpinePositionAnchorAndCleanText() async throws {
        let id = try await addBook(
            "a", "<p>Nothing.</p>",
            """
            <h1 id="h">Title</h1><p id="p1"><span class="drop">T</span>he <em>first</em> \
            speech<sup>1</sup> &amp; act</p><p id="p2">Another speech</p>
            """
        )
        let query = try XCTUnwrap(FullTextQuery("the speech"))
        let found = try await index.passages(matching: query, in: id, limit: 5)
        XCTAssertEqual(found, [FullTextIndex.Passage(
            // Spine: cover image, first chapter, this one.
            chapterIdx: 2, paragraphIdx: 1, anchorID: "p1",
            text: "The first speech 1 & act"
        )])
    }

    func test_characterReferencesAreDecoded() async throws {
        let id = try await addBook(
            "a", "<p>Caf&eacute;&nbsp;&lsquo;noir&rsquo; &#8212; R&amp;D &#x3BC;&unknown;</p>"
        )
        let query = try XCTUnwrap(FullTextQuery("cafe noir"))
        let found = try await index.passages(matching: query, in: id, limit: 1)
        XCTAssertEqual(found.map(\.text), ["Café ‘noir’ — R&D μ&unknown;"])
    }

    func test_booksAreOrderedByMatchesAndPassagesPage() async throws {
        let few = try await addBook("few", "<p>whale one</p>")
        let many = try await addBook("many", "<p>whale one</p><p>whale two</p><p>whale three</p>")
        let query = try XCTUnwrap(FullTextQuery("whale "))
        let books = try await index.books(matching: query)
        XCTAssertEqual(books, [
            .init(libraryID: many, count: 3), .init(libraryID: few, count: 1),
        ])
        let second = try await index.passages(matching: query, in: many, limit: 1, offset: 1)
        XCTAssertEqual(second.map(\.text), ["whale two"])
    }

    // MARK: - Keeping up with the library

    func test_onlyChangedBooksAreReadAgain() async throws {
        let id = UUID()
        let url = try writeBook("a", chapters: ["<p>old words</p>"])
        let first = try await index.update(id, epubURL: url)
        let again = try await index.update(id, epubURL: url)
        XCTAssertEqual(first, .indexed(passages: 1))
        XCTAssertEqual(again, .unchanged)

        _ = try writeBook("a", chapters: ["<p>entirely new text</p><p>more</p>"])
        let edited = try await index.update(id, epubURL: url)
        XCTAssertEqual(edited, .indexed(passages: 2))
        let old = try await count("old ")
        let new = try await count("new ")
        XCTAssertEqual(old, 0)
        XCTAssertEqual(new, 1)
    }

    /// An index made before `LooseText`: its books are read once more, and
    /// only those with text it missed are stored again.
    func test_olderIndexGainsTheTextItMissed() async throws {
        let long = String(repeating: "harpoon ", count: 100)
        let plain = UUID(), loose = UUID()
        let plainURL = try writeBook("plain", chapters: ["<p>whale</p>"])
        let looseURL = try writeBook("loose", chapters: ["<div>\(long)</div><p>whale</p>"])
        _ = try await index.update(plain, epubURL: plainURL)
        _ = try await index.update(loose, epubURL: looseURL)
        index = nil
        do {
            let db = try SQLiteConnection(url: indexURL)
            try db.run("ALTER TABLE books DROP COLUMN reading")
        }

        index = try FullTextIndex(url: indexURL)
        let searchable = try await count("whale ")
        XCTAssertEqual(searchable, 2)
        let needsPlain = try await index.needsUpdate(plain, epubURL: plainURL)
        XCTAssertTrue(needsPlain)
        let first = try await [
            index.update(plain, epubURL: plainURL), index.update(loose, epubURL: looseURL),
        ]
        XCTAssertEqual(first, [.unchanged, .indexed(passages: 2)])
        let needsAny = try await [
            index.needsUpdate(plain, epubURL: plainURL), index.needsUpdate(loose, epubURL: looseURL),
        ]
        XCTAssertEqual(needsAny, [false, false])
        let harpoons = try await count("harpoon ")
        XCTAssertEqual(harpoons, 1)
    }

    func test_removedBooksStopMatchingAndMissingFilesKeepTheirText() async throws {
        let kept = try await addBook("kept", "<p>whale</p>")
        try await addBook("gone", "<p>whale</p>")
        try await index.removeBooks(notIn: [kept])
        let outcome = try await index.update(
            kept, epubURL: tempDir.appendingPathComponent("moved.epub")
        )
        XCTAssertEqual(outcome, .notOnThisMac)
        let matches = try await index.books(matching: XCTUnwrap(FullTextQuery("whale ")))
        XCTAssertEqual(matches, [.init(libraryID: kept, count: 1)])
    }

    func test_damagedIndexIsRebuilt() async throws {
        let url = tempDir.appendingPathComponent("damaged.sqlite")
        try Data(repeating: 0x41, count: 8192).write(to: url)
        let fresh = try FullTextIndex(url: url)
        let books = try await fresh.bookCount()
        XCTAssertEqual(books, 0)
    }

    func test_excerptStartsNearTheFirstMatch() throws {
        let text = String(repeating: "filler ", count: 100) + "whale " + String(repeating: "more ", count: 100)
        let query = try XCTUnwrap(FullTextQuery("whale "))
        let excerpt = query.excerpt(of: text, length: 80)
        XCTAssertTrue(excerpt.text.hasPrefix("…filler"))
        XCTAssertTrue(excerpt.text.hasSuffix("…"))
        XCTAssertEqual(excerpt.matches.map { String(excerpt.text[$0]) }, ["whale"])
        XCTAssertEqual(query.excerpt(of: "A whale.").text, "A whale.")
    }

    func test_indexSurvivesReopening() async throws {
        try await addBook("a", "<p>whale</p>")
        index = try FullTextIndex(url: indexURL)
        let n = try await count("whale ")
        let books = try await index.bookCount()
        XCTAssertEqual(n, 1)
        XCTAssertEqual(books, 1)
    }
}
