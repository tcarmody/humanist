import Foundation

/// A local model worth suggesting for chat. A short list, checked by hand:
/// Ollama has no way to ask for its library, and "newest" alone would suggest
/// models made for writing code or too large for a Mac.
public struct LocalChatSuggestion: Sendable, Identifiable, Equatable {
    public let name: String
    /// What it is good for, and what it isn't.
    public let note: String
    /// Size of the download, in GB, as ollama.com gives it for a Mac.
    public let downloadGB: Double
    /// The least memory a Mac should have for it, in GB.
    public let memoryGB: Int
    /// How long it should think when the person hasn't chosen: set where
    /// answers were as good with less. Nil leaves it to the model.
    public var thinking: ChatThinking? = nil

    public var id: String { name }

    public static func named(_ name: String) -> LocalChatSuggestion? {
        all.first { OllamaModel.fullName($0.name) == OllamaModel.fullName(name) }
    }

    /// What to suggest on a Mac with this much memory.
    public static func suited(memoryGB: Int) -> [LocalChatSuggestion] {
        all.filter { $0.memoryGB <= memoryGB }
    }

    /// Whether a model of this size leaves a Mac with this much memory room
    /// to work. The model, its working memory and macOS all have to fit.
    public static func fits(sizeBytes: Int64, memoryBytes: UInt64) -> Bool {
        Double(sizeBytes) <= Double(memoryBytes) * 0.7
    }

    public static let all: [LocalChatSuggestion] = [
        .init(name: "lfm3:1.7b", note: "Very small and quick.", downloadGB: 1.7, memoryGB: 8),
        .init(name: "bonsai-2:9b", note: "Small.", downloadGB: 3.2, memoryGB: 8),
        .init(name: "gemma4:12b-mlx", note: "Lighter.", downloadGB: 7.7, memoryGB: 16),
        .init(name: "mimo-v2.6:9b", note: "Lighter.", downloadGB: 8.7, memoryGB: 16),
        .init(name: "inkling-2-mini", note: "Thorough, but slow.", downloadGB: 20, memoryGB: 32),
    ]
}
