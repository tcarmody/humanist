import AppKit
import XCTest
@testable import Humanist

@MainActor
final class PaperFeedTests: XCTestCase {
    private let now = PaperDate.date("2026-12-30")!.addingTimeInterval(3600)

    private nonisolated static func paper(_ number: Int, votes: Int = 0, title: String = "On Rivers") -> ListedPaper {
        ListedPaper(
            arxivID: String(format: "2612.%05d", number), title: title, authors: ["Ann Author"],
            votes: votes, link: URL(string: "https://arxiv.org/abs/\(number)")!
        )
    }

    private func ids(_ papers: [ListedPaper]) -> [Int] { papers.map { Int($0.arxivID!.suffix(5))! } }

    func test_picksTheMostVotedOfDaysThatAreOver() {
        var feed = PaperFeed(source: .huggingFace)
        feed.count = 2
        let groups = [
            PaperGroup(id: "2026-12-30", name: "", papers: [Self.paper(1)]),
            PaperGroup(id: "2026-12-29", name: "", papers: [2, 3, 4].map { Self.paper($0) }),
            PaperGroup(id: "2026-12-28", name: "", papers: [5, 6, 7].map { Self.paper($0) }),
        ]
        func picks(_ inLibrary: Set<String> = [], _ other: [PaperGroup]? = nil) -> [Int] {
            ids(feed.picks(from: other ?? groups, inLibrary: inLibrary, now: now))
        }
        XCTAssertEqual(picks(), [2, 3, 5, 6])
        // Only from yesterday on.
        feed.begin(with: groups, now: now)
        XCTAssertEqual(picks(), [2, 3])
        // One the user added counts.
        XCTAssertEqual(picks(["2612.00004"]), [2])
        // Later votes put another in front, but two are enough.
        feed.remember(["2612.00002", "2612.00003"])
        XCTAssertEqual(picks([], [groups[0], PaperGroup(id: "2026-12-29", name: "", papers: [4, 2, 3].map { Self.paper($0) })]), [])
        XCTAssertEqual(ids(feed.picks(from: groups, inLibrary: [], now: now.addingTimeInterval(86400))), [1])
    }

    func test_wordsAndLimits() {
        var feed = PaperFeed(source: .weekly)
        feed.words = PaperFeed.words(in: " bridges, old stones ,,")
        XCTAssertEqual(feed.words, ["bridges", "old stones"])
        var unknown = Self.paper(3, title: "Bridges")
        unknown.authors = []
        let group = PaperGroup(id: "w", name: "", papers: [
            Self.paper(1), Self.paper(2, title: "Of Old Stones"), unknown,
        ])
        XCTAssertEqual(ids(feed.picks(from: [group], inLibrary: [], now: now)), [2])
        feed.words = []
        feed.count = 50
        let many = PaperGroup(id: "w", name: "", papers: (1...40).map { Self.paper($0) })
        XCTAssertEqual(feed.picks(from: [many], inLibrary: [], now: now).count, PaperFeed.most)
        feed.remember((0..<1200).map(String.init))
        XCTAssertEqual(feed.handled.count, PaperFeed.remembered)
        XCTAssertEqual(feed.handled.last, "1199")
    }

    func test_whenToLook() {
        var feed = PaperFeed(source: .weekly)
        XCTAssertTrue(feed.isDue(at: now))
        feed.checkedAt = now
        XCTAssertFalse(feed.isDue(at: now.addingTimeInterval(11 * 3600)))
        XCTAssertTrue(feed.isDue(at: now.addingTimeInterval(12 * 3600)))
        XCTAssertTrue(feed.isDue(at: now.addingTimeInterval(-60)), "The clock was wrong before.")
        feed.retryAt = now.addingTimeInterval(3600)
        XCTAssertTrue(feed.isDue(at: now.addingTimeInterval(3601)))
    }

    /// Switched on, papers come in; one that is removed stays out; another
    /// Mac leaves it to this one.
    func test_papersComeByThemselves() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Feeds-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let yesterday = PaperDate.day(Date().addingTimeInterval(-86400))
        let pdf = try Self.pdf()
        let web = FakeWeb { url in
            let text = url.absoluteString
            if text.contains("daily_papers") {
                guard text.contains(yesterday) else { return (200, Data("[]".utf8)) }
                let papers = (1...3).map {
                    #"{"paper":{"id":"2612.0000\#($0)","title":"Paper \#($0)","upvotes":\#($0),"authors":[{"name":"A B"}]}}"#
                }
                return (200, Data("[\(papers.joined(separator: ","))]".utf8))
            }
            // A different file each time, as real papers are.
            if text.contains("/pdf/") { return (200, pdf + Data("\n%\(text)".utf8)) }
            return (404, Data())
        }
        defer { web.stop() }
        let library = LibraryStore(storeURL: folder.appendingPathComponent("library.json"))
        let store = ReadingStore(directory: folder.appendingPathComponent("Reading"))
        let shelf = PaperShelf(store: store, sync: nil)
        shelf.follow(library)
        for _ in 0..<200 where !shelf.isReady { try await Task.sleep(for: .milliseconds(10)) }
        let downloader = PaperDownloader(session: web.session, pause: .zero, picturePause: .zero)
        func feeds(mac: String) -> PaperFeeds {
            PaperFeeds(
                lists: PaperLists(file: folder.appendingPathComponent("\(mac).json"), downloader: downloader),
                adder: PaperAdder(
                    downloader: downloader, shelf: shelf, folder: folder.appendingPathComponent("Papers"),
                    backend: { .init(backend: nil, failureMessage: "", fallbackNote: nil) }
                ), shelf: shelf, store: store, sync: nil, mac: mac
            )
        }
        let here = feeds(mac: "here")
        here.start(library)
        here.set(.huggingFace, count: 2)
        await here.run()
        XCTAssertEqual(web.requests, [], "Nothing is switched on.")

        await here.switchOn(.huggingFace)
        XCTAssertEqual(Set(shelf.files.keys), ["2612.00003", "2612.00002"])
        XCTAssertEqual(shelf.newIDs.count, 2)
        XCTAssertNil(here.feed(.huggingFace).retryAt)

        let gone = try XCTUnwrap(library.entries.first { $0.title == "Paper 3" })
        library.remove(gone.id)
        let later = Date().addingTimeInterval(13 * 3600)
        let other = feeds(mac: "there")
        other.start(library)
        XCTAssertFalse(other.isOnHere(.huggingFace))
        XCTAssertNotNil(other.feed(.huggingFace).mac)
        let asked = web.requests.count
        await other.run(now: later)
        XCTAssertEqual(web.requests.count, asked)
        // Yesterday is still within the week, whatever the hour.
        await here.run(now: later)
        XCTAssertGreaterThan(web.requests.count, asked)
        XCTAssertEqual(Set(shelf.files.keys), ["2612.00002"])
    }

    private static func pdf() throws -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = try XCTUnwrap(CGDataConsumer(data: data).flatMap { CGContext(consumer: $0, mediaBox: &box, nil) })
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 10, y: 10, width: 50, height: 50))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
