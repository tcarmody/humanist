import Foundation

/// How long a chat model thinks before it answers. Set for each model in
/// Settings → Chat, since models take different levels.
public struct ChatThinking: RawRepresentable, Hashable, Sendable {
    /// "off", "on", or a level as the model names it ("low", "xhigh").
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }

    public static let off = ChatThinking(rawValue: "off")
    public static let on = ChatThinking(rawValue: "on")
    public static let low = ChatThinking(rawValue: "low")
    public static let medium = ChatThinking(rawValue: "medium")
    public static let high = ChatThinking(rawValue: "high")

    public var title: String {
        switch rawValue {
        case "xhigh": "Extra High"
        case "max": "Maximum"
        default: rawValue.prefix(1).uppercased() + rawValue.dropFirst()
        }
    }

    // MARK: - What is set

    static func key(for model: String) -> String { "humanist.chat.thinking.\(model)" }

    public static func key(for backend: ChatBackend, ollamaModel: String) -> String {
        switch backend {
        case .cloudHaiku, .cloudSonnet: key(for: backend.rawValue)
        case .localOllama: key(for: "ollama." + OllamaModel.fullName(ollamaModel))
        }
    }

    /// What the person chose, or nil to leave it to Humanist.
    public static func chosen(
        for backend: ChatBackend, ollamaModel: String = "", defaults: UserDefaults = .standard
    ) -> ChatThinking? {
        let raw = defaults.string(forKey: key(for: backend, ollamaModel: ollamaModel)) ?? ""
        return raw.isEmpty ? nil : ChatThinking(rawValue: raw)
    }

    // MARK: - Cloud

    /// Off unless chosen: thinking is billed as output.
    public static let cloudLevels: [ChatThinking] = [.off, .low, .medium, .high]

    /// The parts of a request to Claude that the level decides.
    public struct CloudSettings: Sendable, Equatable {
        public let thinking: ThinkingConfig
        public let outputConfig: OutputConfig?
        /// Thinking counts toward the limit, so it needs room beside the answer.
        public let maxTokens: Int
    }

    public static func cloudSettings(
        for backend: ChatBackend, answerTokens: Int, defaults: UserDefaults = .standard
    ) -> CloudSettings {
        let level = chosen(for: backend, defaults: defaults)
        let (effort, room): (OutputConfig.Effort, Int)
        switch level {
        case ChatThinking.low?: (effort, room) = (.low, 4_000)
        case ChatThinking.medium?: (effort, room) = (.medium, 8_000)
        case ChatThinking.high?: (effort, room) = (.high, 16_000)
        default:
            return CloudSettings(
                thinking: .disabled, outputConfig: nil, maxTokens: answerTokens
            )
        }
        return CloudSettings(
            thinking: .adaptive, outputConfig: OutputConfig(effort: effort),
            maxTokens: answerTokens + room
        )
    }

    // MARK: - Ollama

    /// The level to ask Ollama for, or nil for the model's own.
    public static func forOllama(
        _ model: String, defaults: UserDefaults = .standard
    ) -> ChatThinking? {
        chosen(for: .localOllama, ollamaModel: model, defaults: defaults)
            ?? LocalChatSuggestion.named(model)?.thinking
    }
}

/// Ollama's `think`: true, false, or the name of a level.
extension ChatThinking: Encodable {
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .off: try container.encode(false)
        case .on: try container.encode(true)
        default: try container.encode(rawValue)
        }
    }
}

/// The levels a model takes, as Ollama lists them.
public struct OllamaThinkingLevels: Sendable, Equatable {
    public let levels: [ChatThinking]
    /// What the model does when it isn't told.
    public let own: ChatThinking?
}

extension OllamaThinkingLevels: Decodable {
    private enum CodingKeys: String, CodingKey { case values, `default` }

    /// True, false or a name.
    private struct Value: Decodable {
        let level: ChatThinking

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let flag = try? container.decode(Bool.self) {
                level = flag ? .on : .off
            } else {
                let name = try container.decode(String.self)
                level = name == "none" ? .off : ChatThinking(rawValue: name)
            }
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var levels: [ChatThinking] = []
        for value in try container.decode([Value].self, forKey: .values)
        where !levels.contains(value.level) {
            levels.append(value.level)
        }
        // Off comes first whichever order the model lists them in.
        if let off = levels.firstIndex(of: .off) {
            levels.insert(levels.remove(at: off), at: 0)
        }
        self.levels = levels
        own = try container.decodeIfPresent(Value.self, forKey: .default)?.level
    }
}
