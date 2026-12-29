import Foundation
import CoreGraphics

/// Where Surya 2.5 and what it needs are installed. It lives in its own
/// folder, so that no other installation of Surya changes it.
public struct Surya2Installation: Sendable, Equatable {
    public let python: URL
    public let llamaServer: URL
    public let model: URL
    public let projector: URL
    public let script: URL

    /// Tested version of the `surya-ocr` package.
    public static let packageVersion = "0.24.1"
    /// Tested build of llama.cpp. Others may not run the model: Homebrew's
    /// in June 2026 stopped each page after a few words.
    static let llamaBuild = "b13792"
    static let llamaChecksum =
        "9a8e82addf5aefb2f08de4264abaa7f9cf4647c045371f86dd74c5feba30abd2"
    static let modelFile = "surya-2.5.gguf"
    static let projectorFile = "surya-2.5-mmproj.gguf"

    /// `HUMANIST_SURYA2_DIR` points tests at another copy.
    public static var directory: URL {
        if let path = ProcessInfo.processInfo.environment["HUMANIST_SURYA2_DIR"],
           !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Humanist/Surya 2.5", isDirectory: true)
    }

    /// Nil when any part is missing.
    public static func detect(
        in directory: URL = Self.directory,
        script: URL? = Self.bundledScript()
    ) -> Surya2Installation? {
        let files = FileManager.default
        guard let script else { return nil }
        let found = Surya2Installation(
            python: directory.appendingPathComponent("venv/bin/python"),
            llamaServer: directory.appendingPathComponent("llama.cpp/llama-server"),
            model: directory.appendingPathComponent(modelFile),
            projector: directory.appendingPathComponent(projectorFile),
            script: script
        )
        guard files.isExecutableFile(atPath: found.python.path),
              files.isExecutableFile(atPath: found.llamaServer.path),
              files.fileExists(atPath: found.model.path),
              files.fileExists(atPath: found.projector.path)
        else { return nil }
        return found
    }

    /// One command that installs everything. Safe to run again: a
    /// download that stopped halfway carries on. The model gets its
    /// final name only once it is complete.
    public static var installCommand: String {
        let source = "https://huggingface.co/datalab-to/surya-ocr-2.5-gguf/resolve/main"
        func download(_ file: String) -> String {
            "{ [ -f \(file) ] || { curl -fL -C - -o \(file).part \(source)/\(file) && mv \(file).part \(file); }; }"
        }
        let llama = "https://github.com/ggml-org/llama.cpp/releases/download/"
            + "\(llamaBuild)/llama-\(llamaBuild)-bin-macos-arm64.tar.gz"
        return [
            "export PATH=\"$HOME/.local/bin:/opt/homebrew/bin:$PATH\"",
            "{ command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | sh; }",
            "mkdir -p \"$HOME/Library/Application Support/Humanist/Surya 2.5\"",
            "cd \"$HOME/Library/Application Support/Humanist/Surya 2.5\"",
            "uv venv --allow-existing --python 3.12 venv",
            "uv pip install --python venv/bin/python surya-ocr==\(packageVersion)",
            "curl -fL -o llama.tar.gz \(llama)",
            "echo '\(llamaChecksum)  llama.tar.gz' | shasum -a 256 -c",
            "mkdir -p llama.cpp",
            "tar -xzf llama.tar.gz --strip-components 1 -C llama.cpp",
            "rm llama.tar.gz",
            download(projectorFile),
            download(modelFile),
            "echo 'Surya 2.5 is ready.'",
        ].joined(separator: " && ")
    }

    public static func bundledScript() -> URL? {
        bundledScript(
            resources: Bundle.main.resourceURL,
            executable: Bundle.main.executableURL
                ?? URL(fileURLWithPath: CommandLine.arguments[0])
        )
    }

    /// In the app's resources, next to an installed command-line tool
    /// (`bin/humanist-cli` and `share/humanist-cli`), or in the source
    /// folder for local builds and tests.
    static func bundledScript(resources: URL?, executable: URL) -> URL? {
        var folder = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        var candidates = [
            resources?.appendingPathComponent("surya2-sidecar/sidecar.py"),
            folder.deletingLastPathComponent()
                .appendingPathComponent("share/humanist-cli/surya2-sidecar/sidecar.py"),
        ].compactMap { $0 }
        for _ in 0..<8 {
            candidates.append(folder.appendingPathComponent("Sidecars/surya2/sidecar.py"))
            folder.deleteLastPathComponent()
        }
        return candidates.first {
            FileManager.default.fileExists(atPath: $0.path)
        }
    }
}

/// One page as Surya 2.5 read it.
public struct Surya2Page: Sendable, Equatable {
    public struct Block: Sendable, Equatable {
        /// Surya's own label, such as `Text`, `Table` or `PageHeader`.
        public var label: String
        /// Normalized page coordinates, bottom-left origin.
        public var box: CGRect
        /// Balanced HTML. Empty for pictures.
        public var html: String
        /// The model gave up on this block; `html` may be cut short.
        public var failed: Bool

        public init(label: String, box: CGRect, html: String, failed: Bool = false) {
            self.label = label
            self.box = box
            self.html = html
            self.failed = failed
        }
    }

    /// In reading order.
    public var blocks: [Block]

    public init(blocks: [Block]) {
        self.blocks = blocks
    }
}

public protocol Surya2PageReading: Sendable {
    /// Loads the model. Throws when Surya 2.5 can't run on this Mac.
    func prepare() async throws
    func readPage(imageURL: URL) async throws -> Surya2Page
}

/// The running Surya 2.5 sidecar. Unlike `SidecarBridge` it takes
/// several requests at once, which more than doubles pages per minute.
/// The sidecar ends by itself when idle and is started again on demand.
public actor Surya2Connection: Surya2PageReading {
    public static let shared = Surya2Connection()

    public enum Failure: Error, LocalizedError, Equatable {
        case notInstalled
        case ended
        case failed(String)
        case badReply

        public var errorDescription: String? {
            switch self {
            case .notInstalled:
                return "Surya 2.5 isn't installed. Choose it in the OCR Engine menu to set it up, or pick another engine."
            case .ended: return "Surya 2.5 stopped unexpectedly."
            case .failed(let message): return "Surya 2.5 failed: \(message)"
            case .badReply: return "Surya 2.5 sent a reply Humanist can't read."
            }
        }
    }

    /// Pages read at the same time. Each one needs about 1 GB more.
    public static let concurrentPages: Int = {
        switch ProcessInfo.processInfo.physicalMemory >> 30 {
        case 32...: return 4
        case 16...: return 2
        default: return 1
        }
    }()

    private struct Running {
        let process: Process
        let input: FileHandle
        var waiting: [Int: CheckedContinuation<Data, any Error>] = [:]
    }

    private let installation: @Sendable () -> Surya2Installation?
    private var running: Running?
    private var lastID = 0
    /// Tells replies from an earlier process apart.
    private var generation = 0

    public init(
        installation: @escaping @Sendable () -> Surya2Installation? = { .detect() }
    ) {
        self.installation = installation
    }

    public func prepare() async throws {
        _ = try await request(["op": "start"])
    }

    public func readPage(imageURL: URL) async throws -> Surya2Page {
        let data = try await request(["op": "page", "image_path": imageURL.path])
        guard let page = Self.page(from: data) else { throw Failure.badReply }
        return page
    }

    static func page(from data: Data) -> Surya2Page? {
        struct Reply: Decodable {
            struct Block: Decodable {
                var label: String
                var bbox: [Double]
                var html: String
                var failed: Bool
            }
            var image_size: [Double]
            var blocks: [Block]
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data),
              reply.image_size.count == 2, reply.image_size.allSatisfy({ $0 > 0 }),
              reply.blocks.allSatisfy({ $0.bbox.count == 4 })
        else { return nil }
        let size = CGSize(width: reply.image_size[0], height: reply.image_size[1])
        return Surya2Page(blocks: reply.blocks.map { block in
            let b = block.bbox
            return Surya2Page.Block(
                label: block.label,
                box: Self.normalize(
                    CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1]),
                    in: size
                ),
                html: block.html, failed: block.failed
            )
        })
    }

    /// From pixels and the top left to [0,1] and the bottom left.
    static func normalize(_ box: CGRect, in size: CGSize) -> CGRect {
        CGRect(
            x: box.minX / size.width, y: 1 - box.maxY / size.height,
            width: box.width / size.width, height: box.height / size.height
        )
    }

    public func stop() {
        guard let running else { return }
        // The sidecar stops the model server when it is told to end.
        running.process.terminate()
        end(generation: generation)
    }

    // MARK: - Requests

    private func request(_ fields: [String: String]) async throws -> Data {
        do {
            return try await send(fields)
        } catch Failure.ended {
            // It may have gone idle just as this request was written.
            return try await send(fields)
        }
    }

    private func send(_ fields: [String: String]) async throws -> Data {
        try Task.checkCancellation()
        try startIfNeeded()
        lastID += 1
        let id = lastID
        var message: [String: Any] = fields
        message["id"] = id
        let body = try JSONSerialization.data(withJSONObject: message)
        let reply = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                running?.waiting[id] = continuation
                do {
                    try write(body)
                } catch {
                    end(generation: generation)
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        struct Envelope: Decodable {
            var op: String
            var message: String?
        }
        let envelope = try JSONDecoder().decode(Envelope.self, from: reply)
        if envelope.op == "error" {
            throw Failure.failed(envelope.message ?? "no details")
        }
        return reply
    }

    private func cancel(_ id: Int) {
        running?.waiting.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    // MARK: - Process

    private func startIfNeeded() throws {
        guard running == nil else { return }
        guard let found = installation() else { throw Failure.notInstalled }

        let process = Process()
        process.executableURL = found.python
        process.arguments = ["-u", found.script.path]
        var environment = ProcessInfo.processInfo.environment
        environment.merge([
            "LLAMA_CPP_BINARY": found.llamaServer.path,
            "SURYA_GGUF_LOCAL_MODEL_PATH": found.model.path,
            "SURYA_GGUF_LOCAL_MMPROJ_PATH": found.projector.path,
            "SURYA_INFERENCE_PARALLEL": String(Self.concurrentPages),
            "DISABLE_TQDM": "true",
            "LOGLEVEL": "WARNING",
            // Everything is on disk already.
            "HF_HUB_OFFLINE": "1",
        ]) { $1 }
        process.environment = environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        do {
            try process.run()
        } catch {
            throw Failure.failed(error.localizedDescription)
        }
        // Writing to a sidecar that has ended must fail, not end Humanist.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)

        generation += 1
        running = Running(process: process, input: input.fileHandleForWriting)
        let current = generation
        // Only the thread below uses it. It must own it, because the
        // descriptor closes with the handle.
        nonisolated(unsafe) let replies = output.fileHandleForReading
        Thread.detachNewThread { [weak self] in
            while let frame = Self.readFrame(from: replies.fileDescriptor) {
                Task { [weak self] in await self?.deliver(frame, generation: current) }
            }
            Task { [weak self] in await self?.end(generation: current) }
        }
    }

    private func write(_ body: Data) throws {
        guard let running else { throw Failure.ended }
        var length = UInt32(body.count).bigEndian
        try running.input.write(contentsOf: Data(bytes: &length, count: 4) + body)
    }

    private func deliver(_ frame: Data, generation: Int) {
        struct Envelope: Decodable { var id: Int }
        guard generation == self.generation,
              let id = try? JSONDecoder().decode(Envelope.self, from: frame).id
        else { return }
        running?.waiting.removeValue(forKey: id)?.resume(returning: frame)
    }

    private func end(generation: Int) {
        guard generation == self.generation, let ended = running else { return }
        running = nil
        try? ended.input.close()
        for continuation in ended.waiting.values {
            continuation.resume(throwing: Failure.ended)
        }
    }

    /// Nil at the end of the stream.
    private static func readFrame(from descriptor: Int32) -> Data? {
        guard let header = read(4, from: descriptor) else { return nil }
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        return read(length, from: descriptor)
    }

    private static func read(_ count: Int, from descriptor: Int32) -> Data? {
        var data = Data(count: count)
        var filled = 0
        while filled < count {
            let got = data.withUnsafeMutableBytes { buffer in
                Darwin.read(descriptor, buffer.baseAddress! + filled, count - filled)
            }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { return nil }
            filled += got
        }
        return data
    }
}
