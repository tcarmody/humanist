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
            if models.status == .ready, !models.suggestions.isEmpty {
                DisclosureGroup("Suggested models for this Mac") {
                    SuggestedModels(models: models)
                }
            }
            DisclosureGroup("Use another model by name") {
                TextField("Name", text: $model, prompt: Text("for example qwen3.5:9b"))
                Link("Newest models with tool use on ollama.com", destination: Self.newestURL)
                    .font(.callout)
            }
            Button("Set Up Local Chat…") { showingSetup = true }
                .sheet(isPresented: $showingSetup) {
                    OllamaSetupSheet(isPresented: $showingSetup, modelTag: model)
                }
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
                Text(Self.title(of: installed)).tag(installed.name)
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

    static func title(of model: OllamaModel) -> String {
        let size = model.isCloud
            ? "cloud"
            : ByteCountFormatter.string(fromByteCount: model.sizeBytes, countStyle: .file)
        let search = model.usesTools == false ? ", no search" : ""
        return "\(model.name) (\(size)\(search))"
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

/// Models worth downloading that this Mac has room for.
struct SuggestedModels: View {
    @ObservedObject var models: LocalChatModels

    var body: some View {
        ForEach(models.suggestions) { suggestion in
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(suggestion.name) (\(suggestion.downloadGB.formatted()) GB)")
                    Remark(text: suggestion.note)
                    if let error = models.downloadErrors[suggestion.name] {
                        Text("The download failed. \(error)")
                            .font(.callout)
                            .foregroundStyle(.red)
                    }
                }
                Spacer()
                if let progress = models.downloads[suggestion.name] {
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
