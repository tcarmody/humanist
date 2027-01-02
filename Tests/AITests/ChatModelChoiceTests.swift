import XCTest
@testable import AI

final class ChatModelChoiceTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "ChatModelChoiceTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private let gemma = ChatModelChoice(backend: .localOllama, ollamaModel: "gemma4:12b-mlx")

    func test_survives_being_stored() {
        for choice in [gemma, ChatModelChoice(backend: .cloudSonnet)] {
            XCTAssertEqual(ChatModelChoice(rawValue: choice.rawValue), choice)
        }
        for raw in ["", "ollama:", "localOllama", "other"] {
            XCTAssertNil(ChatModelChoice(rawValue: raw), raw)
        }
    }

    func test_one_model_for_every_chat_until_the_switch_is_on() {
        defaults.set(gemma.rawValue, forKey: ChatKind.book.key)
        for kind in ChatKind.allCases {
            XCTAssertEqual(ChatModelChoice.current(for: kind, defaults: defaults).backend, .cloudHaiku)
        }
        defaults.set(true, forKey: ChatModelChoice.separateKey)
        XCTAssertEqual(ChatModelChoice.current(for: .book, defaults: defaults), gemma)
        XCTAssertEqual(ChatModelChoice.current(for: .library, defaults: defaults).backend, .cloudHaiku)
    }

    func test_main_model_honours_the_older_settings() {
        defaults.set(true, forKey: "humanist.chat.useSonnet")
        XCTAssertEqual(ChatModelChoice.main(defaults: defaults).backend, .cloudSonnet)
        defaults.set("localOllama", forKey: "humanist.chat.backend")
        XCTAssertEqual(
            ChatModelChoice.main(defaults: defaults).ollamaModel, LocalChatSuggestion.standardModel
        )
    }

    func test_counts_a_local_model_once() {
        let names = ["inkling-2-mini", "inkling-2-mini:latest", "gemma4:12b-mlx"]
        let choices = names.map { ChatModelChoice(backend: .localOllama, ollamaModel: $0) }
            + [ChatModelChoice(backend: .cloudHaiku)]
        XCTAssertEqual(
            ChatModelChoice.localModels(in: choices), ["inkling-2-mini:latest", "gemma4:12b-mlx"]
        )
    }
}
