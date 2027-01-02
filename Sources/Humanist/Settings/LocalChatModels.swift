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

    func model(named name: String) -> OllamaModel? {
        installed.first { OllamaModel.fullName($0.name) == OllamaModel.fullName(name) }
    }

    var suggestions: [LocalChatSuggestion] {
        LocalChatSuggestion.offered(
            installed: installed.map(\.name), memoryGB: Int(memoryBytes >> 30)
        )
    }

    /// What the person should know before choosing this model.
    func remarks(on model: OllamaModel) -> [String] {
        var remarks: [String] = []
        if model.isCloud {
            remarks.append("Runs on Ollama's servers, not on your Mac. Your questions, and the passages or draft they are about, are sent there.")
        } else if !LocalChatSuggestion.fits(sizeBytes: model.sizeBytes, memoryBytes: memoryBytes) {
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
