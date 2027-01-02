import Foundation

/// A model Ollama has on this Mac, as far as choosing one for chat needs it.
public struct OllamaModel: Sendable, Identifiable, Equatable {
    public let name: String
    public let sizeBytes: Int64
    /// What Ollama says the model can do ("completion", "tools", "thinking",
    /// "vision", "embedding"). Nil when it didn't say.
    public let capabilities: Set<String>?
    /// Runs on Ollama's servers although it is in the local list.
    public let isCloud: Bool

    public var id: String { name }

    public init(name: String, sizeBytes: Int64, capabilities: Set<String>?, isCloud: Bool) {
        self.name = name
        self.sizeBytes = sizeBytes
        self.capabilities = capabilities
        self.isCloud = isCloud
    }

    /// Nil when Ollama didn't say.
    public var usesTools: Bool? { capabilities.map { $0.contains("tools") } }

    /// Embedding models are in the same list and can't answer.
    public var canChat: Bool { capabilities?.contains("completion") ?? true }

    /// Ollama adds ":latest" to a name without a tag.
    public static func fullName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let last = trimmed.split(separator: "/").last ?? ""
        return trimmed.isEmpty || last.contains(":") ? trimmed : trimmed + ":latest"
    }
}

public extension OllamaClient {

    /// The installed models that can chat, by name.
    func chatModels() async throws -> [OllamaModel] {
        let tags = try await modelTags()
        let models = await withTaskGroup(of: OllamaModel.self) { group in
            for tag in tags {
                group.addTask {
                    var capabilities = tag.capabilities
                    // Older versions of Ollama say it only per model.
                    if capabilities == nil {
                        capabilities = await self.capabilities(of: tag.name)
                    }
                    return OllamaModel(
                        name: tag.name,
                        sizeBytes: tag.size ?? 0,
                        capabilities: capabilities.map(Set.init),
                        isCloud: tag.remote_host?.isEmpty == false
                    )
                }
            }
            var found: [OllamaModel] = []
            for await model in group { found.append(model) }
            return found
        }
        return models.filter(\.canChat).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func modelTags() async throws -> [ModelTag] {
        let request = URLRequest(
            url: config.baseURL.appendingPathComponent("api/tags"), timeoutInterval: 5
        )
        guard let (data, response) = try? await URLSession.shared.data(for: request) else {
            throw OllamaError.daemonNotReachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else { throw OllamaError.serverError(status: status, message: nil) }
        do {
            return try JSONDecoder().decode(ModelTags.self, from: data).models
        } catch {
            throw OllamaError.decode(String(describing: error))
        }
    }

    private func capabilities(of model: String) async -> [String]? {
        await details(of: model)?.capabilities
    }

    /// How long this model can be told to think; nil when it can't be.
    func thinkingLevels(of model: String) async -> OllamaThinkingLevels? {
        guard let thinking = await details(of: model)?.thinking, thinking.levels.count > 1
        else { return nil }
        return thinking
    }

    private func details(of model: String) async -> ModelDetails? {
        guard let request = try? post("api/show", ["model": model], timeout: 10),
              let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return try? JSONDecoder().decode(ModelDetails.self, from: data)
    }

    /// Downloads a model. Yields how much of it is here, from 0 to 1, or nil
    /// while that isn't known. Stopping keeps what was loaded for next time.
    nonisolated func pull(model: String) -> AsyncThrowingStream<Double?, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.runPull(model: model) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runPull(model: String, progress: (Double?) -> Void) async throws {
        let request = try post("api/pull", ["model": model], timeout: config.requestTimeout)
        let (bytes, response): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request)
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw OllamaError.daemonNotReachable
        }
        var counter = PullCounter()
        var succeeded = false
        for try await line in bytes.lines {
            guard let frame = try? JSONDecoder().decode(
                PullFrame.self, from: Data(line.utf8)
            ) else { continue }
            if let message = frame.error {
                throw OllamaError.serverError(
                    status: (response as? HTTPURLResponse)?.statusCode ?? -1, message: message
                )
            }
            if frame.status == "success" { succeeded = true }
            progress(counter.add(frame))
        }
        try Task.checkCancellation()
        guard succeeded else { throw OllamaError.decode("the download ended early") }
    }

    private func post(
        _ path: String, _ body: [String: String], timeout: TimeInterval
    ) throws -> URLRequest {
        var request = URLRequest(
            url: config.baseURL.appendingPathComponent(path), timeoutInterval: timeout
        )
        request.httpMethod = "POST"
        request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        return request
    }
}

private struct ModelTags: Decodable { let models: [ModelTag] }

private struct ModelTag: Decodable, Sendable {
    let name: String
    let size: Int64?
    let capabilities: [String]?
    let remote_host: String?
}

private struct ModelDetails: Decodable {
    let capabilities: [String]?
    let thinking: OllamaThinkingLevels?
}

/// One line of the answer to `/api/pull`.
struct PullFrame: Decodable {
    var status: String?
    var digest: String?
    var total: Int64?
    var completed: Int64?
    var error: String?
}

/// A model comes in several files, each with its own count.
struct PullCounter {
    private var files: [String: (total: Int64, completed: Int64)] = [:]
    private var highest = 0.0

    mutating func add(_ frame: PullFrame) -> Double? {
        if let digest = frame.digest, let total = frame.total {
            files[digest] = (total, frame.completed ?? 0)
        }
        let total = files.values.reduce(0) { $0 + $1.total }
        guard total > 0 else { return nil }
        // A file that is only now announced would move the bar back.
        highest = max(highest, Double(files.values.reduce(0) { $0 + $1.completed }) / Double(total))
        return highest
    }
}
