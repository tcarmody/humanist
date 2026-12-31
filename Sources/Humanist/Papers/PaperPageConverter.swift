import EPUB
import Foundation
import LibraryIndexing
import WebKit

/// Turns arXiv's web version of a paper into an EPUB.
@MainActor
enum PaperPageConverter {

    struct Paper: Decodable, Sendable {
        struct Chapter: Decodable, Sendable {
            struct Section: Decodable, Sendable { var title: String, id: String }
            var file: String
            var kind: String
            var title: String
            var sections: [Section]
            var hasMath: Bool
            var hasDrawing: Bool
            var body: String
        }
        struct Image: Decodable, Sendable { var url: String, name: String }
        var title: String
        var language: String
        var chapters: [Chapter]
        var images: [Image]
    }

    /// Nil when the page doesn't hold a paper.
    static func paper(
        from html: String, at url: URL, listed: ListedPaper
    ) async throws -> Paper? {
        let view = WKWebView(frame: .zero)
        let loading = PageLoad()
        view.navigationDelegate = loading
        view.loadHTMLString("<!DOCTYPE html><title>Paper</title>", baseURL: nil)
        try await loading.finished()
        _ = try await view.evaluateJavaScript(PaperPageScript.source + "; true")
        let result = try await view.callAsyncJavaScript(
            "return JSON.stringify(humanistPaper(html, options))",
            arguments: [
                "html": html,
                "options": [
                    "url": url.absoluteString, "title": listed.title,
                    "source": "From arXiv\u{2019}s web version of the paper:",
                    "link": listed.link.absoluteString,
                ],
            ],
            in: nil, contentWorld: .page
        )
        guard let text = result as? String, text != "null" else { return nil }
        return try JSONDecoder().decode(Paper.self, from: Data(text.utf8))
    }

    /// Writes `paper` with the pictures that could be fetched. The others
    /// are replaced with a line that says so.
    nonisolated static func write(
        _ paper: Paper, images: [PaperEPUBWriter.Image], listed: ListedPaper, to file: URL
    ) throws {
        let images = images.filter { $0.mediaType != nil }
        let have = Set(images.map(\.name))
        let missing = paper.images.map(\.name).filter { !have.contains($0) }
        let chapters = paper.chapters.enumerated().map { index, chapter in
            var body = chapter.body
            for name in missing {
                body = body.replacingOccurrences(
                    of: "<img\\b[^>]*src=\"\\.\\./images/"
                        + NSRegularExpression.escapedPattern(for: name)
                        + "\"[^>]*>(?:</img>)?",
                    with: "<span class=\"missing\">[This picture couldn\u{2019}t be downloaded]</span>",
                    options: .regularExpression
                )
            }
            // The ids that highlights and citations point to.
            body = ParagraphAnchorInjector.inject(xhtml: body, chapterIndex: index).xhtml
            return PaperEPUBWriter.Chapter(
                fileName: chapter.file,
                title: index == 0 ? listed.title
                    : chapter.title.isEmpty ? "Part \(index)" : chapter.title,
                sections: chapter.sections.map { ($0.title, $0.id) },
                body: body, hasMath: chapter.hasMath, hasDrawing: chapter.hasDrawing
            )
        }
        try PaperEPUBWriter(
            title: listed.title, authors: listed.authors, language: paper.language,
            published: listed.published.map { PaperDate.day($0) }, publisher: "arXiv",
            source: listed.link
        ).write(chapters: chapters, images: images, to: file)
    }

    /// Waits for a page to load.
    private final class PageLoad: NSObject, WKNavigationDelegate {
        private var result: Result<Void, any Error>?
        private var waiting: CheckedContinuation<Void, any Error>?

        func finished() async throws {
            if let result { return try result.get() }
            try await withCheckedThrowingContinuation { waiting = $0 }
        }

        private func finish(_ result: Result<Void, any Error>) {
            guard self.result == nil else { return }
            self.result = result
            waiting?.resume(with: result)
            waiting = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            finish(.success(()))
        }

        func webView(
            _ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error
        ) { finish(.failure(error)) }

        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: any Error
        ) { finish(.failure(error)) }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            finish(.failure(PaperError("The paper couldn\u{2019}t be converted.")))
        }
    }
}
