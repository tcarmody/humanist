import AI
import XCTest
@testable import LibraryIndexing

final class LibraryMCPServerTests: XCTestCase {
    private struct Backend: EmbeddingBackend {
        let identifier = "test", dimension = 2
        func embed(_ texts: [String]) async throws -> [[Float]] { texts.map { _ in [1, 0] } }
    }
    private struct Stopped: Error, LocalizedError {
        var errorDescription: String? { "Ollama isn't running." }
    }

    private let first = UUID(), second = UUID()
    private let power = "Power is not something that is acquired, seized, or shared, something "
        + "that one holds on to or allows to slip away."
    private let violence = "Violence can always destroy power; out of the barrel of a gun grows "
        + "the most effective command, but what never can grow out of it is power."
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LibraryMCP-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let books = [
            (first, "The Will to Knowledge", "Michel Foucault", ["Method", power]),
            (second, "On Violence", "Hannah Arendt", [violence]),
        ]
        let entries = books.map { id, title, author, _ in
            ["id": id.uuidString, "title": title, "author": author,
             "epubURL": folder.appendingPathComponent("\(id).epub").absoluteString]
        }
        try JSONSerialization.data(withJSONObject: ["entries": entries])
            .write(to: folder.appendingPathComponent("library.json"))
        let store = EmbeddingsSidecarStore(baseDirectory: folder.appendingPathComponent("E"))
        let index = try FullTextIndex(url: folder.appendingPathComponent("t.sqlite"))
        for (number, (id, title, _, texts)) in books.enumerated() {
            let url = folder.appendingPathComponent("\(id).epub")
            try Data(title.utf8).write(to: url)
            store.write(EmbeddingsSidecar(
                schemaVersion: EmbeddingsSidecar.currentSchemaVersion,
                backendIdentifier: "test", dimension: 2,
                paragraphs: texts.enumerated().map {
                    .init(chapterIdx: 2, paragraphIdx: $0, textHash: "",
                          vector: [1, Float(number)], text: $1)
                },
                hierarchy: nil, entities: nil
            ), for: url, libraryID: id)
            XCTAssertNotNil(store.digest(for: url, libraryID: id))
            try await index.store(.init(stamp: .init(url: url), passages: texts.enumerated().map {
                .init(chapterIdx: 2, paragraphIdx: $0, anchorID: nil, text: $1,
                      folded: FullTextTokenizer.foldedText($1))
            }, hasLooseText: false), for: id)
        }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func server(modelRuns: Bool = true) -> LibraryMCPServer {
        LibraryMCPServer(tools: LibraryTools(
            catalog: folder.appendingPathComponent("library.json"),
            sidecars: EmbeddingsSidecarStore(baseDirectory: folder.appendingPathComponent("E")),
            fullText: folder.appendingPathComponent("t.sqlite"),
            makeBackend: {
                guard modelRuns else { throw Stopped() }
                return Backend()
            }
        ), appVersion: "1.0")
    }

    private func ask(
        _ server: LibraryMCPServer, _ method: String, _ params: [String: Any] = [:]
    ) async throws -> [String: Any] {
        let line = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 7, "method": method, "params": params,
        ])
        let raw = await server.answer(line)
        let data = try XCTUnwrap(raw)
        XCTAssertFalse(data.contains(UInt8(ascii: "\n")))
        let answer = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(answer["id"] as? Int, 7)
        return answer
    }

    private func call(
        _ tool: String, _ arguments: [String: Any], modelRuns: Bool = true
    ) async throws -> (text: String, isError: Bool) {
        let answer = try await ask(
            server(modelRuns: modelRuns), "tools/call", ["name": tool, "arguments": arguments]
        )
        let result = try XCTUnwrap(answer["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        return (
            try XCTUnwrap(content.first?["text"] as? String),
            try XCTUnwrap(result["isError"] as? Bool)
        )
    }

    func test_olderClientsShakeHands() async throws {
        let server = server()
        let answer = try await ask(server, "initialize", ["protocolVersion": "2025-06-18"])
        let result = try XCTUnwrap(answer["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-06-18")
        let unknown = try await ask(server, "initialize", ["protocolVersion": "2099-01-01"])
        XCTAssertEqual(
            (unknown["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25"
        )
        let silence = await server.answer(
            Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        )
        XCTAssertNil(silence)
        let list = try await ask(server, "tools/list")
        XCTAssertNil((list["result"] as? [String: Any])?["resultType"])
    }

    func test_newerClientsSendTheirVersionEachTime() async throws {
        let key = "io.modelcontextprotocol/protocolVersion"
        let discovered = try await ask(
            server(), "server/discover", ["_meta": [key: "2026-07-28"]]
        )
        let result = try XCTUnwrap(discovered["result"] as? [String: Any])
        XCTAssertEqual(result["resultType"] as? String, "complete")
        XCTAssertEqual((result["supportedVersions"] as? [String])?.first, "2026-07-28")
        XCTAssertNotNil(result["ttlMs"])
        let refused = try await ask(server(), "tools/list", ["_meta": [key: "1900-01-01"]])
        XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? Int, -32022)
    }

    func test_unknownMethodsToolsAndBrokenLines() async throws {
        let method = try await ask(server(), "resources/list")
        XCTAssertEqual((method["error"] as? [String: Any])?["code"] as? Int, -32601)
        let tool = try await ask(server(), "tools/call", ["name": "delete_book"])
        XCTAssertEqual((tool["error"] as? [String: Any])?["code"] as? Int, -32602)
        let raw = await server().answer(Data("{".utf8))
        let broken = String(decoding: try XCTUnwrap(raw), as: UTF8.self)
        XCTAssertTrue(broken.contains("-32700"))
    }

    func test_searchByMeaningGivesTextAndLinks() async throws {
        let found = try await call("search_library", ["query": "What is power?"])
        XCTAssertFalse(found.isError, found.text)
        XCTAssertTrue(found.text.contains(power))
        XCTAssertTrue(found.text.contains(
            "humanist://book/\(first)?chapter=2&paragraph=1"
        ), found.text)
        let one = try await call("search_library", ["query": "power", "book": "\(second)"])
        XCTAssertTrue(one.text.contains(violence))
        XCTAssertFalse(one.text.contains(power))
    }

    func test_withoutTheModelTheAnswerSaysWhatStillWorks() async throws {
        let found = try await call("search_library", ["query": "power"], modelRuns: false)
        XCTAssertTrue(found.isError)
        XCTAssertTrue(found.text.contains("Ollama isn't running."))
        XCTAssertTrue(found.text.contains("find_text"))
        let words = try await call("find_text", ["query": "\"barrel of a gun\""], modelRuns: false)
        XCTAssertFalse(words.isError)
        XCTAssertTrue(words.text.contains(violence))
    }

    func test_listingAndReadingOn() async throws {
        let books = try await call("list_books", ["query": "arendt"])
        XCTAssertTrue(books.text.contains("On Violence, by Hannah Arendt (book \(second))"))
        XCTAssertFalse(books.text.contains("Foucault"))
        let chapters = try await call("list_chapters", ["book": "\(first)"])
        XCTAssertTrue(
            chapters.text.contains(#"chapter 2: 2 passages, begins "Method""#), chapters.text
        )
        let read = try await call("read_passages", [
            "book": "\(first)", "chapter": 2, "paragraph": 1,
        ])
        XCTAssertTrue(read.text.contains(power))
        XCTAssertFalse(read.text.contains("Method"))
        XCTAssertTrue(read.text.contains("The chapter ends here."))
        let first = try await call("read_passages", [
            "book": "\(self.first)", "chapter": 2, "limit": 1,
        ])
        XCTAssertTrue(first.text.contains("Go on with paragraph 1."))
        let missing = try await call("read_passages", ["book": "x", "chapter": 0])
        XCTAssertTrue(missing.isError)
    }

    func test_nothingIsMadeWhereNothingWas() async throws {
        let empty = folder.appendingPathComponent("none.sqlite")
        let tools = LibraryTools(
            catalog: folder.appendingPathComponent("library.json"),
            sidecars: EmbeddingsSidecarStore(baseDirectory: folder.appendingPathComponent("F")),
            fullText: empty, makeBackend: { Backend() }
        )
        do {
            _ = try await tools.call("find_text", .init(query: "power"))
            XCTFail("There is no index to search.")
        } catch {
            XCTAssertTrue(error is FullTextIndex.NotReady)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: empty.path))
    }

    func test_searchLeavesTheIndexesAlone() async throws {
        let indexes = folder.appendingPathComponent("E")
        func files() throws -> [String] {
            try FileManager.default.subpathsOfDirectory(atPath: indexes.path).sorted()
        }
        let digest = try XCTUnwrap(files().first { $0.hasSuffix(".digest") })
        try FileManager.default.removeItem(at: indexes.appendingPathComponent(digest))
        let before = try files()
        _ = try await call("search_library", ["query": "power"])
        XCTAssertEqual(try files(), before)
    }

    func test_linksReadBack() throws {
        let link = BookLink(bookID: first, chapterIdx: 3, paragraphIdx: 12)
        XCTAssertEqual(BookLink(try XCTUnwrap(URL(string: link.url))), link)
        XCTAssertNil(BookLink(URL(string: "https://book/\(first)")!))
        XCTAssertNil(BookLink(URL(string: "humanist://book/nothing")!))
    }
}
