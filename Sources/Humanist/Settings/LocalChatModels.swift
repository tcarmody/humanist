import AI
import Foundation

/// The chat models Ollama has, and the downloads under way. Shared, so that a
/// download goes on when Settings is closed.
@MainActor
final class LocalChatModels: ObservableObject {
    static let shared = LocalChatModels()

    enum Status: Equatable {
        case looking
        case ready
        case notRunning
        case failed(String)
    }

    @Published private(set) var status: Status = .looking
    @Published private(set) var installed: [OllamaModel] = []
    /// By model name; the value is nil until Ollama says how much there is.
    @Published private(set) var downloads: [String: Double?] = [:]
    @Published private(set) var downloadErrors: [String: String] = [:]

    /// By full model name, for the models that were asked about.
    @Published private(set) var thinking: [String: OllamaThinkingLevels] = [:]

    private let client: OllamaClient
    private var tasks: [String: Task<Void, Never>] = [:]
    private let memoryBytes: UInt64

    init(
        client: OllamaClient = OllamaClient(),
        memoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        self.client = client
        self.memoryBytes = memoryBytes
    }

    func refresh() async {
        do {
            installed = try await client.chatModels()
            status = .ready
        } catch OllamaError.daemonNotReachable {
            installed = []
            status = .notRunning
        } catch {
            installed = []
            status = .failed(error.localizedDescription)
        }
    }

    func askAboutThinking(of name: String) async {
        guard let model = model(named: name) else { return }
        thinking[OllamaModel.fullName(name)] = await client.thinkingLevels(of: model.name)
    }

    func model(named name: String) -> OllamaModel? {
        installed.first { OllamaModel.fullName($0.name) == OllamaModel.fullName(name) }
    }

    var suggestions: [LocalChatSuggestion] {
        LocalChatSuggestion.suited(memoryGB: Int(memoryBytes >> 30))
    }

    func isTooLarge(_ model: OllamaModel) -> Bool {
        !model.isCloud
            && !LocalChatSuggestion.fits(sizeBytes: model.sizeBytes, memoryBytes: memoryBytes)
    }

    /// What to know before two chats use different local models, or nil.
    func memoryWarning(for names: [String]) -> String? {
        let used = names.compactMap(model(named:)).filter { !$0.isCloud }
        guard names.count > 1, used.count > 1 || installed.isEmpty else { return nil }
        let advice = "When you go from one chat to another, Ollama may have to load the other model first. With a large model, that answer can take up to a minute longer."
        guard !used.isEmpty else {
            return "Two local models take a lot of memory. \(advice)"
        }
        let total = used.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let size = Self.size(Double(total) / 1e9)
        let room = LocalChatSuggestion.fits(sizeBytes: total, memoryBytes: memoryBytes)
            ? "" : " Your Mac can't keep them all in its \(memoryBytes >> 30) GB at once."
        return "These local models take a lot of memory: \(size) together, and more while they run.\(room) \(advice)"
    }

    /// How a model is listed: its name, its size, and what speaks against it.
    func title(of model: OllamaModel) -> String {
        var facts = [model.isCloud ? "cloud" : Self.size(Double(model.sizeBytes) / 1e9)]
        if isTooLarge(model) { facts.append("too large for this Mac") }
        if model.usesTools == false { facts.append("can't search") }
        return "\(model.name) (\(facts.joined(separator: ", ")))"
    }

    static func size(_ gigabytes: Double) -> String {
        "\(gigabytes.formatted(.number.precision(.fractionLength(0...1)))) GB"
    }

    /// What the person should know before choosing this model.
    func remarks(on model: OllamaModel) -> [String] {
        var remarks: [String] = []
        if model.isCloud {
            remarks.append("Runs on Ollama's servers, not on your Mac. Your questions, and the passages or draft they are about, are sent there.")
        } else if isTooLarge(model) {
            remarks.append("Too large for this Mac's \(memoryBytes >> 30) GB of memory. Expect it to be very slow or to fail.")
        }
        switch model.usesTools {
        case true?:
            remarks.append("Can search your books again while it answers.")
        case false?:
            remarks.append("Can't search by itself. It answers only from the passages Humanist finds for your question first.")
        case nil:
            break
        }
        if let note = LocalChatSuggestion.named(model.name)?.note { remarks.append(note) }
        return remarks
    }

    func download(_ name: String) {
        guard tasks[name] == nil else { return }
        downloadErrors[name] = nil
        downloads[name] = .some(nil)
        tasks[name] = Task {
            do {
                for try await part in client.pull(model: name) {
                    downloads[name] = .some(part)
                }
                try Task.checkCancellation()
                await refresh()
            } catch {
                if !Task.isCancelled {
                    downloadErrors[name] = error.localizedDescription
                }
            }
            downloads[name] = nil
            tasks[name] = nil
        }
    }

    func stopDownload(_ name: String) {
        tasks[name]?.cancel()
    }
}
