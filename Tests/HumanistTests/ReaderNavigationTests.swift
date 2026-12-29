import Document
import AppKit
import EPUB
import LibraryIndexing
import SwiftUI
import WebKit
import XCTest
@testable import Humanist

/// Links, Back, note pop-ups and find in the EPUB reader.
@MainActor
final class ReaderNavigationTests: XCTestCase {

    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderNavigationTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    private func model() async throws -> ReaderViewModel {
        let url = folder.appendingPathComponent("book.epub")
        func chapter(_ title: String, _ text: String) -> Chapter {
            Chapter(title: title, blocks: [
                .heading(level: 1, runs: [InlineRun(title)]), .paragraph(runs: [InlineRun(text)]),
            ])
        }
        try EPUBBuilder().write(
            book: Book(title: "Book", author: UUID().uuidString, language: .en, chapters: [
                chapter("One", "A whale."), chapter("Two", "Nothing here."),
                chapter("Three", "Whale after whale."),
            ]),
            to: url
        )
        let model = ReaderViewModel(epubURL: url)
        for _ in 0..<500 where model.contentHash == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(model.contentHash)
        try await Task.sleep(for: .milliseconds(300))
        return model
    }

    private func url(_ model: ReaderViewModel, chapter: Int, fragment: String? = nil) throws -> URL {
        let book = try XCTUnwrap(model.book)
        let file = book.absoluteURL(for: try XCTUnwrap(book.resourcesByID[book.spine[chapter]]))
        return URL(string: file.absoluteString + (fragment.map { "#\($0)" } ?? ""))!
    }

    // MARK: - Links and Back

    func test_a_link_changes_the_chapter_and_back_returns() async throws {
        let model = try await model()
        XCTAssertFalse(model.canGoBack)
        model.didReportScrollFraction(0.4)
        XCTAssertEqual(model.follow(try url(model, chapter: 2, fragment: "hu-p-2-0")), .opened)
        XCTAssertEqual(model.spineIndex, 2)
        XCTAssertEqual(model.pendingScrollAnchor?.elementID, "hu-p-2-0")
        XCTAssertEqual(model.follow(try url(model, chapter: 1)), .opened)
        XCTAssertEqual(model.spineIndex, 1)

        model.goBack()
        XCTAssertEqual(model.spineIndex, 2)
        model.goBack()
        XCTAssertEqual(model.spineIndex, 0)
        XCTAssertEqual(model.pendingScrollFraction?.fraction, 0.4)
        XCTAssertNil(model.pendingScrollAnchor)
        XCTAssertFalse(model.canGoBack)
    }

    func test_links_out_of_the_book() async throws {
        let model = try await model()
        let web = URL(string: "https://example.com/a")!
        XCTAssertEqual(model.follow(web), .web(web))
        XCTAssertEqual(model.follow(URL(fileURLWithPath: "/etc/hosts")), .unavailable)
        XCTAssertEqual(model.follow(URL(string: "javascript:alert(1)")!), .unavailable)
        XCTAssertEqual(model.spineIndex, 0)
        XCTAssertFalse(model.canGoBack)
    }

    /// WebKit only calls the method if its signature is exactly right, and
    /// a mistake is no more than a warning.
    func test_webkit_asks_the_app_before_leaving_a_page() {
        let selector = NSSelectorFromString(
            "webView:decidePolicyForNavigationAction:decisionHandler:"
        )
        XCTAssertTrue(WebReaderPane.Coordinator().responds(to: selector))
    }

    /// The reader starts on chapter 1 and then goes to the saved place, so
    /// WebKit asks about chapter 1 when it is no longer wanted.
    func test_a_book_reopens_in_the_chapter_it_was_left_in() async throws {
        let model = try await model()
        model.nextChapter()
        try await Task.sleep(for: .milliseconds(500))

        let host = NSHostingView(rootView: ReaderView(epubURL: model.epubURL))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 900, height: 700),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.contentView = nil; window.close() }
        func webView(in view: NSView) -> WKWebView? {
            view as? WKWebView ?? view.subviews.lazy.compactMap(webView).first
        }
        func text() async -> String {
            host.layoutSubtreeIfNeeded()
            guard let page = webView(in: host) else { return "" }
            return (try? await page.evaluateJavaScript("document.body.textContent")) as? String ?? ""
        }
        for _ in 0..<200 {
            if await text().contains("Nothing here.") { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        // It stays there.
        for _ in 0..<10 {
            try await Task.sleep(for: .milliseconds(100))
            let shown = await text()
            XCTAssertTrue(shown.contains("Nothing here."), shown)
        }
    }

    // MARK: - Find

    private func search(_ model: ReaderViewModel, _ query: String) async throws {
        model.find(query)
        for _ in 0..<200 where model.isFinding { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.isFinding)
    }

    /// What the page does with a request.
    private func answer(_ model: ReaderViewModel, _ index: Int?) throws {
        model.didShowFind(try XCTUnwrap(model.findRequest).nonce, match: index)
    }

    func test_find_goes_through_the_whole_book() async throws {
        let model = try await model()
        try await search(model, "WHALE")
        XCTAssertEqual(model.findResults?.counts, [1, 0, 2])
        XCTAssertEqual(model.findRequest?.target, .from(0))
        try answer(model, 0)
        XCTAssertEqual(model.findResults?.currentNumber, 1)

        model.findNext()
        XCTAssertEqual(model.spineIndex, 2)
        XCTAssertEqual(model.findRequest?.target, .match(0))
        try answer(model, 0)
        model.findNext()
        try answer(model, 1)
        XCTAssertEqual(model.findResults?.currentNumber, 3)

        // Round to the start, and back round again.
        model.findNext()
        XCTAssertEqual(model.spineIndex, 0)
        try answer(model, 0)
        model.findPrevious()
        XCTAssertEqual(model.spineIndex, 2)
        XCTAssertEqual(model.findRequest?.target, .match(1))

        // One step back undoes the whole search.
        model.endFind()
        XCTAssertNil(model.findResults)
        XCTAssertEqual(model.placesBefore.count, 1)
        model.goBack()
        XCTAssertEqual(model.spineIndex, 0)
    }

    func test_find_starts_where_the_user_is() async throws {
        let model = try await model()
        model.nextChapter()
        try await search(model, "whale")
        XCTAssertEqual(model.spineIndex, 2)
        try await search(model, "nothing")
        XCTAssertEqual(model.spineIndex, 1)
        try answer(model, nil)
        XCTAssertEqual(model.findRequest?.target, .match(0))
        try await search(model, "absent")
        XCTAssertEqual(model.findResults?.total, 0)
        XCTAssertFalse(model.hasFindMatches)
    }

    // MARK: - On a page

    private final class Messages: NSObject, WKScriptMessageHandler {
        var links: [[String: Any]] = []
        func userContentController(
            _ controller: WKUserContentController, didReceive message: WKScriptMessage
        ) {
            guard let body = message.body as? [String: Any],
                  body["type"] as? String == "link" else { return }
            links.append(body)
        }
    }
    private let messages = Messages()

    private func page(_ body: String) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(messages, name: "reader")
        let view = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 500, height: 400), configuration: configuration
        )
        let file = folder.appendingPathComponent("page.xhtml")
        try xhtml(body).write(to: file, atomically: true, encoding: .utf8)
        view.loadFileURL(file, allowingReadAccessTo: folder)
        let deadline = Date(timeIntervalSinceNow: 20)
        while try await view.evaluateJavaScript(
            "document.readyState === 'complete' && !!document.querySelector('p')"
        ) as? Bool != true {
            guard Date() < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
        for script in [
            WebReaderPane.paginationBridgeJS, ReaderPageScripts.scrolling,
            ReaderPageScripts.links, ReaderPageScripts.find,
        ] {
            _ = try await view.evaluateJavaScript(script + "; true")
        }
        return view
    }

    private func xhtml(_ body: String) -> String {
        "<?xml version=\"1.0\"?><html xmlns=\"http://www.w3.org/1999/xhtml\" xmlns:epub=\"http://www.idpf.org/2007/ops\"><head><title>whale</title></head><body>\(body)</body></html>"
    }

    /// The count in the find bar and the marks on the page have to agree.
    func test_the_page_finds_what_the_count_says() async throws {
        let body = """
        <h1>Whale</h1><p>The w<em>ha</em>le’s caf\u{e9}, wha\u{AD}le&#160;
          whale<br/>whale <!-- whale --></p><ul><li>wha</li><li>le</li></ul>
        <script>var whale;</script><table><tr><td>μῆνιν</td><td>ﬁne ½ “x”</td></tr></table>
        """
        let view = try await page(body)
        let finder = BookFinder(chapters: [xhtml(body)])
        for query in ["whale", "WHALE'S CAFE", "whale whale", "wha le", "μηνιν", "fine", "\"x\"", "e", " "] {
            let needle = BookFinder.needle(query)
            let literal = String(decoding: try JSONEncoder().encode(needle), as: UTF8.self)
            let marked = try await view.evaluateJavaScript("""
            humanistFind.show(\(literal), 0, null);
            CSS.highlights.has('hu-search') ? CSS.highlights.get('hu-search').size : 0
            """) as? Int
            XCTAssertEqual(marked, finder.counts(of: needle)[0], query)
        }
    }

    func test_a_note_opens_over_the_page() async throws {
        let body = """
        <p>Text<a id="mark" epub:type="noteref" href="#n1">1</a> and
        <sup><a id="plain" href="notes.xhtml#n2">2</a></sup> <a id="link" href="b.xhtml">more</a></p>
        <aside epub:type="footnote" id="n1"><p>1 The <em>note</em>.</p></aside>
        """
        let view = try await page(body)
        func click(_ id: String) async throws -> [String: Any]? {
            messages.links = []
            _ = try await view.evaluateJavaScript(
                "document.getElementById('\(id)').click(); true"
            )
            for _ in 0..<100 where messages.links.isEmpty {
                try await Task.sleep(for: .milliseconds(20))
            }
            return messages.links.last
        }
        let link = try await click("link")
        XCTAssertEqual(link?["note"] as? Bool, false)
        XCTAssertEqual((link?["url"] as? String)?.hasSuffix("/b.xhtml"), true)
        let plain = try await click("plain")
        XCTAssertEqual(plain?["note"] as? Bool, true)
        let mark = try await click("mark")
        XCTAssertEqual(mark?["note"] as? Bool, true)

        let text = String(decoding: try JSONEncoder().encode(xhtml(body)), as: UTF8.self)
        let shown = try await view.evaluateJavaScript("""
        humanistNote.show(\(text), 'n1', 'file:///x.xhtml#n1')
          ? document.getElementById('humanist-note').shadowRoot.querySelector('.box').textContent : ''
        """) as? String
        XCTAssertEqual(shown, "1 The note.Go to Note")
        let missing = try await view.evaluateJavaScript("humanistNote.show(\(text), 'n9', 'file:///x')") as? Bool
        XCTAssertEqual(missing, false)
        let raised = try await view.evaluateJavaScript(
            "getComputedStyle(document.getElementById('mark')).verticalAlign"
        ) as? String
        XCTAssertEqual(raised, "super")
    }

    func test_later_pages_show_their_text_in_page_view() async throws {
        let view = try await page((0..<60).map {
            "<p id=\"p\($0)\">Paragraph \($0) is long enough to take more than one line in this small window.</p>"
        }.joined())
        _ = try await view.evaluateJavaScript("humanistPagination.enter(); true")
        try await Task.sleep(for: .milliseconds(300))
        let place = try await view.evaluateJavaScript("""
        document.body.style.setProperty('transition', 'none', 'important');
        humanistPlace.reveal(document.getElementById('p55'));
        var r = document.getElementById('p55').getBoundingClientRect();
        [r.left, r.right, humanistPagination.page(), getComputedStyle(document.body).overflowX]
        """) as? [Any]
        let left = try XCTUnwrap(place?[0] as? Double)
        XCTAssertGreaterThanOrEqual(left, 0)
        XCTAssertLessThanOrEqual(try XCTUnwrap(place?[1] as? Double), 500)
        XCTAssertGreaterThan(try XCTUnwrap(place?[2] as? Int), 1)
        XCTAssertEqual(place?[3] as? String, "visible")
    }
}
