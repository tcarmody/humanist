import XCTest
@testable import AI

final class OllamaModelsTests: XCTestCase {

    override func setUp() {
        super.setUp()
        OllamaAnswers.reset()
        URLProtocol.registerClass(OllamaAnswers.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(OllamaAnswers.self)
        super.tearDown()
    }

    private let client = OllamaClient(
        config: .init(baseURL: URL(string: "http://ollama-models.invalid")!)
    )

    func test_lists_chat_models_with_what_they_can_do() async throws {
        OllamaAnswers.answer("/api/tags", 200, """
            {"models":[
              {"name":"qwen4:latest","size":35891786705,"capabilities":["completion","tools"]},
              {"name":"embeddinggemma-2:270m","size":378346995,"capabilities":["embedding"]},
              {"name":"gemma3:1b","size":806000000,"capabilities":["completion"]},
              {"name":"glm-5.4:cloud","size":0,"remote_host":"https://ollama.com",
               "capabilities":["completion","tools"]}
            ]}
            """)
        let models = try await client.chatModels()
        XCTAssertEqual(models.map(\.name), ["gemma3:1b", "glm-5.4:cloud", "qwen4:latest"])
        XCTAssertEqual(models.map(\.usesTools), [false, true, true])
        XCTAssertEqual(models.map(\.isCloud), [false, true, false])
        XCTAssertEqual(models.last?.sizeBytes, 35_891_786_705)
    }

    func test_asks_per_model_when_the_list_does_not_say() async throws {
        OllamaAnswers.answer("/api/tags", 200, #"{"models":[{"name":"a:1b","size":1}]}"#)
        OllamaAnswers.answer("/api/show", 200, #"{"capabilities":["completion","tools"]}"#)
        let models = try await client.chatModels()
        XCTAssertEqual(models.first?.usesTools, true)
    }

    func test_a_model_ollama_says_nothing_about_stays_in_the_list() async throws {
        OllamaAnswers.answer("/api/tags", 200, #"{"models":[{"name":"a:1b","size":1}]}"#)
        OllamaAnswers.answer("/api/show", 500, "")
        let models = try await client.chatModels()
        XCTAssertEqual(models.map(\.name), ["a:1b"])
        XCTAssertNil(models.first?.usesTools)
    }

    func test_full_name() {
        XCTAssertEqual(OllamaModel.fullName(" inkling-2-mini "), "inkling-2-mini:latest")
        XCTAssertEqual(OllamaModel.fullName("gemma4:12b-mlx"), "gemma4:12b-mlx")
        XCTAssertEqual(OllamaModel.fullName("host:5000/me/model"), "host:5000/me/model:latest")
        XCTAssertEqual(OllamaModel.fullName(""), "")
    }

    func test_a_model_without_tools_is_asked_again_without_them() async throws {
        OllamaAnswers.answer(
            "/api/chat", 400, #"{"error":"registry.ollama.ai/library/x does not support tools"}"#
        )
        OllamaAnswers.answer("/api/chat", 200, """
            {"message":{"role":"assistant","content":"Yes."},"done":false}
            {"message":{"role":"assistant","content":""},"done":true}
            """)
        let tool = OllamaClient.ToolDescriptor(
            name: "search_library", description: "", parametersJSON: Data("{}".utf8)
        )
        var text = ""
        for try await event in client.chatAgenticStream(
            model: "x", messages: [.user("Is it?")], tools: [tool]
        ) {
            if case .textDelta(let part) = event { text += part }
        }
        XCTAssertEqual(text, "Yes.")
        XCTAssertEqual(OllamaAnswers.toolCounts(), [1, 0])
    }

    func test_the_answer_without_tools_keeps_the_thinking_level() async throws {
        OllamaAnswers.answer("/api/chat", 200, """
            {"message":{"role":"assistant","content":"Yes."},"done":true}
            """)
        var text = ""
        for try await part in client.chatStream(
            model: "x", system: "s", userMessage: "u", think: .off
        ) { text += part }
        XCTAssertEqual(text, "Yes.")
        XCTAssertEqual(OllamaAnswers.thinking(), [false])
    }

    func test_a_missing_model_is_named() async {
        OllamaAnswers.answer("/api/chat", 404, #"{"error":"model 'x' not found"}"#)
        do {
            for try await _ in client.chatAgenticStream(model: "x", messages: [], tools: []) {}
            XCTFail("should throw")
        } catch OllamaError.modelNotPulled(let name) {
            XCTAssertEqual(name, "x")
        } catch {
            XCTFail("\(error)")
        }
    }

    func test_download_counts_all_files_and_never_goes_back() async throws {
        OllamaAnswers.answer("/api/pull", 200, """
            {"status":"pulling manifest"}
            {"status":"pulling a","digest":"a","total":100}
            {"status":"pulling a","digest":"a","total":100,"completed":80}
            {"status":"pulling b","digest":"b","total":100}
            {"status":"pulling b","digest":"b","total":100,"completed":100}
            {"status":"success"}
            """)
        var parts: [Double?] = []
        for try await part in client.pull(model: "x") { parts.append(part) }
        XCTAssertEqual(parts, [nil, 0, 0.8, 0.8, 0.9, 0.9])
    }

    func test_a_failed_download_says_why() async {
        OllamaAnswers.answer("/api/pull", 200, """
            {"status":"pulling manifest"}
            {"error":"pull model manifest: file does not exist"}
            """)
        do {
            for try await _ in client.pull(model: "x") {}
            XCTFail("should throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("file does not exist"))
        }
    }

    func test_suggestions_fit_the_mac() {
        let all = LocalChatSuggestion.all
        XCTAssertEqual(Set(all.map(\.name)).count, all.count)
        XCTAssertTrue(LocalChatSuggestion.suited(memoryGB: 8).isEmpty)
        XCTAssertEqual(
            LocalChatSuggestion.suited(memoryGB: 24).map(\.name),
            [LocalChatSuggestion.standardModel]
        )
        XCTAssertEqual(LocalChatSuggestion.suited(memoryGB: 32), all)
        for suggestion in all {
            XCTAssertTrue(LocalChatSuggestion.fits(
                sizeBytes: Int64(suggestion.downloadGB * 1e9),
                memoryBytes: UInt64(suggestion.memoryGB) << 30
            ), suggestion.name)
        }
    }
}

/// Answers for Ollama, in turn for each path; the last one stays.
private final class OllamaAnswers: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: [(Int, String)]] = [:]
    nonisolated(unsafe) private static var bodies: [[String: Any]] = []

    static func reset() {
        lock.withLock { answers = [:]; bodies = [] }
    }

    static func answer(_ path: String, _ status: Int, _ body: String) {
        lock.withLock { answers[path, default: []].append((status, body)) }
    }

    static func toolCounts() -> [Int] {
        lock.withLock { bodies.map { ($0["tools"] as? [Any])?.count ?? 0 } }
    }

    static func thinking() -> [Bool?] {
        lock.withLock { bodies.map { $0["think"] as? Bool } }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "ollama-models.invalid"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                body.append(contentsOf: buffer[..<count])
            }
            stream.close()
        }
        let (status, text) = Self.lock.withLock { () -> (Int, String) in
            if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                Self.bodies.append(json)
            }
            guard var queue = Self.answers[url.path], let first = queue.first else {
                return (500, "")
            }
            if queue.count > 1 {
                queue.removeFirst()
                Self.answers[url.path] = queue
            }
            return first
        }
        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: nil, headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
