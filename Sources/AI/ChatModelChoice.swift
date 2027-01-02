import Foundation

/// The places where the app chats.
public enum ChatKind: String, CaseIterable, Identifiable, Sendable {
    case book, library, writing

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .book: "Single books"
        case .library: "Library"
        case .writing: "Writing"
        }
    }

    /// Holds a `ChatModelChoice`, or nothing for the main model.
    public var key: String { "humanist.chat.model.\(rawValue)" }
}

/// The model that answers: one of Claude's, or one in Ollama.
public struct ChatModelChoice: RawRepresentable, Hashable, Sendable {
    public let backend: ChatBackend
    /// Used only with `.localOllama`.
    public let ollamaModel: String

    public static let separateKey = "humanist.chat.separateModels"
    private static let ollamaPrefix = "ollama:"

    public init(backend: ChatBackend, ollamaModel: String = "") {
        self.backend = backend
        self.ollamaModel = backend == .localOllama ? ollamaModel : ""
    }

    public init?(rawValue: String) {
        if rawValue.hasPrefix(Self.ollamaPrefix) {
            let model = String(rawValue.dropFirst(Self.ollamaPrefix.count))
            guard !model.isEmpty else { return nil }
            self.init(backend: .localOllama, ollamaModel: model)
        } else if let backend = ChatBackend(rawValue: rawValue), backend != .localOllama {
            self.init(backend: backend)
        } else {
            return nil
        }
    }

    public var rawValue: String {
        backend == .localOllama ? Self.ollamaPrefix + ollamaModel : backend.rawValue
    }

    /// The model for every chat that has none of its own.
    public static func main(defaults: UserDefaults = .standard) -> ChatModelChoice {
        let model = defaults.string(forKey: "humanist.chat.ollamaModel") ?? ""
        return ChatModelChoice(
            backend: defaults.string(forKey: "humanist.chat.backend").flatMap(ChatBackend.init)
                // Before there was a choice of models there was a switch for Sonnet.
                ?? (defaults.bool(forKey: "humanist.chat.useSonnet") ? .cloudSonnet : .cloudHaiku),
            ollamaModel: model.isEmpty ? LocalChatSuggestion.standardModel : model
        )
    }

    /// Read for each question, so that a change in Settings counts at once.
    public static func current(
        for kind: ChatKind, defaults: UserDefaults = .standard
    ) -> ChatModelChoice {
        guard defaults.bool(forKey: separateKey),
              let own = defaults.string(forKey: kind.key).flatMap(ChatModelChoice.init)
        else { return main(defaults: defaults) }
        return own
    }

    /// The local models in use, each once.
    public static func localModels(in choices: [ChatModelChoice]) -> [String] {
        var seen = Set<String>()
        return choices.filter { $0.backend == .localOllama }
            .map { OllamaModel.fullName($0.ollamaModel) }
            .filter { seen.insert($0).inserted }
    }
}
