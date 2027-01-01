import AppKit
import WebKit
import Writing
import XCTest
@testable import Humanist

/// The editor in the Mac's own browser, with the files behind it. What keys
/// do is tested in Tools/writing-editor.
@MainActor
final class DraftEditorTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws { window = nil }

    private func makeDesk(mac: String = "test") -> WritingDesk {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("editor-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return WritingDesk(
            store: ProjectStore(directory: folder.appendingPathComponent("Writing"), mac: mac), sync: nil
        )
    }

    private func wait(
        _ what: String, seconds: Double = 20, file: StaticString = #filePath, line: UInt = #line,
        until isDone: () async throws -> Bool
    ) async throws {
        let end = Date(timeIntervalSinceNow: seconds)
        while try await !isDone() {
            guard Date() < end else { return XCTFail("Waited for: \(what)", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func ask(_ editor: DraftEditor, _ script: String) async throws -> Any? {
        try await editor.webView.callAsyncJavaScript("return \(script)", contentWorld: .page)
    }

    private func open(_ desk: WritingDesk, _ id: UUID) async throws -> DraftEditor {
        desk.open(id)
        let editor = desk.editor
        editor.webView.frame = NSRect(x: 0, y: 0, width: 700, height: 600)
        let window = NSWindow(
            contentRect: editor.webView.frame, styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = editor.webView
        self.window = window
        show(desk, id)
        try await wait("the page") { try await self.ask(editor, "!!window.draft?.view") as? Bool == true }
        return editor
    }

    private func show(_ desk: WritingDesk, _ id: UUID, part: UUID? = nil) {
        if let project = desk.project(id) { desk.editor.show(project, part: part, texts: desk.texts) }
    }

    func test_writingIsSavedAndTheOtherMacsTextComesIn() async throws {
        let desk = makeDesk()
        var project = WritingProject(title: "Book", by: desk.mac)
        let one = project.add("One", by: desk.mac), two = project.add("Two", under: one, by: desk.mac)
        let text = [
            DraftBlock(.paragraph, [
                DraftSpan("It’s "), DraftSpan("both", [.bold, .italic]), DraftSpan(" "),
                DraftSpan("caps", .smallCaps), .note([[DraftSpan("Ong, "), DraftSpan("Orality", .italic)], [DraftSpan("Two")]]),
            ]),
            DraftBlock(.listItem(isNumbered: true, level: 1), "Item"), DraftBlock(.quotation, "A\nB"),
        ]
        desk.add(project, texts: [one: text])
        let editor = try await open(desk, project.id)
        let words = DraftBlock(.paragraph, "New words.")
        editor.write(in: two)
        _ = try await ask(editor, "draft.view.dispatch(draft.view.state.tr.insertText('New words.'))")
        try await wait("the change") { desk.texts[two]?.blocks == [words] }
        XCTAssertTrue(desk.hasPending)
        try await wait("saving") { !desk.hasPending }
        XCTAssertEqual(try desk.store.text(of: two, in: project.id)?.blocks, [words])
        // What wasn't touched is the same, and changing it loses nothing.
        XCTAssertEqual(try desk.store.text(of: one, in: project.id)?.saves, ["test": 1])
        editor.write(in: one)
        _ = try await ask(editor, "draft.view.dispatch(draft.view.state.tr.insertText('!'))")
        try await wait("the change") { desk.texts[one]?.blocks != text }
        XCTAssertEqual(
            desk.texts[one]?.blocks, text.dropLast() + [DraftBlock(.quotation, "A\nB!")]
        )
        editor.perform("undo")
        try await wait("undo") { desk.texts[one]?.blocks == text }

        // Another Mac's words arrive, in the store and then in the page.
        desk.savePending()
        show(desk, project.id)
        let theirs = ProjectStore(directory: desk.store.directory, mac: "other")
        let more = [words, DraftBlock(.paragraph, "From elsewhere.")]
        try theirs.save(more, for: two, in: project.id, title: "Two")
        desk.reload()
        show(desk, project.id)
        try await wait("their text") {
            try await (self.ask(editor, "draft.view.dom.textContent") as? String)?.contains("elsewhere") == true
        }
        XCTAssertEqual(desk.texts[two]?.blocks, more)
        XCTAssertFalse(desk.hasPending)

        // And when something is typed here that didn't know of them, both
        // are kept.
        let latest = [DraftBlock(.paragraph, "Latest.")]
        try theirs.save(latest, for: two, in: project.id, title: "Two")
        editor.write(in: two)
        _ = try await ask(editor, "draft.view.dispatch(draft.view.state.tr.insertText(' Mine.'))")
        try await wait("saving") { desk.undecided == [two] }
        XCTAssertEqual(desk.texts[two]?.blocks.last?.text, "From elsewhere. Mine.")
        XCTAssertEqual(desk.otherTexts(of: two).map(\.text.blocks), [latest])
    }

    func test_titlesVersionsAndUndoInTheMenu() async throws {
        let desk = makeDesk()
        var project = WritingProject(title: "Book", by: desk.mac)
        let one = project.add("", by: desk.mac)
        let old = [DraftBlock(.paragraph, "Old text.")]
        desk.add(project, texts: [one: old])
        let editor = try await open(desk, project.id)
        editor.write(in: one)
        _ = try await ask(editor, "draft.view.dispatch(draft.view.state.tr.insertText('Name'))")
        try await wait("the title") { desk.project(project.id)?.items[one]?.title.value == "Name" }
        XCTAssertNil(desk.texts[one].flatMap { $0.blocks == old ? nil : $0 })
        try await wait("undo") { editor.webView.undoManager?.canUndo == true }
        XCTAssertEqual(editor.webView.undoManager?.undoMenuItemTitle, "Undo")
        let item = NSMenuItem(title: "Undo Move Section", action: Selector(("undo:")), keyEquivalent: "")
        XCTAssertTrue(editor.webView.validateUserInterfaceItem(item))
        XCTAssertEqual(item.title, "Undo")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "")
        XCTAssertFalse(editor.webView.validateUserInterfaceItem(redo))
        XCTAssertTrue(NSApplication.shared.sendAction(Selector(("undo:")), to: editor.webView, from: item))
        try await wait("undo") { desk.project(project.id)?.items[one]?.title.value == "" }

        let new = [DraftBlock(.paragraph, "New.")]
        desk.write(new, for: one, in: project.id, knowing: desk.texts[one]?.saves ?? [:])
        desk.savePending()
        let version = try XCTUnwrap(desk.versions(of: one).first)
        XCTAssertEqual(version.blocks, old)
        desk.restore(version, of: one)
        XCTAssertEqual(desk.texts[one]?.blocks, old)
        XCTAssertEqual(desk.versions(of: one).map(\.blocks), [new, old])
    }

    func test_outlineChangesAreUndoneAndRedone() {
        let desk = makeDesk()
        var project = WritingProject(title: "Book", by: desk.mac)
        let one = project.add("One", by: desk.mac)
        desk.add(project)
        let id = project.id, mac = desk.mac, undo = UndoManager()
        undo.groupsByEvent = false
        func isThere() -> Bool { desk.project(id)?.items[one]?.isDeleted.value == false }
        undo.beginUndoGrouping()
        desk.change(id) { $0.delete(one, by: mac) }
        desk.register("Delete Section", in: undo) { desk in
            desk.change(id) { $0.restore([one], by: mac) }
        } again: { desk in
            desk.change(id) { $0.delete(one, by: mac) }
        }
        undo.endUndoGrouping()
        XCTAssertFalse(isThere())
        for _ in 0..<2 {
            undo.undo()
            XCTAssertTrue(isThere())
            XCTAssertEqual(undo.redoActionName, "Delete Section")
            undo.redo()
            XCTAssertFalse(isThere())
        }
    }

    /// The page tells of a change a moment later, and the files get it a
    /// second after that.
    func test_quittingSavesTheLastWords() async throws {
        let desk = makeDesk()
        var project = WritingProject(title: "Book", by: desk.mac)
        let one = project.add("One", by: desk.mac)
        desk.add(project)
        let editor = try await open(desk, project.id)
        editor.write(in: one)
        _ = try await ask(editor, "draft.view.dispatch(draft.view.state.tr.insertText('First.'))")
        _ = try await ask(editor, "draft.view.dispatch(draft.view.state.tr.insertText(' Last.'))")
        let isSaved = await editor.finish()
        XCTAssertTrue(isSaved)
        XCTAssertEqual(
            try desk.store.text(of: one, in: project.id)?.blocks, [DraftBlock(.paragraph, "First. Last.")]
        )
    }

    func test_pastingFromTheClipboard() async throws {
        let desk = makeDesk()
        var project = WritingProject(title: "Book", by: desk.mac)
        let one = project.add("One", by: desk.mac)
        desk.add(project)
        let editor = try await open(desk, project.id)
        editor.write(in: one)
        // A clipboard of its own, so the user's is left alone.
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("""
            <p class=MsoNormal>Word<a style='mso-footnote-id:ftn1' href="#_ftn1" name="_ftnref1"><span>[1]</span></a></p>
            <div style='mso-element:footnote-list'><div style='mso-element:footnote' id=ftn1><p><a href="#_ftnref1" name="_ftn1">[1]</a> Note.</p></div></div>
            """, forType: .html)
        board.setString("Word[1]", forType: .string)
        editor.paste(from: board, isPlain: false)
        let pasted = [DraftBlock(.paragraph, [DraftSpan("Word"), .note([[DraftSpan("Note.")]])])]
        try await wait("pasting") { desk.texts[one]?.blocks == pasted }
        // TextEdit has only rich text.
        board.clearContents()
        let rich = NSMutableAttributedString(string: "Rich ")
        rich.append(NSAttributedString(string: "bold", attributes: [.font: NSFont.boldSystemFont(ofSize: 12)]))
        board.setData(rich.rtf(from: NSRange(location: 0, length: rich.length), documentAttributes: [:]), forType: .rtf)
        editor.paste(from: board, isPlain: false)
        let both = pasted[0].spans + [DraftSpan("Rich "), DraftSpan("bold", .bold)]
        try await wait("pasting") { desk.texts[one]?.blocks.map(\.spans) == [both] }
        // Paste and Match Style: an italic word is bold like the one before.
        board.clearContents()
        let italic = NSAttributedString(
            string: "est", attributes: [.font: NSFontManager.shared.convert(.systemFont(ofSize: 12), toHaveTrait: .italicFontMask)]
        )
        board.setData(italic.rtf(from: NSRange(location: 0, length: 3), documentAttributes: [:]), forType: .rtf)
        board.setString("est", forType: .string)
        editor.paste(from: board, isPlain: true)
        try await wait("pasting") {
            desk.texts[one]?.blocks.map(\.spans) == [both.dropLast() + [DraftSpan("boldest", .bold)]]
        }
    }

    func test_citing() async throws {
        let desk = makeDesk()
        var project = WritingProject(title: "Book", by: desk.mac)
        let one = project.add("One", by: desk.mac), two = project.add("Two", by: desk.mac)
        let ong = ProjectMaterial(
            .source, for: nil, quote: "Ong, Walter J. Orality and Literacy. London: Methuen, 1982.", by: desk.mac
        )
        project.add(ong)
        desk.add(project, texts: [one: [DraftBlock(.paragraph, "First.")], two: [DraftBlock(.paragraph, "Second.")]])
        let editor = try await open(desk, project.id)
        try await wait("the source") { desk.project(project.id)?.sources[ong.id] != nil }
        for (section, page) in [(one, "3"), (two, "5-6")] {
            editor.write(in: section)
            editor.cite(ong.id, pages: Citation.tidied(page))
            try await wait("the citation") { desk.cited[section]?.count == 1 }
        }
        func titles() async throws -> [String]? {
            try await ask(editor, "[...document.querySelectorAll('.note')].map(one => one.title)") as? [String]
        }
        let notes = try await titles()
        XCTAssertEqual(notes, [
            "Walter J. Ong, Orality and Literacy (London: Methuen, 1982), 3.", "Ong, Orality and Literacy, 5–6.",
        ])
        // The second section by itself has the short form too, and the whole
        // reference once the first is moved below it.
        show(desk, project.id, part: two)
        try await wait("one section") { try await titles() == ["Ong, Orality and Literacy, 5–6."] }
        desk.change(project.id) { $0.move(two, .up, by: desk.mac) }
        show(desk, project.id, part: two)
        try await wait("the whole reference") {
            try await titles() == ["Walter J. Ong, Orality and Literacy (London: Methuen, 1982), 5–6."]
        }
        desk.savePending()
        XCTAssertEqual(
            try desk.store.text(of: one, in: project.id)?.blocks.citations,
            [Citation(ong.id, pages: "3", text: "Ong, Orality and Literacy, 3")]
        )
        let changed = try XCTUnwrap(desk.project(project.id))
        XCTAssertEqual(changed.bibliography(of: desk.citations(in: project.id)).map(\.count), [2])
        XCTAssertEqual(CiteSheet.matching("literacy ong", in: CiteSheet.sources(of: changed)).map(\.id), [ong.id])
        XCTAssertTrue(CiteSheet.matching("hume", in: CiteSheet.sources(of: changed)).isEmpty)
    }

    /// A book of 100,000 words with 1,000 notes, in one page.
    func test_typingInALongBook() async throws {
        let desk = makeDesk()
        var project = WritingProject(title: "Book", by: desk.mac)
        var texts: [UUID: [DraftBlock]] = [:], last = UUID()
        let words = String(repeating: "reading the history of machines and voices ", count: 14)
        for number in 0..<50 {
            last = project.add("Section \(number)", by: desk.mac)
            texts[last] = (0..<20).map { _ in
                DraftBlock(.paragraph, [DraftSpan(words), .note([[DraftSpan("A note.")]]), DraftSpan(" End.")])
            }
        }
        desk.add(project, texts: texts)
        let start = Date()
        let editor = try await open(desk, project.id)
        let opened = Date().timeIntervalSince(start)
        editor.write(in: last)
        let times = try await editor.webView.callAsyncJavaScript("""
            const times = []
            for (let i = 0; i < 40; i++) {
              const start = performance.now()
              draft.view.dispatch(draft.view.state.tr.insertText("x"))
              draft.view.dom.getBoundingClientRect()
              times.push(performance.now() - start)
              await new Promise(done => setTimeout(done, 5))
            }
            return times.sort((a, b) => a - b)
            """, contentWorld: .page) as? [Double] ?? []
        print("TIME opening \(opened) s, a key \(times[20]) ms, slowest \(times[39]) ms")
        XCTAssertLessThan(times[20], 50)
        XCTAssertLessThan(opened, 10)
    }

    func test_changesBetweenVersions() {
        let parts = DraftChanges.parts(from: "One old word here.", to: "One new word here. More.")
        XCTAssertEqual(parts.map(\.1), ["One ", "old ", "new ", "word here. ", "More."])
        XCTAssertEqual(parts.map(\.0), [.same, .gone, .new, .same, .new])
        XCTAssertEqual(DraftPane.address(" x.org/a "), "https://x.org/a")
        XCTAssertEqual(DraftPane.address("a@x.org"), "mailto:a@x.org")
    }
}
