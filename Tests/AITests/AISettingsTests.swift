import XCTest
@testable import AI

/// `AISettingsStore` round-trips settings through `UserDefaults`
/// using a per-test suite to avoid leaking across runs or polluting
/// the user's standard defaults.
final class AISettingsTests: XCTestCase {

    private func makeStore() -> (AISettingsStore, UserDefaults, String) {
        let suiteName = "humanist.ai-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let key = "settings"
        let store = AISettingsStore(defaults: defaults, key: key)
        return (store, defaults, suiteName)
    }

    private func clean(_ defaults: UserDefaults, _ suiteName: String) {
        defaults.removePersistentDomain(forName: suiteName)
    }

    func test_load_returns_defaults_when_nothing_stored() {
        let (store, defaults, suite) = makeStore()
        defer { clean(defaults, suite) }
        XCTAssertEqual(store.load(), AISettings())
        XCTAssertEqual(store.load().spendingLimit, 10)
        XCTAssertTrue(store.load().organizeBooks)
    }

    func test_save_then_load_round_trips() {
        let (store, defaults, suite) = makeStore()
        defer { clean(defaults, suite) }
        let original = AISettings(
            processingMode: .cloud, pageOCRProvider: .gemini35FlashLite,
            spendingLimit: 2.5, organizeBooks: false, forceOCR: true
        )
        store.save(original)
        XCTAssertEqual(store.load(), original)
    }

    /// What version 1 of the settings looked like, cut to the keys that
    /// still mean something and a few that don't.
    func test_settings_from_older_versions_carry_over() throws {
        func load(_ json: String) throws -> AISettings {
            try JSONDecoder().decode(AISettings.self, from: Data(json.utf8))
        }
        let old = try load("""
            {"processingMode": "cloud", "perBookCallCap": 200, "forceOCR": true,
             "pageOCRProvider": "gemini35Flash",
             "cloudFeatures": {"hardRegionOCR": false, "useBatchAPI": true},
             "localFeatures": {"localChapterClassification": false}}
            """)
        XCTAssertEqual(old, AISettings(
            processingMode: .cloud, pageOCRProvider: .gemini35FlashLite,
            spendingLimit: 10, organizeBooks: false, forceOCR: true
        ))
        XCTAssertEqual(try load(#"{"perBookCallCap": 500}"#).spendingLimit, 20)
        XCTAssertEqual(try load(#"{"perBookCallCap": 0}"#).spendingLimit, 0)
        XCTAssertEqual(
            try load(#"{"processingMode": "cloud", "pageOCRProvider": "nobody"}"#),
            AISettings(processingMode: .cloud)
        )
    }

    func test_reset_restores_defaults() {
        let (store, defaults, suite) = makeStore()
        defer { clean(defaults, suite) }
        store.save(AISettings(processingMode: .cloud, spendingLimit: 1))
        store.reset()
        let loaded = store.load()
        XCTAssertEqual(loaded, AISettings())
    }

    /// People who had picked Gemini 2.5 Flash move to its replacement.
    func test_stored_gemini25_choice_now_uses_flash_lite() throws {
        let stored = try JSONDecoder().decode(
            [PageOCRProvider].self, from: Data(#"["gemini25Flash"]"#.utf8)
        )
        XCTAssertEqual(stored, [.gemini35FlashLite])
        XCTAssertEqual(stored[0].geminiModel?.rawValue, "gemini-3.5-flash-lite")
        // No selectable provider still calls the retired model.
        XCTAssertFalse(PageOCRProvider.allCases.contains {
            $0.geminiModel == .gemini25Flash
        })
    }

    /// Queued jobs that name a reader we removed still run.
    func test_removed_readers_become_the_nearest_one_left() throws {
        let stored = try JSONDecoder().decode([PageOCRProvider].self, from: Data(
            #"["gemini35Flash", "gemini3FlashPreview", "landingAI", "claude"]"#.utf8
        ))
        XCTAssertEqual(stored, [.gemini35FlashLite, .gemini35FlashLite, .claude, .claude])
    }

    func test_flash_lite_is_priced() {
        let cost = CloudModel.gemini35FlashLite.pricing.cost(
            for: Usage(inputTokens: 1_000_000, outputTokens: 1_000_000)
        )
        XCTAssertEqual(cost, 2.80, accuracy: 0.0001)
    }

    func test_corrupt_payload_falls_back_to_defaults() {
        let (store, defaults, suite) = makeStore()
        defer { clean(defaults, suite) }
        defaults.set(Data("not json".utf8), forKey: "settings")
        let loaded = store.load()
        XCTAssertEqual(loaded.processingMode, .privateLocal)
    }
}

/// Default `ProcessingMode` should be private — first-launch must
/// not require any setup before the user can convert a book.
final class ProcessingModeTests: XCTestCase {
    func test_default_settings_start_in_private_mode() {
        XCTAssertEqual(AISettings().processingMode, .privateLocal)
    }
}
