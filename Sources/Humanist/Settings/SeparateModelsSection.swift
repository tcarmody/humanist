import AI
import SwiftUI

/// A model of its own for each kind of chat, in place of the main one.
struct SeparateModelsSection: View {
    /// What is set above, for the chats without a model of their own.
    let main: ChatModelChoice
    @ObservedObject var models: LocalChatModels = .shared

    @AppStorage(ChatModelChoice.separateKey) private var isOn = false
    @AppStorage(ChatKind.book.key) private var book = ""
    @AppStorage(ChatKind.library.key) private var library = ""
    @AppStorage(ChatKind.writing.key) private var writing = ""

    var body: some View {
        Section {
            Toggle("Use a different model for each kind of chat", isOn: $isOn)
                .task { await models.refresh() }
                // Asked here, because a menu that isn't known yet has no row.
                .task(id: installedInUse) {
                    for name in installedInUse { await models.askAboutThinking(of: name) }
                }
            if isOn {
                ForEach(ChatKind.allCases) { kind in
                    picker(for: kind)
                }
                ForEach(ownChoices, id: \.self) { choice in
                    SeparateModelThinking(choice: choice, models: models)
                }
                if let warning = models.memoryWarning(for: localModels) {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } footer: {
            if !isOn {
                Text("With two local models, this takes a lot of memory.")
            }
        }
    }

    private func stored(_ kind: ChatKind) -> Binding<String> {
        switch kind {
        case .book: $book
        case .library: $library
        case .writing: $writing
        }
    }

    private func choice(for kind: ChatKind) -> ChatModelChoice {
        ChatModelChoice(rawValue: stored(kind).wrappedValue) ?? main
    }

    private var localModels: [String] {
        ChatModelChoice.localModels(in: ChatKind.allCases.map(choice(for:)))
    }

    /// The local models in use that Ollama has.
    private var installedInUse: [String] {
        guard isOn else { return [] }
        return localModels.filter { models.model(named: $0) != nil }
    }

    /// The models that the thinking level above isn't for.
    private var ownChoices: [ChatModelChoice] {
        func key(_ choice: ChatModelChoice) -> String {
            ChatThinking.key(for: choice.backend, ollamaModel: choice.ollamaModel)
        }
        var seen: Set = [key(main)]
        return ChatKind.allCases.map(choice(for:)).filter { seen.insert(key($0)).inserted }
    }

    private func picker(for kind: ChatKind) -> some View {
        let value = stored(kind)
        return Picker(kind.title, selection: value) {
            Text("Same as main model").tag("")
            Divider()
            ForEach([ChatBackend.cloudHaiku, .cloudSonnet]) { backend in
                Text(backend.displayName).tag(ChatModelChoice(backend: backend).rawValue)
            }
            Divider()
            ForEach(models.installed) { model in
                Text(models.title(of: model)).tag(
                    ChatModelChoice(backend: .localOllama, ollamaModel: model.name).rawValue
                )
            }
            // Removed since, or Ollama isn't running.
            if let own = ChatModelChoice(rawValue: value.wrappedValue),
               own.backend == .localOllama,
               !models.installed.contains(where: { $0.name == own.ollamaModel }) {
                Text(models.status == .ready ? "\(own.ollamaModel) (not installed)" : own.ollamaModel).tag(own.rawValue)
            }
        }
    }
}

/// The thinking level of a model that only some chats use.
private struct SeparateModelThinking: View {
    let choice: ChatModelChoice
    @ObservedObject var models: LocalChatModels

    var body: some View {
        switch choice.backend {
        case .cloudHaiku, .cloudSonnet:
            ThinkingPicker(
                title: "Thinking, \(choice.backend.displayName)", backend: choice.backend,
                levels: ChatThinking.cloudLevels, standard: .off
            )
        case .localOllama:
            if let thinking = models.thinking[OllamaModel.fullName(choice.ollamaModel)] {
                ThinkingPicker(
                    title: "Thinking, \(choice.ollamaModel)",
                    backend: .localOllama, ollamaModel: choice.ollamaModel,
                    levels: thinking.levels,
                    standard: LocalChatSuggestion.named(choice.ollamaModel)?.thinking
                        ?? thinking.own
                )
            }
        }
    }
}
