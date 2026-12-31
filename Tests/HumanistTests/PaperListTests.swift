import Foundation
import XCTest
@testable import Humanist

/// The lists of papers. Everything here is made up, in the form the real
/// lists had on 2026-12-31.
final class PaperListTests: XCTestCase {

    static let huggingFace = """
    [{"paper": {"id": "2612.00001", "title": "Few  votes", "summary": "One.\\nTwo.",
       "upvotes": 3, "publishedAt": "2026-12-28T00:00:00.000Z",
       "authors": [{"_id": "x", "name": "Ann Author"}, {"name": "Bob Writer"}]}},
     {"paper": {"title": "No id"}},
     {"paper": {"id": "2612.00002", "title": "Many votes", "upvotes": 40, "authors": []},
      "summary": "From outside."}]
    """

    static let weekly = """
    # AI Papers of the Week

    ## Top AI Papers of the Week (December 21 - December 27) - 2026
    | **Paper**  | **Links** |
    | ------------- | ------------- |
    | 1) **Short Name** - What it is | and why. <br>● **Point**: a [link](https://x.org). <br>● Another | [Paper](https://academy.dair.ai/papers/short-name-2612.00001), [Tweet](https://x.com/a/1234.56789) |
    | 2) **Elsewhere** - On a blog. | [Paper](https://example.com/blog/2026) |

    ## Top AI Papers of the Week (December 14 - December 20) - 2026
    | **Paper**  | **Links** |
    | ------------- | ------------- |
    | 1) **Older** - Text. | [Paper](https://arxiv.org/abs/2612.00003v2) , [Tweet](https://x.com/b) |
    """

    static let arXiv = """
    <?xml version="1.0" encoding="UTF-8"?>
    <feed xmlns="http://www.w3.org/2005/Atom"><title>Query</title>
    <entry><id>http://arxiv.org/abs/2612.00001v1</id>
      <title>The Full
      Title</title><summary> The abstract. </summary>
      <published>2026-12-20T10:00:00Z</published>
      <author><name>Ann Author</name></author><author><name>Bob Writer</name></author></entry>
    <entry><id>http://arxiv.org/abs/2612.00003v2</id><title>Older in Full</title>
      <author><name>Cy Third</name></author></entry></feed>
    """

    func test_huggingFaceIsSortedByVotes() throws {
        let papers = try HuggingFacePapers.papers(in: Data(Self.huggingFace.utf8))
        XCTAssertEqual(papers.map(\.title), ["Many votes", "Few votes"])
        XCTAssertEqual(papers[0].abstract, "From outside.")
        XCTAssertEqual(papers[1].authors, ["Ann Author", "Bob Writer"])
        XCTAssertEqual(papers[1].abstract, "One. Two.")
        XCTAssertEqual(papers[1].link.absoluteString, "https://arxiv.org/abs/2612.00001")
        XCTAssertEqual(papers[1].published.map { PaperDate.day($0) }, "2026-12-28")
        XCTAssertEqual(try HuggingFacePapers.papers(in: Data("[]".utf8)), [])
        XCTAssertThrowsError(try HuggingFacePapers.papers(in: Data("{}".utf8)))
        XCTAssertThrowsError(try HuggingFacePapers.papers(in: Data(#"[{"a": 1}]"#.utf8)))
    }

    func test_weeklyTables() throws {
        let weeks = try WeeklyPapers.weeks(in: Self.weekly, year: 2026, limit: 4)
        XCTAssertEqual(weeks.map(\.name), [
            "December 21 \u{2013} December 27, 2026", "December 14 \u{2013} December 20, 2026",
        ])
        let first = weeks[0].papers
        XCTAssertEqual(first.map(\.title), ["Short Name", "Elsewhere"])
        XCTAssertEqual(first.map(\.arxivID), ["2612.00001", nil])
        XCTAssertEqual(first[0].note, "What it is | and why.\nPoint: a link.\nAnother")
        XCTAssertEqual(first[1].link.absoluteString, "https://example.com/blog/2026")
        XCTAssertEqual(weeks[1].papers.map(\.arxivID), ["2612.00003"])
        XCTAssertEqual(
            try WeeklyPapers.weeks(in: Self.weekly, year: 2026, limit: 1).count, 1
        )
        XCTAssertThrowsError(try WeeklyPapers.weeks(in: "# New layout", year: 2026, limit: 4))
    }

    func test_arXivDetails() throws {
        let papers = try ArXivDetails.papers(in: Data(Self.arXiv.utf8))
        XCTAssertEqual(papers.count, 2)
        XCTAssertEqual(papers["2612.00001"]?.title, "The Full Title")
        XCTAssertEqual(papers["2612.00001"]?.authors, ["Ann Author", "Bob Writer"])
        XCTAssertEqual(papers["2612.00001"]?.abstract, "The abstract.")
        XCTAssertThrowsError(try ArXivDetails.papers(in: Data("<html/>".utf8)))
    }

    func test_arXivNumbers() {
        XCTAssertEqual(ArXivID.find(in: "https://arxiv.org/abs/2612.31936v2"), "2612.31936")
        XCTAssertEqual(ArXivID.find(in: "a-paper-2612.31936"), "2612.31936")
        XCTAssertNil(ArXivID.find(in: "https://x.org/12345.123456"))
    }

    /// Both lists as the window has them, with the new year's weekly file
    /// not there yet.
    @MainActor
    func test_listsAreFetchedCompletedAndKept() async throws {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("Papers-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let web = FakeWeb { url in
            let text = url.absoluteString
            if text.contains("daily_papers") {
                if text.contains("2027-01-02") { return (400, Data()) }
                let isFull = text.contains("2026-12-30")
                return (200, Data((isFull ? Self.huggingFace : "[]").utf8))
            }
            if text.hasSuffix("years/2026.md") { return (200, Data(Self.weekly.utf8)) }
            if text.contains("export.arxiv.org") { return (200, Data(Self.arXiv.utf8)) }
            return (404, Data())
        }
        defer { web.stop() }
        let downloader = PaperDownloader(session: web.session, pause: .zero, picturePause: .zero)
        let now = try XCTUnwrap(PaperDate.date("2027-01-02")).addingTimeInterval(3600)
        let lists = PaperLists(file: file, downloader: downloader)
        await lists.checkIfOld(now: now)

        XCTAssertEqual(lists.problems, [:])
        XCTAssertEqual(lists.groups(.huggingFace).map(\.id), ["2026-12-30"])
        XCTAssertEqual(
            lists.groups(.weekly)[0].papers.map(\.title), ["Few votes", "Elsewhere"],
            "The other list knew this title already."
        )
        XCTAssertEqual(lists.groups(.weekly)[1].papers[0].title, "Older in Full")
        XCTAssertTrue(lists.ids(on: .weekly).contains("2612.00001"))

        let asked = web.requests.count
        let again = PaperLists(file: file, downloader: downloader)
        XCTAssertEqual(again.groups(.weekly), lists.groups(.weekly))
        await again.checkIfOld(now: now.addingTimeInterval(60))
        XCTAssertEqual(web.requests.count, asked, "Checked a minute ago.")
    }
}

/// Answers requests without a network.
final class FakeWeb: @unchecked Sendable {
    typealias Answer = @Sendable (URL) -> (status: Int, data: Data)

    let session: URLSession
    private let id = UUID().uuidString
    private static let lock = NSLock()
    nonisolated(unsafe) private static var webs: [String: Answer] = [:]
    nonisolated(unsafe) private static var asked: [String: [URL]] = [:]

    init(_ answer: @escaping Answer) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Handler.self]
        configuration.httpAdditionalHeaders = ["X-Fake-Web": id]
        session = URLSession(configuration: configuration)
        let id = id
        Self.lock.withLock { Self.webs[id] = answer }
    }

    var requests: [URL] { Self.lock.withLock { Self.asked[id] ?? [] } }

    func stop() {
        session.invalidateAndCancel()
        Self.lock.withLock { Self.webs[id] = nil; Self.asked[id] = nil }
    }

    private final class Handler: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        override func startLoading() {
            let id = request.value(forHTTPHeaderField: "X-Fake-Web") ?? ""
            let url = request.url!
            let answer = FakeWeb.lock.withLock {
                FakeWeb.asked[id, default: []].append(url)
                return FakeWeb.webs[id]
            }
            guard let (status, data) = answer?(url) else {
                client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
                return
            }
            let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil, headerFields: nil
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}
