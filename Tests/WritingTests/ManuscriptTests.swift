import Foundation
import XCTest
import ZIPFoundation
@testable import Writing

final class ManuscriptTests: XCTestCase {

    var file: URL!

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: file) }

    /// A book with two parts, and a note in every chapter.
    func book() -> (WritingProject, [UUID: [DraftBlock]], [String: UUID]) {
        var project = WritingProject(title: "On Bridges & Rivers", author: "A. Writer", by: "a")
        project.setForm(.book, by: "a")
        var texts: [UUID: [DraftBlock]] = [:], ids: [String: UUID] = [:]
        func add(_ title: String, _ blocks: [DraftBlock] = [], under parent: String? = nil) {
            let id = project.add(title, synopsis: "About \(title).", under: parent.flatMap { ids[$0] }, by: "a")
            ids[title] = id
            if !blocks.isEmpty { texts[id] = blocks }
        }
        func text(_ words: String) -> [DraftBlock] {
            [
                .init(.paragraph, [
                    DraftSpan(words), .note([[DraftSpan("A note, "), DraftSpan("Rivers", .italic), DraftSpan(".")]]),
                    DraftSpan(" More."),
                ]),
                .init(.heading(1), "Inside"), .init(.quotation, "Quoted."),
                .init(.listItem(isNumbered: true, level: 0), "One"),
                .init(.listItem(isNumbered: false, level: 1), "Below"),
                .init(.listItem(isNumbered: true, level: 0), "Two"),
                .init(.paragraph, [DraftSpan("a site", link: "https://example.org/?a=1&b=2"), DraftSpan(" bad", link: "not a link")]),
            ]
        }
        add("Dedication", [.init(.paragraph, "For the ferryman")])
        add("Introduction: Why Cross", text("It began."))
        add("Part One")
        add("Water", text("Wet."), under: "Part One")
        add("Banks", text("Muddy."), under: "Water")
        add("Stone", text("Hard."), under: "Part One")
        add("Part Two")
        add("Iron", under: "Part Two")
        add("Conclusion", text("Done."))
        return (project, texts, ids)
    }

    private func part(_ name: String, _ manuscript: Manuscript) -> String {
        WordWriter.parts(manuscript).first { $0.path == name }?.text ?? ""
    }

    func test_roles() {
        func role(_ title: String) -> BookRole { .guessed(from: title) }
        for title in ["Introduction", "Introduction: Why Read", "PREFACE", "Acknowledgements", "Appendix B", "A Note on the Text", "Notes"] {
            XCTAssertEqual(role(title), .unnumbered, title)
        }
        for title in ["Introduction to Logic", "Notes on Camp", "Part of the Problem", "1984", "", "Conclusive Evidence"] {
            XCTAssertEqual(role(title), .chapter, title)
        }
        for title in ["Part One", "Part II: Iron", "part 3"] { XCTAssertEqual(role(title), .part, title) }
        XCTAssertEqual(role("Epigraph"), .page)
        for title in ["3. Rivers", "Chapter Three", "Chapter 12: Rivers", "IV. Rivers"] {
            XCTAssertTrue(BookRole.hasNumber(title), title)
        }
        for title in ["1984", "12 Years a Slave", "I, Claudius", "Chapter and Verse", "Mix. And Match"] {
            XCTAssertFalse(BookRole.hasNumber(title), title)
        }
        XCTAssertEqual([1, 4, 9, 14, 40].map(BookPlace.roman), ["I", "IV", "IX", "XIV", "XL"])
    }

    func test_numbersRunOnAcrossParts() {
        var (project, _, ids) = book()
        func labels() -> [String?] {
            ["Dedication", "Introduction: Why Cross", "Part One", "Water", "Banks", "Stone", "Part Two", "Iron", "Conclusion"]
                .map { project.bookPlaces[ids[$0]!]?.label }
        }
        XCTAssertEqual(labels(), [nil, nil, "Part I", "Chapter 1", nil, "Chapter 2", "Part II", "Chapter 3", nil])
        XCTAssertEqual(project.bookPlaces[ids["Part One"]!]?.isNumberInTitle, true)
        project.change(ids["Conclusion"]!) { $0.setRole(.chapter, by: "a") }
        project.change(ids["Water"]!) { $0.setRole(.unnumbered, by: "a") }
        XCTAssertEqual(labels(), [nil, nil, "Part I", nil, nil, "Chapter 1", "Part II", "Chapter 2", "Chapter 3"])
        project.setForm(.essay, by: "a")
        XCTAssertEqual(project.bookPlaces, [:])
    }

    func test_theFormFollowsTheLengthUntilItIsChosen() {
        var project = WritingProject(title: "One", by: "a")
        XCTAssertEqual(project.form, .essay)
        project.target.set(75_000, by: "a")
        XCTAssertEqual(project.form, .book)
        project.setForm(.essay, by: "a")
        XCTAssertEqual(project.form, .essay)
    }

    func test_choicesMergeWithAnOlderVersion() throws {
        var (project, _, ids) = book()
        let id = ids["Water"]!
        project.change(id) { $0.setRole(.unnumbered, by: "a") }
        // An older version writes the file without what it doesn't know.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(project)) as! [String: Any]
        XCTAssertNotNil(json.removeValue(forKey: "formName"))
        json["items"] = (json["items"] as! [[String: Any]]).map { $0.filter { $0.key != "roleName" } }
        let old = try JSONDecoder().decode(
            WritingProject.self, from: JSONSerialization.data(withJSONObject: json)
        )
        XCTAssertEqual(old.form, .essay)
        var here = project, there = old
        here.merge(old)
        there.merge(project)
        XCTAssertEqual(here, project)
        XCTAssertEqual(there, project)
        // Of two choices the later one counts.
        var other = project
        other.change(id) { $0.setRole(.chapter, by: "b") }
        here.merge(other)
        XCTAssertEqual(here.items[id]?.role, .chapter)
    }

    func test_pieces() {
        let (project, texts, ids) = book()
        let all = project.manuscript(texts: texts, unwritten: .titleAndSynopsis)
        XCTAssertTrue(all.hasTitlePage && all.hasContents && all.isBook)
        XCTAssertEqual(all.pieces.map(\.title), [
            nil, "Introduction: Why Cross", "Part One", "Water", "Stone", "Part Two", "Iron", "Conclusion",
        ])
        XCTAssertEqual(all.pieces.map(\.label), [nil, nil, nil, "Chapter 1", "Chapter 2", nil, "Chapter 3", nil])
        XCTAssertEqual(all.opening.count, 1)
        XCTAssertEqual(all.pieces[3].blocks.compactMap(\.headingLevel), [3, 3, 4])
        let written = project.manuscript(texts: texts, unwritten: .leaveOut, isNumbered: false)
        XCTAssertEqual(written.pieces.count, 6)
        XCTAssertEqual(written.pieces.compactMap(\.label), [])

        let chapter = project.manuscript(of: ids["Stone"], texts: texts, unwritten: .title)
        XCTAssertEqual(chapter.title, "Stone")
        XCTAssertEqual(chapter.pieces.map(\.label), ["Chapter 2"])
        XCTAssertFalse(chapter.hasTitlePage || chapter.isBook)
        let half = project.manuscript(of: ids["Part One"], texts: texts, unwritten: .title)
        XCTAssertEqual(half.pieces.map(\.title), ["Part One", "Water", "Stone"])
        let inner = project.manuscript(of: ids["Banks"], texts: texts, unwritten: .title)
        XCTAssertEqual(inner.pieces.map(\.label), [nil])
    }

    func test_sourcesAreCitedInFullOnceInTheWholeBook() {
        var project = WritingProject(title: "B", by: "a")
        project.setForm(.book, by: "a")
        let source = CitedSource(UUID(), SourceForms(
            note: "Ann Smith, *Rivers* (Norton, 1999)", short: "Smith, *Rivers*", entry: "Smith, Ann. *Rivers*. Norton, 1999."
        ), by: "a")
        project.sources[source.id] = source
        var texts: [UUID: [DraftBlock]] = [:]
        for title in ["One", "Two"] {
            texts[project.add(title, by: "a")] = [.init(.paragraph, [
                DraftSpan("Text."), .note([[.cite(Citation(source.id, pages: "4")), DraftSpan(".")]]),
            ])]
        }
        let made = project.manuscript(texts: texts, unwritten: .title)
        XCTAssertEqual(made.pieces.map { $0.blocks[0].spans[1].note![0].map(\.text).joined() }, [
            "Ann Smith, Rivers (Norton, 1999), 4.", "Smith, Rivers, 4.",
        ])
        XCTAssertEqual(made.bibliography.count, 1)
        XCTAssertEqual(project.manuscript(texts: texts, unwritten: .title, bibliography: .none).bibliography.count, 0)
    }

    // MARK: - Word

    func test_aBookInWord() throws {
        let (project, texts, _) = book()
        let made = project.manuscript(texts: texts, unwritten: .titleAndSynopsis)
        for (path, text) in WordWriter.parts(made) {
            XCTAssertNoThrow(try XMLDocument(data: Data(text.utf8)), path)
        }
        let document = part("word/document.xml", made)
        func count(_ text: String) -> Int { document.components(separatedBy: text).count - 1 }
        // Title page, dedication, contents and seven pieces.
        XCTAssertEqual(count("<w:sectPr>"), 10)
        XCTAssertEqual(count("<w:titlePg/>"), 1)
        // The three chapters are one list. The parts say their number.
        let numbers = part("word/numbering.xml", made)
        let chapters = try XCTUnwrap(
            numbers.firstMatch(of: #/numId="(\d+)"><w:abstractNumId w:val="3"/#)?.1
        )
        XCTAssertEqual(count("<w:numId w:val=\"\(chapters)\"/>"), 3)
        XCTAssertFalse(numbers.contains("><w:abstractNumId w:val=\"2\"/>"))
        // Every line of the contents leads somewhere.
        let targets = document.matches(of: #/w:anchor="(_Toc\d+)"/#).map { String($0.1) }
        let marks = document.matches(of: #/w:name="(_Toc\d+)"/#).map { String($0.1) }
        XCTAssertEqual(targets, marks)
        XCTAssertTrue(document.contains(">Chapter 2. Stone<"))
        XCTAssertTrue(part("word/settings.xml", made).contains("updateFields"))
        XCTAssertFalse(part("word/settings.xml", project.manuscript(
            texts: texts, unwritten: .title, hasContents: false
        )).contains("updateFields"))
    }

    func test_aChapterKeepsItsNumberInWord() {
        let (project, texts, ids) = book()
        let made = project.manuscript(of: ids["Stone"], texts: texts, unwritten: .title)
        XCTAssertTrue(part("word/numbering.xml", made).contains("""
            <w:abstractNumId w:val="3"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="2"/>
            """))
        XCTAssertEqual(part("word/document.xml", made).components(separatedBy: "<w:sectPr>").count, 2)
    }

    func test_countingGoesOnAfterATitleWithItsOwnNumber() {
        var project = WritingProject(title: "B", by: "a")
        project.setForm(.book, by: "a")
        for title in ["One", "Chapter 2: Two", "Three", "Four"] { project.add(title, by: "a") }
        let made = project.manuscript(texts: [:], unwritten: .title)
        let starts = part("word/numbering.xml", made)
            .matches(of: #/w:val="3"\/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="(\d+)"/#).map { String($0.1) }
        XCTAssertEqual(starts, ["1", "3"])
    }

    func test_aNumberedListGoesOnAfterPointsInsideIt() {
        func lists(_ kinds: [(Bool, Int)]) -> Int {
            let blocks = kinds.map { DraftBlock(.listItem(isNumbered: $0.0, level: $0.1), "x") }
            let text = WordWriter.parts(blocks, title: nil, author: nil)
                .first { $0.path == "word/document.xml" }!.text
            return Set(text.matches(of: #/numId w:val="(\d+)"/#).map { String($0.1) }).subtracting(["1"]).count
        }
        XCTAssertEqual(lists([(true, 0), (false, 1), (true, 0)]), 1)
        XCTAssertEqual(lists([(true, 0), (false, 0), (true, 0)]), 2)
    }

    func test_aBookComesBackFromWord() throws {
        let (project, texts, _) = book()
        try WordWriter.write(project.manuscript(texts: texts, unwritten: .title), to: file)
        let read = try WordReader.read(file)
        XCTAssertEqual(read.title, "On Bridges & Rivers")
        XCTAssertEqual(read.leftOut, .init())
        // Without the contents, and without the numbers Word counts.
        XCTAssertEqual(
            read.blocks.filter { $0.headingLevel.map { $0 <= 2 } ?? false }.map(\.text),
            ["Introduction: Why Cross", "Inside", "Part One", "Water", "Stone", "Part Two", "Iron", "Conclusion", "Inside"]
        )
        XCTAssertFalse(read.blocks.contains { $0.text.contains("Contents") })
        XCTAssertEqual(read.blocks.noteCount, 5)
    }
}

// MARK: - EPUB

extension ManuscriptTests {

    private func text(_ name: String, _ manuscript: Manuscript) -> String {
        BookWriter.files(manuscript).first { $0.path == "EPUB/\(name)" }?.text ?? ""
    }

    func test_aBookAsAnEPUB() throws {
        let (project, texts, _) = book()
        let made = project.manuscript(texts: texts, unwritten: .titleAndSynopsis)
        for (path, text) in BookWriter.files(made) where path.hasSuffix("ml") || path.hasSuffix("opf") {
            XCTAssertNoThrow(try XMLDocument(data: Data(text.utf8)), path)
        }
        let spine = text("book.opf", made).matches(of: #/idref="([^"]+)"/#).map { String($0.1) }
        XCTAssertEqual(spine, ["title", "text-1", "contents"] + (2...8).map { "text-\($0)" })
        let contents = text("contents.xhtml", made)
        XCTAssertEqual(
            contents.matches(of: #/">([^<]+)</a>/#).map { String($0.1) },
            [
                "Introduction: Why Cross", "Inside", "Part One", "Chapter 1. Water", "Inside", "Banks",
                "Chapter 2. Stone", "Inside", "Part Two", "Chapter 3. Iron", "Conclusion", "Inside",
            ]
        )
        // Lists inside lists, with their numbers right.
        XCTAssertTrue(text("text-2.xhtml", made).contains(
            "<ol><li>One<ul><li>Below</li></ul></li><li>Two</li></ol>"
        ))
        // What isn't an address is only words.
        XCTAssertFalse(text("text-2.xhtml", made).contains("not a link"))
        XCTAssertTrue(text("text-1.xhtml", made).contains("For the ferryman"))
        XCTAssertFalse(text("text-1.xhtml", made).contains("Dedication"))
        // Every note is counted from 1 in its chapter, and leads back.
        let chapter = text("text-4.xhtml", made)
        XCTAssertTrue(chapter.contains("<h1><span class=\"number\">Chapter 1</span> Water</h1>"))
        XCTAssertTrue(chapter.contains("href=\"#fn1\">1</a>") && chapter.contains("href=\"#ref1\">1.</a>"))
        XCTAssertTrue(chapter.contains("id=\"fn2\""))
    }

    func test_anEssayAsAnEPUB() throws {
        var project = WritingProject(title: "Why Read", author: "A. Writer", by: "a")
        let one = project.add("One", by: "a")
        let inner = project.add("Inner", under: one, by: "a")
        let texts = [inner: [DraftBlock(.paragraph, "Text.")]]
        let made = project.manuscript(texts: texts, unwritten: .leaveOut)
        XCTAssertFalse(made.hasTitlePage || made.hasContents)
        let page = text("text-1.xhtml", made)
        XCTAssertTrue(page.contains("<h1>Why Read</h1>") && page.contains("A. Writer"))
        XCTAssertTrue(page.contains(">One</h2>") && page.contains(">Inner</h3>"))
        XCTAssertFalse(text("book.opf", made).contains("idref=\"contents\""))
        try BookWriter.write(made, to: file)
        let start = try Data(contentsOf: file).prefix(58)
        XCTAssertEqual(String(decoding: start.suffix(28), as: UTF8.self), "mimetypeapplication/epub+zip")
        // The same essay is the same book the next time.
        XCTAssertTrue(text("book.opf", made).contains(project.id.uuidString.lowercased()))
    }

    func test_aCoverComesFirst() throws {
        let (project, texts, _) = book()
        let made = project.manuscript(texts: texts, unwritten: .leaveOut)
        let files = BookWriter.files(made, hasCover: true)
        for (path, text) in files where path.hasSuffix("ml") || path.hasSuffix("opf") {
            XCTAssertNoThrow(try XMLDocument(data: Data(text.utf8)), path)
        }
        let package = files.first { $0.path == "EPUB/book.opf" }?.text ?? ""
        XCTAssertEqual(package.firstMatch(of: #/idref="([^"]+)"/#).map { String($0.1) }, "cover")
        XCTAssertTrue(package.contains("properties=\"cover-image\"") && package.contains("name=\"cover\""))
        XCTAssertFalse(text("book.opf", made).contains("cover"))
        let cover = try XCTUnwrap(Data(base64Encoded: Self.smallJPEG))
        try BookWriter.write(made, cover: cover, to: file)
        let archive = try Archive(url: file, accessMode: .read)
        var read = Data()
        _ = try archive.extract(try XCTUnwrap(archive["EPUB/cover.jpg"])) { read.append($0) }
        XCTAssertEqual(read, cover)
    }

    private static let smallJPEG = "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAFA3PEY8MlBGQUZaVVBfeMiCeG5uePWvuZHI////////////////////////////////////////////////////2wBDAVVaWnhpeOuCguv/////////////////////////////////////////////////////////////////////////wAARCAADAAIDASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAP/xAAUEAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAAAgT/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCQAKH/2Q=="
}
