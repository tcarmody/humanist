import WebKit
import XCTest
@testable import Humanist

@MainActor
final class HighlightColorTests: XCTestCase {

    func test_marksFromBeforeColorsAreYellow() throws {
        let json = """
        {"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "chapterIdx": 0,
         "selectedText": "one", "kind": "highlight", "createdAt": 0, "updatedAt": 0}
        """
        let mark = try JSONDecoder().decode(Annotation.self, from: Data(json.utf8))
        XCTAssertNil(mark.color)
        XCTAssertEqual(mark.shownColor, .yellow)
    }

    func test_colorIsStoredAsItsName() throws {
        let data = try JSONEncoder().encode([HighlightColor.green])
        XCTAssertEqual(String(data: data, encoding: .utf8), #"["green"]"#)
        XCTAssertEqual(try JSONDecoder().decode([HighlightColor].self, from: data), [.green])
    }

    func test_passageTextLeavesOutLineEnds() {
        func passage(_ text: String?, pdf: Bool) -> String? {
            Annotation(
                chapterIdx: 0, selectedText: text, kind: .highlight,
                pageRegions: pdf ? [] : nil
            ).passageText
        }
        XCTAssertEqual(
            passage("the great\r\nwhite whale, un-\nharmed\n \nand well-known", pdf: true),
            "the great white whale, unharmed and well-known"
        )
        XCTAssertEqual(
            passage("Call me\n      Ish\u{AD}mael.\n\n  Some years", pdf: false),
            "Call me Ishmael. Some years"
        )
        XCTAssertEqual(
            passage("the Investigations\n            , and\n             (which we", pdf: false),
            "the Investigations, and (which we"
        )
        XCTAssertNil(passage(" \n", pdf: true))
        XCTAssertNil(passage(nil, pdf: false))
    }

    /// Runs the EPUB reader's scripts on a real page.
    func test_epubPageShowsAndChangesColors() async throws {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        view.loadHTMLString(
            "<p id='hu-p-0-0'>The <i>white</i> whale</p>", baseURL: nil
        )
        let deadline = Date(timeIntervalSinceNow: 20)
        while try await view.evaluateJavaScript(
            "document.readyState === 'complete' && !!document.getElementById('hu-p-0-0')"
        ) as? Bool != true {
            guard Date() < deadline else { return XCTFail("The page didn't load") }
            try await Task.sleep(for: .milliseconds(50))
        }
        _ = try? await view.evaluateJavaScript(WebReaderPane.highlightStylesheetJS + "; true")

        func shown(_ mark: Annotation) async throws -> [String] {
            try await view.evaluateJavaScript("""
            Array.from(document.querySelectorAll('[data-annotation-id="\(mark.id.uuidString)"]'))
              .map(function(el) {
                return el.textContent + '|' + el.dataset.color + '|'
                  + (el.dataset.passage || '') + '|'
                  + getComputedStyle(el).backgroundColor;
              })
            """) as? [String] ?? []
        }

        let coordinator = WebReaderPane.Coordinator()
        var mark = Annotation(
            chapterIdx: 0, paragraphAnchorId: "hu-p-0-0", selectedText: "white whale",
            selectionRange: .init(startOffset: 4, endOffset: 15), kind: .highlight,
            color: .green
        )
        coordinator.pendingChapterHighlights = [mark]
        coordinator.restoreHighlights(view: view)
        let green = HighlightColor.green.css.background
        var now = try await shown(mark)
        XCTAssertEqual(now, ["white whale|green||\(green)"])

        mark.color = .purple
        mark.kind = .passage
        coordinator.pendingChapterHighlights = [mark]
        coordinator.repaintHighlights(removed: [], view: view)
        now = try await shown(mark)
        XCTAssertEqual(now, ["white whale|purple|1|\(HighlightColor.purple.css.background)"])

        coordinator.pendingChapterHighlights = []
        coordinator.repaintHighlights(removed: [mark.id], view: view)
        now = try await shown(mark)
        XCTAssertEqual(now, [])

        // A new highlight, as the reader makes one.
        _ = try await view.evaluateJavaScript("""
        getSelection().selectAllChildren(document.getElementById('hu-p-0-0')); true
        """)
        let id = UUID()
        let captured = expectation(description: "captured")
        coordinator.onHighlightCaptured = { captures in
            XCTAssertEqual(captures?.map(\.annotationId), [id])
            XCTAssertEqual(captures?.map(\.color), [.blue])
            captured.fulfill()
        }
        coordinator.captureHighlight(annotationId: id, color: .blue, view: view)
        await fulfillment(of: [captured], timeout: 20)
    }

    /// EPUBs made elsewhere have no `hu-p` ids. Their highlights must be
    /// back on the page when the chapter is opened again.
    func test_highlightWithoutParagraphIdsComesBack() async throws {
        let html = """
        <section><p>A whale. A <i>whale</i> again.</p>
        <p id='second'>Another one.</p></section>
        """
        let coordinator = WebReaderPane.Coordinator()
        let view = try await page(html)
        // From the second "whale" to "Another", over two paragraphs.
        _ = try await view.evaluateJavaScript("""
        getSelection().setBaseAndExtent(document.querySelector('i').firstChild, 0,
          document.getElementById('second').firstChild, 7); true
        """)
        var capture: WebReaderPane.HighlightCapture?
        let captured = expectation(description: "captured")
        coordinator.onHighlightCaptured = {
            capture = $0?.first
            captured.fulfill()
        }
        coordinator.captureHighlight(annotationId: UUID(), color: .blue, view: view)
        await fulfillment(of: [captured], timeout: 20)
        let made = try XCTUnwrap(capture)
        XCTAssertNil(made.paragraphAnchorId)
        let expected = ["whale again.", "Another"]
        let pieces = """
        Array.from(document.querySelectorAll('.hu-highlight')).map(e => e.textContent)
        """
        var shown = try await view.evaluateJavaScript(pieces) as? [String]
        XCTAssertEqual(shown, expected)

        let range = Annotation.TextRange(
            startOffset: try XCTUnwrap(made.startOffset),
            endOffset: try XCTUnwrap(made.endOffset)
        )
        // Highlights made before offsets were kept have only their text.
        for range in [range, nil] {
            let again = try await page(html)
            coordinator.pendingChapterHighlights = [Annotation(
                chapterIdx: 0, selectedText: made.text, selectionRange: range,
                kind: .highlight, color: .blue
            )]
            coordinator.restoreHighlights(view: again)
            shown = try await again.evaluateJavaScript(pieces) as? [String]
            XCTAssertEqual(shown, expected)
        }
    }

    /// The spacing of a book's source can change after it's highlighted.
    func test_highlightIsFoundWhenOnlySpacingChanged() async throws {
        let view = try await page("""
        <p id='hu-p-0-0'>In the <i>Investigations</i>, and in the
        <i>Investigations</i>, and more</p>
        """)
        let coordinator = WebReaderPane.Coordinator()
        let mark = Annotation(
            chapterIdx: 0, paragraphAnchorId: "hu-p-0-0",
            selectedText: "Investigations\n            , and more",
            selectionRange: .init(startOffset: 60, endOffset: 96),
            paragraphFingerprint: "00000000", kind: .highlight
        )
        coordinator.pendingChapterHighlights = [mark]
        coordinator.restoreHighlights(view: view)
        let shown = try await view.evaluateJavaScript("""
        Array.from(document.querySelectorAll('.hu-highlight'))
          .map(function(el) { return el.textContent; }).join('')
        """) as? String
        XCTAssertEqual(shown, "Investigations, and more")
    }

    private func page(_ html: String) async throws -> WKWebView {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 400))
        view.loadHTMLString(html, baseURL: nil)
        let deadline = Date(timeIntervalSinceNow: 20)
        while try await view.evaluateJavaScript(
            "document.readyState === 'complete' && !!document.querySelector('p')"
        ) as? Bool != true {
            guard Date() < deadline else { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
        return view
    }
}
