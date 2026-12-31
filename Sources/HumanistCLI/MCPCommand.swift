import AI
import ArgumentParser
import Foundation
import LibraryIndexing

/// `humanist-cli mcp` — lets Claude and other AI apps look things up in the
/// library. The app starts it and talks to it over standard input and output.
struct MCPCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve the library to Claude and other AI apps (Model Context Protocol).",
        discussion: """
        Started by the AI app, not by hand. Tools: search_library, find_text, \
        list_books, list_chapters, read_passages and cite_passage. All of them only read.
        """
    )

    @Option(name: .long, help: "Path to library.json. Defaults to the app's catalog.")
    var catalog: String?

    @Option(name: .long, help: "Path to the text index. Defaults to the app's.")
    var index: String?

    @Option(name: .long, help: "Path to the Embeddings folder. Defaults to the app's.")
    var storeRoot: String?

    func run() async throws {
        guard let catalogURL = catalog.map({ URL(fileURLWithPath: $0) })
                ?? CLILibraryLocation.defaultCatalogURL() else {
            throw ValidationError(
                "No library found. Pass --catalog to point at your library.json."
            )
        }
        let server = LibraryMCPServer(
            tools: LibraryTools(
                catalog: catalogURL,
                sidecars: EmbeddingsSidecarStore(
                    baseDirectory: storeRoot.map { URL(fileURLWithPath: $0) }
                ),
                fullText: index.map { URL(fileURLWithPath: $0) } ?? FullTextIndex.defaultURL,
                makeBackend: { try await AppEmbeddingBackend.make() }
            ),
            appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
                ?? HumanistCLI.configuration.version
        )
        // Ends when the app closes its side.
        while let line = readLine() {
            guard !line.isEmpty, let answer = await server.answer(Data(line.utf8)) else { continue }
            try FileHandle.standardOutput.write(contentsOf: answer + Data("\n".utf8))
        }
    }
}

/// The embedding model chosen in the app's settings, which is the one its
/// books are indexed with. The same rules as the app's `BackendResolver`,
/// read from the app's own settings.
private enum AppEmbeddingBackend {
    static func make() async throws -> any EmbeddingBackend {
        let app = CLILibraryLocation.appBundleID
        let settings = UserDefaults(suiteName: app) ?? .standard
        func value(_ key: String) -> String? {
            settings.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 }
        }
        let choice = value(EmbeddingBackendChoice.userDefaultsKey)
            .flatMap(EmbeddingBackendChoice.init(rawValue:)) ?? .appleNL
        switch choice {
        case .appleNL:
            guard let backend = NLSentenceEmbeddingBackend(language: .english) else {
                throw EmbeddingError.backendUnavailable("Apple's English model isn't installed")
            }
            return backend
        case .ollama:
            return try await OllamaEmbeddingBackend.make(
                model: value("humanist.chat.ollamaEmbeddingModel")
                    ?? EmbeddingBackendChoice.defaultOllamaModel
            )
        case .voyage:
            return try await VoyageEmbeddingBackend.make(
                model: value("humanist.chat.voyageModel") ?? "voyage-4",
                keyStore: VoyageAPIKeyStore(service: "\(app).voyage-api-key")
            )
        case .gemini:
            let model = value("humanist.chat.geminiModel") ?? ""
            let dimensions = settings.integer(forKey: "humanist.chat.geminiOutputDimensionality")
            return try await GeminiEmbeddingBackend.make(
                model: model.isEmpty || model == "gemini-embedding-002"
                    ? "gemini-embedding-2" : model,
                outputDimensionality: dimensions > 0 ? dimensions : nil,
                keyStore: GeminiAPIKeyStore(service: "\(app).gemini-api-key")
            )
        }
    }
}
