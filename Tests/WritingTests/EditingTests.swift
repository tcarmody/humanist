import Foundation
import XCTest
@testable import Writing

/// What the editor relies on when it saves with every pause.
final class EditingTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Editing-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func store(_ mac: String) -> ProjectStore {
        ProjectStore(directory: folder.appendingPathComponent(mac + "/Writing"), mac: mac)
    }

    private let text = [DraftBlock(.paragraph, "As it was.")]

    /// Any text comes back from the page's JSON and from the file as it was.
    func test_nothingIsLostOnTheWay() throws {
        var random = SystemRandomNumberGenerator()
        let pieces = [
            "word", " ", "  ", "\n", "\t", " & <b>", "]]>", "“It’s”", "é", "\u{00A0}", "𝒜", "語", "?>", "> ", "\"",
        ]
        func spans(notes: Bool) -> [DraftSpan] {
            DraftSpan.joined((0..<Int.random(in: 0...6, using: &random)).map { _ in
                if notes, Int.random(in: 0..<6, using: &random) == 0 {
                    return .note((0..<Int.random(in: 1...2, using: &random)).map { _ in spans(notes: false) })
                }
                let text = (0..<Int.random(in: 1...3, using: &random))
                    .map { _ in pieces.randomElement(using: &random)! }.joined()
                return DraftSpan(
                    text, Bool.random(using: &random) ? [] : .init(rawValue: Int.random(in: 0..<128, using: &random)),
                    link: Int.random(in: 0..<8, using: &random) == 0 ? "https://x.org/?a=1&b=\"2\"" : nil
                )
            })
        }
        let kinds: [DraftBlock.Kind] = [
            .paragraph, .paragraph, .heading(1), .heading(4), .quotation,
            .listItem(isNumbered: false, level: 0), .listItem(isNumbered: true, level: 2),
        ]
        for _ in 0..<300 {
            let blocks = (0..<Int.random(in: 1...5, using: &random)).map { _ in
                DraftBlock(kinds.randomElement(using: &random)!, spans(notes: true))
            }
            XCTAssertEqual(try DraftJSON.decode(DraftJSON.encode(blocks)), blocks)
            let page = SectionText(blocks, saves: ["a": 2]).page(title: "T")
            XCTAssertEqual(try SectionText(page: page), SectionText(blocks, saves: ["a": 2]))
        }
    }

    /// The other Mac's text arrives while something typed here isn't saved.
    func test_savingOverATextThatJustArrivedKeepsBoth() throws {
        let a = store("a"), b = store("b"), shared = folder.appendingPathComponent("shared")
        var project = WritingProject(title: "Book", by: "a")
        let one = project.add("One", by: "a")
        try a.add(project, texts: [one: text])
        _ = a.exchange(with: shared)
        _ = b.exchange(with: shared)
        let seen = try XCTUnwrap(a.text(of: one, in: project.id))
        let theirs = [DraftBlock(.paragraph, "Theirs.")], ours = [DraftBlock(.paragraph, "Ours.")]
        try b.save(theirs, for: one, in: project.id, title: "One")
        _ = b.exchange(with: shared)
        XCTAssertEqual(a.exchange(with: shared), [project.id])
        XCTAssertEqual(try a.text(of: one, in: project.id)?.blocks, theirs)
        let saved = try a.save(ours, for: one, in: project.id, title: "One", knowing: seen.saves)
        XCTAssertEqual(saved.blocks, ours)
        XCTAssertEqual(a.otherTexts(of: one, in: project.id).mapValues(\.blocks), ["b": theirs])
        // Writing on doesn't settle it, here or there.
        let more = ours + text
        try a.save(more, for: one, in: project.id, title: "One", knowing: saved.saves)
        for store in [a, b, a, b] { _ = store.exchange(with: shared) }
        XCTAssertEqual(a.itemsWithOtherTexts(in: project.id), [one])
        XCTAssertEqual(b.otherTexts(of: one, in: project.id).mapValues(\.blocks), ["a": more])
        try a.settle(on: more, for: one, in: project.id, title: "One")
        for store in [a, b] { _ = store.exchange(with: shared) }
        XCTAssertEqual(try b.text(of: one, in: project.id)?.blocks, more)
        XCTAssertEqual(b.itemsWithOtherTexts(in: project.id), [])
    }

    func test_earlierVersions() throws {
        let a = store("a"), b = store("b"), shared = folder.appendingPathComponent("shared")
        var project = WritingProject(title: "Book", by: "a")
        let one = project.add("One", by: "a")
        try a.add(project, texts: [one: text])
        XCTAssertEqual(a.versions(of: one, in: project.id), [])
        func save(_ words: Int) throws {
            try a.save(
                [DraftBlock(.paragraph, String(repeating: "word ", count: words))],
                for: one, in: project.id, title: "One"
            )
        }
        try save(50)
        XCTAssertEqual(a.versions(of: one, in: project.id).map(\.blocks), [text])
        // Small changes on the same day aren't kept, a large deletion is.
        try save(45)
        XCTAssertEqual(a.versions(of: one, in: project.id).count, 1)
        try save(2)
        XCTAssertEqual(a.versions(of: one, in: project.id).first?.blocks.wordCount, 45)
        try a.keep(text, name: "Sent <to> Ann", of: one, in: project.id)
        let versions = a.versions(of: one, in: project.id)
        XCTAssertEqual(versions.map(\.isAutomatic), [false, true, true])
        XCTAssertEqual(versions.first?.name, "Sent <to> Ann")
        _ = a.exchange(with: shared)
        _ = b.exchange(with: shared)
        XCTAssertEqual(b.versions(of: one, in: project.id), versions)
    }

    func test_dailyBackups() throws {
        let a = store("a")
        var project = WritingProject(title: "Book", by: "a")
        let one = project.add("One", by: "a")
        try a.add(project, texts: [one: text])
        XCTAssertEqual(a.backups(of: project.id), [])
        try a.save([], for: one, in: project.id, title: "One")
        try a.change(project.id) { $0.delete(one, by: "a") }
        let day = try XCTUnwrap(a.backups(of: project.id).first)
        XCTAssertEqual(a.projects().count, 1)
        let copy = try a.openBackup(day, of: project.id) { "\($0) (\(day))" }
        XCTAssertEqual(a.project(copy)?.title.value, "Book (\(day))")
        XCTAssertEqual(a.project(copy)?.itemsInOrder.map(\.title.value), ["One"])
        XCTAssertEqual(try a.text(of: one, in: copy)?.blocks, text)
        XCTAssertEqual(a.project(project.id)?.itemsInOrder.count, 0)
        for days in 1...4 {
            try a.backUp(project.id, now: Date(timeIntervalSinceNow: Double(days) * 86_400), keeping: 3)
        }
        XCTAssertEqual(a.backups(of: project.id).count, 3)
        XCTAssertFalse(a.backups(of: project.id).contains(day))
    }
}
