import XCTest
@testable import AI

final class ChatThinkingTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "ChatThinkingTests")
        defaults.removePersistentDomain(forName: "ChatThinkingTests")
    }

    private func choose(_ level: ChatThinking, _ backend: ChatBackend, _ model: String = "") {
        defaults.set(level.rawValue, forKey: ChatThinking.key(for: backend, ollamaModel: model))
    }

    private func levels(_ json: String) throws -> OllamaThinkingLevels {
        try JSONDecoder().decode(OllamaThinkingLevels.self, from: Data(json.utf8))
    }

    func test_each_model_keeps_its_own_level() {
        choose(.high, .cloudSonnet)
        choose(.low, .localOllama, "inkling-2-mini")
        XCTAssertEqual(ChatThinking.chosen(for: .cloudSonnet, defaults: defaults), .high)
        XCTAssertNil(ChatThinking.chosen(for: .cloudHaiku, defaults: defaults))
        XCTAssertEqual(ChatThinking.forOllama("inkling-2-mini:latest", defaults: defaults), .low)
        XCTAssertNil(ChatThinking.forOllama("qwen4", defaults: defaults))
    }

    func test_a_suggested_model_thinks_as_it_did_in_the_test_unless_told() {
        XCTAssertEqual(ChatThinking.forOllama("gemma4:12b-mlx", defaults: defaults), .off)
        choose(.on, .localOllama, "gemma4:12b-mlx")
        XCTAssertEqual(ChatThinking.forOllama("gemma4:12b-mlx", defaults: defaults), .on)
    }

    func test_reads_the_levels_ollama_lists() throws {
        let inkling = try levels(
            #"{"values":[false,"none","minimal","low","xhigh"],"default":"high"}"#
        )
        XCTAssertEqual(inkling.levels.map(\.rawValue), ["off", "minimal", "low", "xhigh"])
        XCTAssertEqual(inkling.own, .high)
        let small = try levels(#"{"values":[true,false],"default":true}"#)
        XCTAssertEqual(small.levels, [.off, .on])
        XCTAssertEqual(small.own, .on)
        XCTAssertEqual(try levels(#"{"values":[false,"off","low"]}"#).levels, [.off, .low])
    }

    func test_ollama_gets_true_false_or_the_name() throws {
        let sent = try [ChatThinking.off, .on, ChatThinking(rawValue: "xhigh")].map {
            String(decoding: try JSONEncoder().encode([$0]), as: UTF8.self)
        }
        XCTAssertEqual(sent, ["[false]", "[true]", "[\"xhigh\"]"])
    }

    func test_cloud_models_think_only_when_asked() {
        let off = ChatThinking.cloudSettings(for: .cloudHaiku, answerTokens: 2000, defaults: defaults)
        XCTAssertEqual(off.thinking, .disabled)
        XCTAssertNil(off.outputConfig)
        XCTAssertEqual(off.maxTokens, 2000)
        choose(.medium, .cloudHaiku)
        let on = ChatThinking.cloudSettings(for: .cloudHaiku, answerTokens: 2000, defaults: defaults)
        XCTAssertEqual(on.thinking, .adaptive)
        XCTAssertEqual(on.outputConfig?.effort, .medium)
        XCTAssertEqual(on.maxTokens, 10_000)
    }

    func test_thinking_goes_back_unchanged_with_the_tool_call() throws {
        let response = try JSONDecoder().decode(AnthropicMessageResponse.self, from: Data("""
            {"id":"m","type":"message","role":"assistant","model":"claude-haiku-5-5",
             "content":[
               {"type":"thinking","thinking":"","signature":"Eq/8+a=="},
               {"type":"something_new"},
               {"type":"tool_use","id":"t","name":"search_library","input":{"query":"x"}}],
             "stop_reason":"tool_use","usage":{"input_tokens":1,"output_tokens":1}}
            """.utf8))
        let back = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(response.blocksToSendBack)
        ) as? [[String: Any]]
        XCTAssertEqual(back?.map { $0["type"] as? String }, ["thinking", "tool_use"])
        XCTAssertEqual(back?.first as? [String: String], [
            "type": "thinking", "thinking": "", "signature": "Eq/8+a==",
        ])
    }
}
