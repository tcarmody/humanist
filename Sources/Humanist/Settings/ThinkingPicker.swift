import AI
import SwiftUI

/// How long one model thinks before it answers. Each model keeps its own.
struct ThinkingPicker: View {
    let title: String
    let levels: [ChatThinking]
    /// What happens when nothing is chosen; nil when that isn't known.
    let standard: ChatThinking?
    private let isCloud: Bool
    private let key: String

    init(
        title: String = "Thinking", backend: ChatBackend, ollamaModel: String = "",
        levels: [ChatThinking], standard: ChatThinking?
    ) {
        self.title = title
        self.levels = levels
        self.standard = standard
        isCloud = backend != .localOllama
        key = ChatThinking.key(for: backend, ollamaModel: ollamaModel)
    }

    var body: some View {
        // A new identity for each model, so that the stored value is read again.
        StoredPicker(title: title, key: key, levels: levels, standard: standard, isCloud: isCloud).id(key)
    }

    private struct StoredPicker: View {
        let title: String
        @AppStorage private var raw: String
        let levels: [ChatThinking]
        let standard: ChatThinking?
        let isCloud: Bool

        init(
            title: String, key: String, levels: [ChatThinking],
            standard: ChatThinking?, isCloud: Bool
        ) {
            self.title = title
            _raw = AppStorage(wrappedValue: "", key)
            self.levels = levels
            self.standard = standard
            self.isCloud = isCloud
        }

        var body: some View {
            Picker(title, selection: $raw) {
                Text(standard.map { "Default (\($0.title))" } ?? "Default").tag("")
                Divider()
                ForEach(levels, id: \.self) { level in
                    Text(level.title).tag(level.rawValue)
                }
            }
            Text(isCloud
                ? "More thinking can help with questions that compare or weigh things. It takes longer and costs more, because it is billed as output. Kept for each model."
                : "More thinking can help with questions that compare or weigh things, and takes longer, often several times as long. Kept for each model.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
