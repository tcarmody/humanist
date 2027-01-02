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

    /// Below this, nothing is suggested.
    public static var leastMemoryGB: Int { all.map(\.memoryGB).min() ?? 0 }

    /// Whether a model of this size leaves a Mac with this much memory room
    /// to work. The model, its working memory and macOS all have to fit.
    public static func fits(sizeBytes: Int64, memoryBytes: UInt64) -> Bool {
        Double(sizeBytes) <= Double(memoryBytes) * 0.7
    }

    /// The model for local chat until the person chooses one.
    public static let standardModel = "gemma4:12b-mlx"

    /// Checked 2027-01-02 on a 32 GB M5 with Scripts/time-local-models.py.
    /// Left out after the same test: qwen3.5:9b and lfm3:1.7b (made things
    /// up), bonsai-2:9b and gemma4:e4b (didn't search when they had to) and
    /// mimo-v2.6:9b (added its own theories).
    public static let all: [LocalChatSuggestion] = [
        .init(
            name: standardModel,
            note: "The quickest of the reliable ones. Now and then it cites the wrong passage.",
            downloadGB: 7.7, memoryGB: 24, thinking: .off
        ),
        .init(
            name: "inkling-2-mini",
            note: "The most careful, and a little slower. Takes about 24 GB of memory while it runs, and up to a minute to load before the first answer.",
            downloadGB: 20.2, memoryGB: 32, thinking: .low
        ),
        .init(
            name: "qwen3.8:27b-mlx",
            note: "Accurate and wordy, and several times slower than the others.",
            downloadGB: 18.2, memoryGB: 32, thinking: .low
        ),
    ]
}
