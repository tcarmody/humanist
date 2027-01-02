import AI
import SwiftUI

/// Chooses the model for local chat: what Ollama has installed, and a few
/// worth downloading.
struct LocalModelPicker: View {
    @Binding var model: String
    @ObservedObject var models: LocalChatModels = .shared
    @State private var showingSetup = false

    private static let newestURL = URL(string: "https://ollama.com/search?c=tools&o=newest")!

    var body: some View {
        Group {
            if models.installed.isEmpty {
                LabeledContent("Ollama model", value: model)
            } else {
                picker
            }
            status
            if let thinking = models.thinking[OllamaModel.fullName(model)] {
                ThinkingPicker(
                    backend: .localOllama, ollamaModel: model, levels: thinking.levels,
                    standard: LocalChatSuggestion.named(model)?.thinking ?? thinking.own
                )
            }
            if models.status == .ready, models.suggestions.isEmpty {
                remark("The local models that answered reliably in tests need a Mac with at least \(LocalChatSuggestion.leastMemoryGB) GB of memory. On this Mac, a cloud model will answer better.")
            }
            if models.status == .ready, !models.suggestions.isEmpty {
                DisclosureGroup("Suggested models for this Mac") {
                    SuggestedModels(model: $model, models: models)
                }
            }
            DisclosureGroup("Use another model by name") {
                TextField("Name", text: $model, prompt: Text("for example \(LocalChatSuggestion.standardModel)"))
                Link("Newest models with tool use on ollama.com", destination: Self.newestURL)
                    .font(.callout)
            }
            Button("Set Up Local Chat…") { showingSetup = true }
                .sheet(isPresented: $showingSetup) {
                    OllamaSetupSheet(isPresented: $showingSetup, modelTag: model)
                }
        }
        .task(id: models.model(named: model)) {
            await models.askAboutThinking(of: model)
        }
        .task { await models.refresh() }
        .onChange(of: showingSetup) { _, showing in
            if !showing { Task { await models.refresh() } }
        }
        // Models can also be added or removed in Terminal.
        .onReceive(NotificationCenter.default.publisher(
            for: NSApplication.didBecomeActiveNotification
        )) { _ in
            Task { await models.refresh() }
        }
    }

    private var picker: some View {
        Picker("Ollama model", selection: selection) {
            if models.model(named: model) == nil {
                Text("\(model) (not installed)").tag(model)
            }
            ForEach(models.installed) { installed in
                Text(models.title(of: installed)).tag(installed.name)
            }
        }
    }

    /// The setting may hold "inkling-2-mini" where Ollama says
    /// "inkling-2-mini:latest".
    private var selection: Binding<String> {
        Binding(
            get: { models.model(named: model)?.name ?? model },
            set: { model = $0 }
        )
    }

    @ViewBuilder
    private var status: some View {
        switch models.status {
        case .looking:
            remark("Looking for installed models…")
        case .notRunning:
            remark("Ollama isn't running, so its models can't be listed. Open Ollama, or use Set Up Local Chat if you don't have it.")
        case .failed(let message):
            remark("Couldn't list the installed models. \(message)")
        case .ready:
            if let installed = models.model(named: model) {
                remark(models.remarks(on: installed).joined(separator: " "))
            } else {
                remark("\(model) isn't installed. Choose an installed model, or download one.")
            }
        }
    }

    private func remark(_ text: String) -> some View { Remark(text: text) }
}

private struct Remark: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Models worth using that this Mac has room for, whether it has them or not.
struct SuggestedModels: View {
    @Binding var model: String
    @ObservedObject var models: LocalChatModels

    var body: some View {
        Remark(text: "Chosen after a test with library chat's own instructions. All of them can search your books again while they answer.")
        ForEach(models.suggestions) { suggestion in
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(suggestion.name) (\(LocalChatModels.size(suggestion.downloadGB)))")
                    Remark(text: suggestion.note)
                    if let error = models.downloadErrors[suggestion.name] {
                        Text("The download failed. \(error)")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
                Spacer()
                if let installed = models.model(named: suggestion.name) {
                    if models.model(named: model) == installed {
                        Text("In use").foregroundStyle(.secondary)
                    } else {
                        Button("Use") { model = installed.name }
                            .accessibilityLabel("Use \(suggestion.name)")
                    }
                } else if let progress = models.downloads[suggestion.name] {
                    ProgressView(value: progress).frame(width: 90)
                    Button("Stop") { models.stopDownload(suggestion.name) }
                } else {
                    Button("Download") { models.download(suggestion.name) }
                        .accessibilityLabel("Download \(suggestion.name)")
                }
            }
        }
    }
}
