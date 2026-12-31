import Foundation
import XCTest
@testable import Writing

final class ProjectTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Writing-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func titles(_ project: WritingProject) -> [String] {
        project.itemsInOrder.map(\.title.value)
    }

    // MARK: - Outline

    func test_addingMovingAndDeleting() {
        var project = WritingProject(title: "Book", by: "a")
        let one = project.add("One", by: "a")
        let two = project.add("Two", by: "a")
        let inner = project.add("One and a half", under: one, by: "a")
        XCTAssertEqual(titles(project), ["One", "One and a half", "Two"])
        XCTAssertTrue(project.move(two, under: nil, at: 0, by: "a"))
        XCTAssertEqual(titles(project), ["Two", "One", "One and a half"])
        XCTAssertFalse(project.move(one, under: inner, by: "a"))
        XCTAssertTrue(project.move(two, under: one, at: 1, by: "a"))
        XCTAssertEqual(project.children(of: one).map(\.title.value), ["One and a half", "Two"])
        let gone = project.below(one)
        project.delete(one, by: "a")
        XCTAssertEqual(titles(project), [])
        project.restore(gone, by: "a")
        XCTAssertEqual(titles(project), ["One", "One and a half", "Two"])
    }

    func test_manyMovesToOneSpot() {
        var project = WritingProject(title: "Book", by: "a")
        project.add("First", by: "a")
        project.add("Last", by: "a")
        for number in 0..<200 { project.add("\(number)", at: 1, by: "a") }
        XCTAssertEqual(
            titles(project), ["First"] + (0..<200).reversed().map(String.init) + ["Last"]
        )
    }

    // MARK: - Two Macs

    func test_changesOnTwoMacsMerge() {
        var a = WritingProject(title: "Book", by: "a")
        let one = a.add("One", by: "a"), two = a.add("Two", by: "a")
        var b = a
        a.change(one) { $0.title.set("The First", by: "a") }
        b.change(one) { $0.synopsis.set("About reading", by: "b") }
        b.move(two, under: nil, at: 0, by: "b")
        a.add("Three", by: "a")
        var ab = a, ba = b
        ab.merge(b)
        ba.merge(a)
        XCTAssertEqual(ab, ba)
        XCTAssertEqual(titles(ab), ["Two", "The First", "Three"])
        XCTAssertEqual(ab.items[one]?.synopsis.value, "About reading")
    }

    func test_nothingIsHiddenByAMerge() {
        var a = WritingProject(title: "Book", by: "a")
        let one = a.add("One", by: "a"), two = a.add("Two", by: "a")
        var b = a
        // Each into the other.
        a.move(one, under: two, by: "a")
        b.move(two, under: one, by: "b")
        a.merge(b)
        XCTAssertEqual(Set(titles(a)), ["One", "Two"])
        // Added on one Mac under what the other deleted.
        var c = WritingProject(title: "Book", by: "a")
        let part = c.add("Part", by: "a")
        var d = c
        c.delete(part, by: "a")
        d.add("New chapter", under: part, by: "b")
        c.merge(d)
        XCTAssertEqual(titles(c), ["New chapter"])
    }

    private func sync(_ a: ProjectStore, _ b: ProjectStore) {
        let shared = folder.appendingPathComponent("shared")
        for store in [a, b, a, b] { _ = store.exchange(with: shared) }
    }

    func test_projectsAndTextsReachTheOtherMac() throws {
        let a = ProjectStore(directory: folder.appendingPathComponent("a"), mac: "a")
        let b = ProjectStore(directory: folder.appendingPathComponent("b"), mac: "b")
        var project = WritingProject(title: "Book", by: "a")
        let one = project.add("One", by: "a")
        try a.add(project, texts: [one: [.init(.paragraph, "Hello.")]])
        sync(a, b)
        XCTAssertEqual(b.projects(), [project])
        XCTAssertEqual(try b.text(of: one, in: project.id)?.blocks, [.init(.paragraph, "Hello.")])

        try b.save([.init(.paragraph, "Hello again.")], for: one, in: project.id, title: "One")
        try b.change(project.id) { $0.title.set("The Book", by: "b") }
        sync(a, b)
        XCTAssertEqual(a.projects().map(\.title.value), ["The Book"])
        XCTAssertEqual(try a.text(of: one, in: project.id)?.blocks.first?.text, "Hello again.")
        XCTAssertEqual(a.itemsWithOtherTexts(in: project.id), [])
        // Nothing more to do.
        let shared = folder.appendingPathComponent("shared")
        XCTAssertEqual(a.exchange(with: shared), [])
        XCTAssertEqual(b.exchange(with: shared), [])
    }

    func test_bothTextsAreKeptUntilOneIsChosen() throws {
        let a = ProjectStore(directory: folder.appendingPathComponent("a"), mac: "a")
        let b = ProjectStore(directory: folder.appendingPathComponent("b"), mac: "b")
        var project = WritingProject(title: "Book", by: "a")
        let one = project.add("One", by: "a")
        try a.add(project, texts: [one: [.init(.paragraph, "Start.")]])
        sync(a, b)
        try a.save([.init(.paragraph, "From a.")], for: one, in: project.id, title: "One")
        try b.save([.init(.paragraph, "From b.")], for: one, in: project.id, title: "One")
        sync(a, b)
        XCTAssertEqual(try a.text(of: one, in: project.id)?.blocks.first?.text, "From a.")
        XCTAssertEqual(try b.text(of: one, in: project.id)?.blocks.first?.text, "From b.")
        XCTAssertEqual(a.otherTexts(of: one, in: project.id)["b"]?.blocks.first?.text, "From b.")
        XCTAssertEqual(b.itemsWithOtherTexts(in: project.id), [one])

        try a.settle(on: [.init(.paragraph, "Both.")], for: one, in: project.id, title: "One")
        sync(a, b)
        for store in [a, b] {
            XCTAssertEqual(try store.text(of: one, in: project.id)?.blocks.first?.text, "Both.")
            XCTAssertEqual(store.itemsWithOtherTexts(in: project.id), [])
        }
    }

    func test_aDamagedFileIsLeftAlone() throws {
        let store = ProjectStore(directory: folder, mac: "a")
        let project = WritingProject(title: "Book", by: "a")
        try store.add(project)
        let file = folder.appendingPathComponent(project.id.uuidString)
            .appendingPathComponent("Outline.json")
        try Data("{".utf8).write(to: file)
        XCTAssertThrowsError(try store.change(project.id) { $0.title.set("New", by: "a") })
        XCTAssertEqual(try Data(contentsOf: file), Data("{".utf8))
    }

    // MARK: - Drafts

    private let blocks: [DraftBlock] = [
        .init(.paragraph, "Before it all."),
        .init(.heading(1), "One"), .init(.paragraph, "Text one."),
        .init(.heading(3), "One a"), .init(.paragraph, "Text a."),
        .init(.heading(1), "Two"), .init(.paragraph, "Text two."),
    ]

    func test_sectionsFromHeadings() {
        let sections = DraftSection.sections(of: blocks)
        XCTAssertEqual(sections, [
            DraftSection("Before it all.", [blocks[0]]),
            DraftSection("One", [blocks[2]], children: [DraftSection("One a", [blocks[4]])]),
            DraftSection("Two", [blocks[6]]),
        ])
        XCTAssertEqual(
            DraftSection.sections(of: blocks, depth: 1)[1].blocks, Array(blocks[2...4])
        )
        let (title, inner) = DraftSection.withoutTitle(
            [DraftSection("Book", children: [DraftSection("One")])]
        )
        XCTAssertEqual(title, "Book")
        XCTAssertEqual(inner, [DraftSection("One")])
    }

    func test_importAndExport() {
        var project = WritingProject(title: "Book", by: "a")
        let texts = project.add(
            DraftSection.sections(of: Array(blocks.dropFirst())), asSynopses: false, by: "a"
        )
        let plan = project.add("Three", synopsis: "To come.", by: "a")
        XCTAssertEqual(
            project.draft(texts: texts, unwritten: .leaveOut).map(\.text),
            ["One", "Text one.", "One a", "Text a.", "Two", "Text two."]
        )
        XCTAssertEqual(
            project.draft(of: plan, texts: texts, unwritten: .titleAndSynopsis).map(\.text),
            ["Three", "To come."]
        )
        var proposal = WritingProject(title: "Book", by: "a")
        XCTAssertEqual(proposal.add(
            DraftSection.sections(of: Array(blocks.dropFirst())), asSynopses: true, by: "a"
        ), [:])
        XCTAssertEqual(proposal.outline.first?.item.synopsis.value, "Text one.")
    }

    func test_materialsOfADeletedSectionGoToTheProject() {
        var project = WritingProject(title: "Book", by: "a")
        let one = project.add("One", by: "a"), book = UUID()
        project.add(ProjectMaterial(.book, for: one, bookID: book, title: "On Violence", by: "a"))
        XCTAssertEqual(project.materials(for: one).count, 1)
        project.delete(one, by: "a")
        XCTAssertEqual(project.materials(for: nil).count, 1)
        XCTAssertEqual(project.bookIDs, [book])
    }
}
