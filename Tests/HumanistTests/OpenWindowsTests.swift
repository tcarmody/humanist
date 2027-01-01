import XCTest
@testable import Humanist

final class OpenWindowsTests: XCTestCase {
    private let book = URL(fileURLWithPath: "/tmp/a.epub")
    private let paper = URL(fileURLWithPath: "/tmp/b.pdf")
    private let library = RememberedWindow(kind: .library)

    private func toOpen(
        _ last: [RememberedWindow], hasFiles: Bool = false, missing: [URL] = []
    ) -> [RememberedWindow] {
        RememberedWindow.toOpen(last, hasFiles: hasFiles) { !missing.contains($0) }
    }

    func testOpensTheLibraryWhenNothingWasOpen() {
        XCTAssertEqual(toOpen([]), [library])
    }

    func testOpensWhatWasOpenInTheSameOrder() {
        let last = [
            RememberedWindow(kind: .writing, frame: "1 2 3 4"),
            RememberedWindow(kind: .reader, file: book),
            RememberedWindow(kind: .original, file: paper),
        ]
        XCTAssertEqual(toOpen(last), last)
    }

    func testSkipsBooksThatAreGone() {
        let writing = RememberedWindow(kind: .writing)
        let reader = RememberedWindow(kind: .reader, file: book)
        XCTAssertEqual(toOpen([reader, writing], missing: [book]), [writing])
        XCTAssertEqual(toOpen([reader], missing: [book]), [library])
        XCTAssertEqual(toOpen([RememberedWindow(kind: .reader)]), [library])
    }

    func testOpensNothingTwice() {
        let reader = RememberedWindow(kind: .reader, file: book)
        let editor = RememberedWindow(kind: .editor, file: book)
        let again = RememberedWindow(kind: .reader, file: book, frame: "1 2 3 4")
        XCTAssertEqual(toOpen([reader, editor, again, library, library]), [reader, editor, library])
    }

    func testAFileFromFinderComesAlone() {
        XCTAssertEqual(toOpen([RememberedWindow(kind: .writing)], hasFiles: true), [])
        XCTAssertEqual(toOpen([], hasFiles: true), [])
    }

    func testWhatIsSavedIsTakenOnce() throws {
        let name = "OpenWindowsTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let windows = [
            RememberedWindow(kind: .original, file: paper, frame: "1 2 3 4"), library,
        ]
        RememberedWindow.save(windows, in: defaults)
        XCTAssertEqual(RememberedWindow.take(from: defaults), windows)
        XCTAssertEqual(RememberedWindow.take(from: defaults), [])
    }

    func testEveryWindowIsAScene() throws {
        let app = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appending(path: "Sources/Humanist/HumanistApp.swift"), encoding: .utf8
        )
        let ids = [
            RememberedWindow.Kind.notes: NotesWindowView.windowID,
            .papers: PapersWindowView.windowID, .writing: WritingWindowView.windowID,
        ]
        for kind in RememberedWindow.Kind.allCases {
            if let id = ids[kind] {
                XCTAssertEqual(kind.rawValue, id)
            } else {
                XCTAssertTrue(app.contains("id: \"\(kind.rawValue)\""), kind.rawValue)
            }
        }
    }

    func testSortsWhatIsDroppedOnTheLibrary() {
        func file(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/\(name)") }
        let drop = LibraryDrop(
            ["a.EPUB", "b.pdf", "c.docx", "d.md", "Folder", "e.jpg"].map(file),
            isFolder: { $0.lastPathComponent == "Folder" }
        )
        XCTAssertEqual(drop.books, [file("a.EPUB"), file("Folder")])
        XCTAssertEqual(drop.pdfs, [file("b.pdf")])
        XCTAssertEqual(drop.documents, [file("c.docx"), file("d.md")])
        XCTAssertTrue(LibraryDrop([file("e.jpg")]).isEmpty)
    }
}
