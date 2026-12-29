import Foundation

/// The cloud reader for whole-page OCR in Cloud mode. Manuscript mode
/// always uses Claude, because handwriting needs Opus.
public enum PageOCRProvider: String, Sendable, Codable, Equatable, CaseIterable {
    case claude
    /// Gemini 3.5 Flash-Lite. The stored value keeps the old name so
    /// people who had picked 2.5 Flash move over, and queued jobs still
    /// decode.
    case gemini35FlashLite = "gemini25Flash"

    /// Readers that were removed. Settings and queued jobs that name one
    /// still load, and use the nearest reader that is left.
    private static let retired: [String: PageOCRProvider] = [
        "gemini3FlashPreview": .gemini35FlashLite,
        "gemini35Flash": .gemini35FlashLite,
        "landingAI": .claude,
    ]

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        guard let provider = Self(rawValue: value) ?? Self.retired[value] else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Unknown page reader \(value)"
            ))
        }
        self = provider
    }

    /// The Google model behind a Gemini pick; nil for Claude.
    public var geminiModel: CloudModel? {
        self == .gemini35FlashLite ? .gemini35FlashLite : nil
    }
}

/// The choices in the AI settings tab, saved in `UserDefaults`. API keys
/// aren't here; they live in the keychain.
public struct AISettings: Sendable, Codable, Equatable {
    public var processingMode: ProcessingMode
    /// Reads whole pages in Cloud mode, except in manuscript mode.
    public var pageOCRProvider: PageOCRProvider
    /// The most one book may spend on cloud models, in US dollars. 0
    /// keeps every page on this Mac.
    public var spendingLimit: Double
    /// Label chapters, genres and topics with Apple's on-device model.
    public var organizeBooks: Bool
    /// Read every page from its image, however good the PDF's own text
    /// looks. For PDFs that carry the text of an earlier, bad OCR pass.
    public var forceOCR: Bool

    public static let defaultSpendingLimit = 10.0

    public init(
        processingMode: ProcessingMode = .privateLocal,
        pageOCRProvider: PageOCRProvider = .claude,
        spendingLimit: Double = AISettings.defaultSpendingLimit,
        organizeBooks: Bool = true,
        forceOCR: Bool = false
    ) {
        self.processingMode = processingMode
        self.pageOCRProvider = pageOCRProvider
        self.spendingLimit = spendingLimit
        self.organizeBooks = organizeBooks
        self.forceOCR = forceOCR
    }

    private enum CodingKeys: String, CodingKey {
        case processingMode, pageOCRProvider, spendingLimit
        case organizeBooks, forceOCR
    }

    /// Keys that only older versions wrote.
    private enum OldKeys: String, CodingKey {
        case perBookCallCap, localFeatures
    }

    private struct OldLocalFeatures: Decodable {
        var localChapterClassification: Bool?
    }

    /// Every value is optional, so one that is missing or can't be read
    /// doesn't reset the others.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let old = try decoder.container(keyedBy: OldKeys.self)
        func read<T: Decodable>(_ key: CodingKeys) -> T? {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil
        }
        processingMode = read(.processingMode) ?? .privateLocal
        pageOCRProvider = read(.pageOCRProvider) ?? .claude
        forceOCR = read(.forceOCR) ?? false
        if let limit: Double = read(.spendingLimit) {
            spendingLimit = max(0, limit)
        } else if let calls = (try? old.decodeIfPresent(Int.self, forKey: .perBookCallCap)) ?? nil {
            spendingLimit = Self.spendingLimit(forCalls: calls)
        } else {
            spendingLimit = Self.defaultSpendingLimit
        }
        let local = (try? old.decodeIfPresent(
            OldLocalFeatures.self, forKey: .localFeatures
        )) ?? nil
        organizeBooks = read(.organizeBooks)
            ?? local?.localChapterClassification ?? true
    }

    /// Older versions limited calls instead of dollars. The old default
    /// becomes the new one; any other number is worth about four cents a
    /// call, the price of a page read by Claude.
    static func spendingLimit(forCalls calls: Int) -> Double {
        calls == 200 ? defaultSpendingLimit : max(0, (Double(calls) * 0.04).rounded(.up))
    }
}

/// `UserDefaults`-backed persistence for `AISettings`. One JSON blob
/// under `humanist.ai-settings`; reads return the default-init
/// settings when nothing is stored or the stored payload is corrupt.
///
/// `@unchecked Sendable` because `UserDefaults` is thread-safe by
/// Apple's documentation (atomic reads / writes per key) but isn't
/// formally annotated as such in the SDK.
public struct AISettingsStore: @unchecked Sendable {
    public let defaults: UserDefaults
    public let key: String

    public init(
        defaults: UserDefaults = .standard,
        key: String = "humanist.ai-settings"
    ) {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AISettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(AISettings.self, from: data) else {
            return AISettings()
        }
        return settings
    }

    public func save(_ settings: AISettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }

    /// Reset to defaults. Used by the Settings UI's "Restore Defaults"
    /// button and by tests that need a known starting state.
    public func reset() {
        defaults.removeObject(forKey: key)
    }
}
