import CoreText
import LibraryIndexing
import PDFKit
import XCTest
@testable import Humanist

/// PDFs as library books: adding them, what other features do with
/// them, and reading them.
@MainActor
final class PDFLibraryTests: XCTestCase {

    private var tempDir: URL!
    private var library: LibraryStore!
    private var folder: URL { tempDir.appendingPathComponent("PDFs") }
    /// Marks and positions live in Application Support, so remove ours.
    private var storageKeys: Set<String> = []

    override func setUp() async throws {
        try await super.setUp()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PDFLibraryTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: tempDir, withIntermediateDirectories: true
        )
        library = LibraryStore(storeURL: tempDir.appendingPathComponent("library.json"))
    }

    override func tearDown() async throws {
        for key in storageKeys {
            for url in [
                AnnotationStore.fileURL(forContentHash: key),
                ReadingPositionStore.fileURL(forContentHash: key),
            ] {
                if let url { try? FileManager.default.removeItem(at: url) }
            }
        }
        library = nil
        try? FileManager.default.removeItem(at: tempDir)
        try await super.tearDown()
    }

    /// One line of text per page; an empty string leaves a blank page.
    private func makePDF(_ name: String, pages: [String]) throws -> URL {
        let url = tempDir.appendingPathComponent("\(name).pdf")
        var box = CGRect(x: 0, y: 0, width: 400, height: 600)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, [
            kCGPDFContextTitle: "Title of \(name)", kCGPDFContextAuthor: "Ada",
        ] as CFDictionary))
        for text in pages {
            context.beginPDFPage(nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: text,
                attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 18, nil)]
            ))
            context.textPosition = CGPoint(x: 40, y: 400)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return url
    }

    @discardableResult
    private func add(_ urls: URL...) async -> PDFLibraryImporter.Summary {
        let summary = await PDFLibraryImporter.add(urls, to: library, folder: folder)
        storageKeys.formUnion(library.entries.compactMap(\.epubContentHash))
        return summary
    }

    // MARK: - Adding

    func test_addingCopiesTheFileAndReadsItsDetails() async throws {
        let source = try makePDF("paper", pages: ["A white whale"])
        let summary = await add(source)
        XCTAssertEqual(summary, .init(added: 1))
        let entry = try XCTUnwrap(library.entries.first)
        XCTAssertTrue(entry.isPDF)
        XCTAssertEqual(entry.title, "Title of paper")
        XCTAssertEqual(entry.author, "Ada")
        XCTAssertTrue(entry.epubURL.path.contains("/PDFs/"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func test_addingTwiceKeepsOneEntry() async throws {
        let source = try makePDF("paper", pages: ["One"])
        await add(source)
        let second = await add(source)
        XCTAssertEqual(second.alreadyInLibrary, 1)
        XCTAssertEqual(library.entries.count, 1)
    }

    func test_differentFilesWithOneNameBothStay() async throws {
        await add(try makePDF("paper", pages: ["One"]))
        await add(try makePDF("paper", pages: ["Two"]))
        XCTAssertEqual(Set(library.entries.map(\.epubURL.lastPathComponent)),
                       ["paper.pdf", "paper (2).pdf"])
    }

    func test_brokenFileIsReported() async throws {
        let url = tempDir.appendingPathComponent("bad.pdf")
        try Data("nope".utf8).write(to: url)
        let summary = await add(url)
        XCTAssertEqual(summary.failures.count, 1)
        XCTAssertTrue(library.entries.isEmpty)
    }

    // MARK: - The catalog

    func test_catalogSurvivesReloadWithoutATypeForPDFs() async throws {
        await add(try makePDF("paper", pages: ["One"]))
        let reloaded = LibraryStore(storeURL: library.storeURL)
        XCTAssertEqual(reloaded.entries, library.entries)
        XCTAssertNil(reloaded.entries.first?.conversionType)
    }

    func test_libraryPDFCanStillBeConverted() async throws {
        await add(try makePDF("paper", pages: ["One"]))
        let hash = try XCTUnwrap(library.entries.first?.sourceContentHashes.first)
        XCTAssertNil(library.findEntryBySourceHash(hash))
        XCTAssertNotNil(library.findEntryBySourceHash(hash, isPDF: true))
        XCTAssertFalse(library.isSourceHashKnownOrRejected(hash))
    }

    func test_pdfAndItsEPUBAreNotDuplicates() async throws {
        await add(try makePDF("paper", pages: ["One"]))
        let pdf = try XCTUnwrap(library.entries.first)
        let epub = tempDir.appendingPathComponent("paper.epub")
        try Data("epub".utf8).write(to: epub)
        let converted = LibraryEntry(
            epubURL: epub, title: pdf.title, addedAt: Date(), author: pdf.author,
            sourceContentHashes: pdf.sourceContentHashes
        )
        let groups = await DuplicateDetector.detect(in: [pdf, converted])
        XCTAssertTrue(groups.isEmpty)
    }

    func test_trashingAnEPUBSparesAPDFInTheLibrary() async throws {
        await add(try makePDF("paper", pages: ["One"]))
        let pdf = try XCTUnwrap(library.entries.first)
        // Laid out as a conversion leaves it: Books/ beside PDFs/.
        let epub = tempDir.appendingPathComponent("Books/paper.epub")
        let entry = LibraryEntry(
            epubURL: epub, title: "paper", addedAt: Date(),
            linkedSourcePDFPath: pdf.epubURL.path
        )
        XCTAssertTrue(entry.filesToTrash(keeping: [])
            .contains { $0.canonicalForFile == pdf.epubURL.canonicalForFile })
        XCTAssertEqual(entry.filesToTrash(keeping: [pdf]), [epub])
        XCTAssertEqual(pdf.filesToTrash(keeping: [entry]), [pdf.epubURL])
    }

    // MARK: - Search

    func test_searchFindsPDFsAndCountsScansAsUncovered() async throws {
        await add(
            try makePDF("paper", pages: ["Nothing here", "The white whale"]),
            try makePDF("scan", pages: [""])
        )
        let search = LibrarySearchModel(
            indexURL: tempDir.appendingPathComponent("Search/passages.sqlite"),
            delay: .seconds(3600)
        )
        search.start(library: library)
        await search.update()
        let results = try await search.results(
            for: XCTUnwrap(FullTextQuery("whale")),
            among: Set(library.entries.map(\.id)), limit: 10
        )
        XCTAssertEqual(results.books.count, 1)
        XCTAssertEqual(results.books.first?.passages.first?.chapterIdx, 1)
        XCTAssertEqual(search.uncoveredCount, 1)
    }

    // MARK: - Reading

    private func openReader(_ url: URL) async -> PDFReaderModel {
        let model = PDFReaderModel(url: url)
        await model.start(library: library)
        return model
    }

    private func select(_ text: String, page: Int, in model: PDFReaderModel) throws {
        let pdfPage = try XCTUnwrap(model.controller.document?.page(at: page))
        let range = ((pdfPage.string ?? "") as NSString).range(of: text)
        model.controller.pdfView.setCurrentSelection(
            try XCTUnwrap(pdfPage.selection(for: range)), animate: false
        )
    }

    func test_highlightsAndNotesComeBackAndLeaveTheFileAlone() async throws {
        await add(try makePDF("paper", pages: ["One", "The white whale"]))
        let url = try XCTUnwrap(library.entries.first?.epubURL)
        let before = try Data(contentsOf: url)

        let model = await openReader(url)
        XCTAssertTrue(model.isInLibrary)
        try select("white whale", page: 1, in: model)
        model.highlightSelection()
        let mark = try XCTUnwrap(model.marks.first)
        XCTAssertEqual(mark.chapterIdx, 1)
        XCTAssertEqual(mark.selectedText, "white whale")
        model.setNote("Ahab", on: mark)

        let again = await openReader(url)
        XCTAssertEqual(again.marks.first?.note, "Ahab")
        XCTAssertEqual(again.marks.first?.kind, .passage)
        XCTAssertEqual(
            again.controller.document?.page(at: 1)?.annotations.count, 1
        )
        XCTAssertEqual(try Data(contentsOf: url), before)

        again.remove(try XCTUnwrap(again.marks.first))
        XCTAssertEqual(again.controller.document?.page(at: 1)?.annotations.count, 0)
        let last = await openReader(url)
        XCTAssertTrue(last.marks.isEmpty)
    }

    func test_highlightsKeepTheirColorAndCanChangeIt() async throws {
        await add(try makePDF("paper", pages: ["The white whale"]))
        let url = try XCTUnwrap(library.entries.first?.epubURL)
        let usual = HighlightColor.latest
        defer { HighlightColor.latest = usual }

        let model = await openReader(url)
        func drawn() -> [NSColor] {
            model.controller.document?.page(at: 0)?.annotations.map(\.color) ?? []
        }
        try select("white", page: 0, in: model)
        model.highlightSelection(in: .blue)
        XCTAssertEqual(model.marks.first?.color, .blue)
        XCTAssertEqual(HighlightColor.latest, .blue)
        let blue = drawn()
        XCTAssertEqual(blue.count, 1)

        model.setColor(.pink, on: try XCTUnwrap(model.marks.first))
        XCTAssertEqual(drawn().count, 1)
        XCTAssertNotEqual(drawn(), blue)
        let again = await openReader(url)
        XCTAssertEqual(again.marks.first?.color, .pink)
    }

    func test_marksSurviveTheFileChanging() async throws {
        await add(try makePDF("paper", pages: ["One"]))
        let url = try XCTUnwrap(library.entries.first?.epubURL)
        let model = await openReader(url)
        model.toggleBookmark()
        XCTAssertTrue(model.isPageBookmarked)

        try FileManager.default.removeItem(at: url)
        try FileManager.default.copyItem(
            at: makePDF("edited", pages: ["One", "Two"]), to: url
        )
        let again = await openReader(url)
        XCTAssertEqual(again.marks.count, 1)
    }

    func test_scanIsReported() async throws {
        await add(try makePDF("scan", pages: [""]), try makePDF("paper", pages: ["One"]))
        let scan = try XCTUnwrap(library.entries.first { $0.title.contains("scan") })
        let paper = try XCTUnwrap(library.entries.first { $0.title.contains("paper") })
        let scanModel = await openReader(scan.epubURL)
        XCTAssertTrue(scanModel.hasNoText)
        let paperModel = await openReader(paper.epubURL)
        XCTAssertFalse(paperModel.hasNoText)
    }

    func test_findStepsThroughMatches() async throws {
        await add(try makePDF("paper", pages: ["whale", "none", "whale whale"]))
        let model = await openReader(try XCTUnwrap(library.entries.first?.epubURL))
        model.find("WHALE")
        for _ in 0..<200 where model.isFinding {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.matches.map(\.page), [0, 2, 2])
        XCTAssertEqual(model.currentMatch, 0)
        model.findPrevious()
        XCTAssertEqual(model.currentMatch, 2)
        model.findNext()
        XCTAssertEqual(model.currentMatch, 0)
        model.endFind()
        XCTAssertTrue(model.matches.isEmpty)
    }

    func test_marksSortDownThePage() {
        func highlight(_ page: Int, _ y: CGFloat) -> Annotation {
            Annotation(chapterIdx: page, kind: .highlight, pageRegions: [
                .init(page: page, rect: CGRect(x: 0, y: y, width: 10, height: 10)),
            ])
        }
        let low = highlight(0, 100), high = highlight(0, 500), next = highlight(1, 700)
        let bookmark = Annotation(chapterIdx: 0, kind: .bookmark)
        XCTAssertEqual(
            PDFReaderModel.sorted([next, low, bookmark, high]).map(\.id),
            [bookmark, high, low, next].map(\.id)
        )
    }

    func test_marksSavedBeforePDFSupportStillLoad() throws {
        let json = """
            {"id":"\(UUID().uuidString)","chapterIdx":2,"kind":"bookmark",
             "createdAt":0,"updatedAt":0}
            """
        let mark = try JSONDecoder().decode(Annotation.self, from: Data(json.utf8))
        XCTAssertNil(mark.pageRegions)
    }
}
