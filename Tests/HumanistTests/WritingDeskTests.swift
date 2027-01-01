import EPUB
import XCTest
import Writing
@testable import Humanist

@MainActor
final class WritingDeskTests: XCTestCase {

    private func makeDesk() -> WritingDesk {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("writing-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return WritingDesk(store: ProjectStore(directory: folder, mac: "test"), sync: nil)
    }

    func test_importingIntoASection() throws {
        let desk = makeDesk()
        var project = WritingProject(title: "Book", by: desk.mac)
        let chapter = project.add("Introduction", synopsis: "Why", by: desk.mac)
        XCTAssertTrue(desk.add(project))
        desk.open(project.id)
        let sections = DraftSection.sections(of: [
            DraftBlock(.paragraph, "Four words come first."),
            DraftBlock(.heading(2), "Hard Cases"), DraftBlock(.paragraph, "Two words."),
        ])
        XCTAssertTrue(desk.add(sections, to: project.id, under: chapter, asSynopses: false))
        // What comes before the first heading is the chapter's own text.
        XCTAssertEqual(desk.words[chapter], 4)
        let saved = try XCTUnwrap(desk.project(project.id))
        XCTAssertEqual(saved.children(of: chapter).map(\.title.value), ["Hard Cases"])
        XCTAssertEqual(saved.items[chapter]?.synopsis.value, "Why")
        // A second time it doesn't replace that text.
        XCTAssertTrue(desk.add(sections, to: project.id, under: chapter, asSynopses: false))
        XCTAssertEqual(desk.project(project.id)?.children(of: chapter).count, 3)
        XCTAssertEqual(desk.words[chapter], 4)
    }

    /// The project that was open last can come from the other Mac only after
    /// the window has opened.
    func test_sourcesOfAProjectThatArrivesLater() async throws {
        let desk = makeDesk()
        var project = WritingProject(title: "Book", by: "other")
        let source = ProjectMaterial(
            .source, for: nil, quote: "Ong, Walter J. Orality and Literacy. London: Methuen, 1982.", by: "other"
        )
        project.add(source)
        desk.open(project.id)
        try desk.store.add(project, texts: [:])
        desk.reload()
        for _ in 0..<200 where desk.project(project.id)?.sources.isEmpty != false {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(desk.project(project.id)?.sources[source.id]?.forms.short, "Ong, *Orality and Literacy*")
    }

    func test_theSameBookIsGatheredOnce() {
        let desk = makeDesk()
        var project = WritingProject(title: "Book", by: desk.mac)
        let chapter = project.add("One", by: desk.mac)
        desk.add(project)
        let book = UUID()
        for item in [nil, nil, chapter] {
            desk.gather([ProjectMaterial(.book, for: item, bookID: book, by: desk.mac)], in: project.id)
        }
        XCTAssertEqual(desk.project(project.id)?.allMaterials.count, 2)
        XCTAssertEqual(desk.project(project.id)?.bookIDs, [book])
        desk.setDeleted(true, project.id)
        XCTAssertTrue(desk.projects.isEmpty)
        desk.setDeleted(false, project.id)
        XCTAssertEqual(desk.projects.count, 1)
    }

    /// An exported book is one that Humanist can open and read.
    func test_anExportedBookOpensInHumanist() throws {
        var project = WritingProject(title: "On Bridges", author: "A. Writer", by: "a")
        project.setForm(.book, by: "a")
        var texts: [UUID: [DraftBlock]] = [:]
        for title in ["Introduction", "Water", "Stone"] {
            texts[project.add(title, by: "a")] = [
                DraftBlock(.paragraph, [DraftSpan("Text."), .note([[DraftSpan("A note.")]])]),
            ]
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: file) }
        let manuscript = project.manuscript(texts: texts, unwritten: .leaveOut)
        // The second time over the first file.
        for _ in 0..<2 { try BookWriter.write(manuscript, to: file) }
        let book = try EPUBBook.open(epubURL: file)
        XCTAssertEqual(book.metadata.title, "On Bridges")
        XCTAssertEqual(book.spine.count, 5)
        let chapters = try EPUBTextReader.chapters(epubURL: file)
        XCTAssertTrue(chapters[3]?.contains("Chapter 1") == true)
    }
}
