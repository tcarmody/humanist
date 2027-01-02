@testable import AI
import XCTest

final class OllamaChatTests: XCTestCase {
    override func setUp() {
        super.setUp()
        URLProtocol.registerClass(OllamaChatStub.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(OllamaChatStub.self)
        super.tearDown()
    }

    /// A model that wants several searches sends each in its own frame.
    func test_everySearchOfARoundIsKept() async throws {
        let client = OllamaClient(config: .init(baseURL: URL(string: "http://ollama-chat-stub.invalid")!))
        var text = "", rounds: [[String]] = []
        for try await event in client.chatAgenticStream(model: "m", messages: [.user("Who?")], tools: []) {
            switch event {
            case .textDelta(let delta): text += delta
            case .toolCalls(let calls): rounds.append(calls.map(\.name))
            case .done: XCTFail("The round ends with its searches")
            }
        }
        XCTAssertEqual(text, "Let me look.")
        XCTAssertEqual(rounds, [["search_library", "find_text", "search_notes"]])
    }

    func test_longTextsAskForMoreRoom() {
        func room(_ characters: Int, gigabytes: UInt64) -> Int? {
            OllamaClient.Options(characters: characters, memory: gigabytes << 30)?.num_ctx
        }
        XCTAssertNil(room(3000, gigabytes: 16))
        XCTAssertEqual(room(24_000, gigabytes: 16), 16_384)
        XCTAssertEqual(room(24_000, gigabytes: 32), 32_768)
        XCTAssertEqual(room(120_000, gigabytes: 32), 65_536)
    }
}

/// Answers `POST /api/chat` with a round of three searches.
private final class OllamaChatStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "ollama-chat-stub.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        func search(_ name: String) -> String {
            #"{"message":{"role":"assistant","content":"","tool_calls":[{"function":{"name":"\#(name)","arguments":{}}}]},"done":false}"#
        }
        let lines = [
            #"{"message":{"role":"assistant","content":"","thinking":"Hm."},"done":false}"#,
            #"{"message":{"role":"assistant","content":"Let me look."},"done":false}"#,
            search("search_library"), search("find_text"), search("search_notes"),
            #"{"message":{"role":"assistant","content":""},"done":true}"#,
        ]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(
            url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil
        )!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data((lines.joined(separator: "\n") + "\n").utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
