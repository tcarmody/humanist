import Foundation
import LibraryIndexing
import AI
import EPUB

/// Chat session scoped to the entire library — sibling of
/// `BookChatViewModel` for the case where the user wants to query
/// the corpus without picking an anchor book first. Lives on the
/// library window; persists its transcript independently from the
/// per-book transcripts so the conversations don't interleave.
///
/// Reuses the heavy infrastructure that `R-Chat-Embeddings` and
/// `R-Chat-Graph-Lite` introduced — `LibraryEmbeddingIndex`,
/// `LibraryKeywordIndex`, the alias dictionary, the cloud / Ollama
/// clients, the citation parser. Skips per-book concerns: no
/// hierarchy preamble (no single book to TOC), no scope picker (the
/// scope is always library), no embedding-build banner (the
/// retrieval index reads from already-built sidecars).
@MainActor
final class LibraryChatViewModel: ObservableObject {
    @Published private(set) var messages: [BookChatMessage] = []
    @Published var input: String = ""
    @Published private(set) var isThinking: Bool = false
    @Published var errorMessage: String?
    @Published private(set) var libraryStatus: LibraryStatus = .idle
    /// Short status string surfaced while the agentic loop is
    /// dispatching a `search_library` tool call. Cleared when the
    /// loop returns to model-thinking or finishes entirely. The
    /// chat pane uses it to replace the generic "Thinking…"
    /// spinner label so the user sees what the model is actually
    /// doing during the non-streaming tool rounds.
    @Published private(set) var toolStatus: String?
    /// Surfaced when retrieval fell back from the user-selected
    /// embedding backend to NLEmbedding (e.g. the Ollama daemon
    /// isn't running, the Voyage key was rotated, the network's
    /// out). Cleared on the next successful send.
    @Published private(set) var fallbackNote: String?
    /// Long-form synthesis mode — see the per-book chat VM for the
    /// full doc-comment. Library scope is where this matters most:
    /// "summarize what my library says about heterotopia" naturally
    /// wants more than a tight paragraph.
    @Published var useLongFormSynthesis: Bool = false
    /// Answer from each book by itself. See `AskEachBook`.
    @Published var asksEachBook: Bool = false
    /// Optional retrieval restriction. When non-nil, library
    /// search and entity matches both filter to the URLs in this
    /// set so the answer comes from just the selected books.
    /// Driven by the Library window's "Chat with Selected" action;
    /// nil = whole library (the federated default).
    @Published private(set) var scopedURLs: Set<URL>?
    /// Display titles for the scoped books, in selection order.
    /// Surfaced in the chat pane's status row so the user sees
    /// which books are participating without opening the picker.
    @Published private(set) var scopedTitles: [String] = []
    /// Books the user excluded mid-conversation via the citation
    /// chip's context menu. Applied to retrieval as a deny-list
    /// (after any active scope's allow-list). Stays scoped to the
    /// session — clearing the chat or app-restart resets.
    @Published private(set) var excludedBookURLs: Set<URL> = []
    /// Display titles for excluded books, parallel to
    /// `excludedBookURLs`. Used to render "Excluded N: X, Y" in
    /// the status banner.
    @Published private(set) var excludedBookTitles: [URL: String] = [:]

    enum LibraryStatus: Equatable {
        case idle
        case building
        case ready(indexed: Int, unindexed: Int, mismatch: Int)
        case failed(String)
    }

    /// Same backend-choice machinery as the per-book chat path —
    /// the user's Settings choice drives both surfaces.
    private var backend: ChatBackend {
        if let raw = UserDefaults.standard.string(forKey: "humanist.chat.backend"),
           let b = ChatBackend(rawValue: raw) {
            return b
        }
        return UserDefaults.standard.bool(forKey: "humanist.chat.useSonnet")
            ? .cloudSonnet : .cloudHaiku
    }

    private var ollamaModel: String {
        // Same defaults switch as BookChatViewModel — qwen3.5:9b
        // ships with tool support so the agentic loop's
        // search_topic / search_library calls actually fire.
        let raw = UserDefaults.standard.string(forKey: "humanist.chat.ollamaModel")
            ?? ""
        return raw.isEmpty ? "qwen3.5:9b" : raw
    }

    private var ollamaEmbeddingModel: String {
        let raw = UserDefaults.standard.string(
            forKey: "humanist.chat.ollamaEmbeddingModel"
        ) ?? ""
        return raw.isEmpty ? EmbeddingBackendChoice.defaultOllamaModel : raw
    }

    private var voyageModel: String {
        let raw = UserDefaults.standard.string(
            forKey: "humanist.chat.voyageModel"
        ) ?? ""
        return raw.isEmpty ? "voyage-4" : raw
    }

    private var geminiModel: String {
        let raw = UserDefaults.standard.string(
            forKey: "humanist.chat.geminiModel"
        ) ?? ""
        // Treat the legacy `-002` default as a synonym for the GA
        // `-2`; mirrors the BookChatViewModel migration logic.
        if raw.isEmpty || raw == "gemini-embedding-002" {
            return "gemini-embedding-2"
        }
        return raw
    }

    private var geminiOutputDimensionality: Int? {
        let raw = UserDefaults.standard.integer(
            forKey: "humanist.chat.geminiOutputDimensionality"
        )
        return raw > 0 ? raw : nil
    }

    private var embeddingBackendChoice: EmbeddingBackendChoice {
        let raw = UserDefaults.standard.string(
            forKey: EmbeddingBackendChoice.userDefaultsKey
        ) ?? EmbeddingBackendChoice.appleNL.rawValue
        return EmbeddingBackendChoice(rawValue: raw) ?? .appleNL
    }

    private let client: AnthropicAPIClient
    private let ollama: OllamaClient
    private let transcriptURL: URL

    /// Live library reference passed in by the Library window after
    /// init. The VM uses this for catalog snapshots during the
    /// federated-index build path; without it, the build path would
    /// have to allocate a fresh `LibraryStore()` per send, which
    /// runs the full `load()` (JSON decode + 2k `fileExists` calls
    /// + relativePath rewrites) synchronously on the main thread —
    /// several seconds per chat send for an iCloud catalog. With a
    /// live reference, catalog access is free. Optional so unit
    /// tests / non-Library-window callers still work.
    weak var library: LibraryStore?

    private var libraryIndex: LibraryEmbeddingIndex?
    /// Per-book BM25 over title + author + section headings. Built
    /// in-memory each session alongside the federated embedding
    /// index — not persisted (the underlying inputs are catalog
    /// metadata + the existing sidecar's hierarchy; building from
    /// them is sub-second even at 2k+ books).
    private var libraryKeywordIndex: LibraryKeywordIndex?
    private var noteVectors: [String: [Float]] = [:]
    private var streamTask: Task<Void, Never>?
    /// Same `nonisolated(unsafe)` justification as the per-book
    /// chat VM: the observer token is opaque, deinit-only, and
    /// has no reachable race.
    private nonisolated(unsafe) var backendChangeObserver: (any NSObjectProtocol)?

    /// Top-K paragraphs returned by retrieval.
    private let maxRetrievedParagraphs = 12
    /// Per-paragraph character cap.
    private let maxParagraphChars = 4_000
    /// Weight of the ranks when keyword and meaning search are combined.
    private let rrfK = HybridRetriever.defaultRRFK
    /// Max turns of history forwarded to the model. User-tunable;
    /// default 10. Set to 0 for unbounded (escape hatch). The cap
    /// keeps both cloud token cost and context-window pressure in
    /// check on long-running sessions — see `trimChatHistory` for
    /// the full rationale.
    private var maxHistoryTurns: Int {
        let stored = UserDefaults.standard
            .object(forKey: "humanist.chat.maxHistoryTurns") as? Int
        return stored ?? 10
    }
    /// Max iterations of tool calls the model can issue per user
    /// turn before we force a final answer. Each iteration is an
    /// extra round-trip; without a cap, a confused model could
    /// loop on `search_library` forever. Default 3 (initial
    /// retrieval + up to 3 model-issued searches = generous).
    /// Set to 0 to disable tool use entirely (model gets only the
    /// initial implicit context, same as before this feature).
    private var agenticMaxIterations: Int {
        let stored = UserDefaults.standard
            .object(forKey: "humanist.chat.agenticMaxIterations") as? Int
        return stored ?? 3
    }

    init(transcriptURL: URL? = nil) {
        let keyStore = AnthropicAPIKeyStore()
        self.client = AnthropicAPIClient(
            apiKeyProvider: { keyStore.read() }
        )
        self.ollama = OllamaClient()
        self.transcriptURL = transcriptURL ?? Self.defaultTranscriptURL()
        self.messages = Self.loadTranscript(from: self.transcriptURL)
        // Drop the federated index when the user changes their
        // embedding backend in Settings — same posture as the
        // per-book chat VMs.
        self.backendChangeObserver = NotificationCenter.default
            .addObserver(
                forName: .humanistEmbeddingBackendChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.invalidateLibraryIndex() }
            }
    }

    deinit {
        streamTask?.cancel()
        if let observer = backendChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Transcript persistence

    /// Library-chat transcript file. Sibling to the per-book
    /// transcripts under `~/Library/Application Support/Humanist/Chats/`,
    /// but with a fixed `library.json` filename rather than a
    /// per-book hash — the library has one chat, not per-book.
    private static func defaultTranscriptURL() -> URL {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        let dir = support
            .appendingPathComponent("Humanist", isDirectory: true)
            .appendingPathComponent("Chats", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true
        )
        return dir.appendingPathComponent("library.json")
    }

    private static func loadTranscript(from url: URL) -> [BookChatMessage] {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let payload = try? Self.decoder.decode(Payload.self, from: data)
        else { return [] }
        return payload.messages.sorted { $0.createdAt < $1.createdAt }
    }

    private func persistTranscript() {
        let payload = Payload(version: 1, messages: messages)
        guard let data = try? Self.encoder.encode(payload) else { return }
        try? data.write(to: transcriptURL, options: .atomic)
    }

    private struct Payload: Codable {
        let version: Int
        let messages: [BookChatMessage]
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    // MARK: - Send path

    /// Whether an answer is still coming, also after its first words.
    var isAnswering: Bool { isThinking || streamTask != nil }

    /// - Parameter draft: What is being written, for the chat beside it.
    func send(about draft: DraftContext? = nil) async {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isThinking else { return }
        // Refuse to send while the vector index is being mutated.
        // Reading sidecars concurrently with a writer gives garbage
        // results (mismatched dimensions, partial JSON, missing
        // entries that were just added), and the writer's per-book
        // publish storm thrashes the view tree at the same time.
        // The chat pane surfaces this via the coordinator's banner
        // separately — this guard is the last line of defense.
        if !VectorIndexCoordinator.shared.isStable {
            let desc = VectorIndexCoordinator.shared.activeDescription
                ?? "Library indexing is in progress"
            errorMessage = "\(desc) — wait for it to finish before sending."
            return
        }
        if let draft { answer(about: draft) }
        input = ""
        errorMessage = nil
        fallbackNote = nil
        appendAndPersist(BookChatMessage(role: .user, text: query))

        isThinking = true
        let chosenBackend = backend
        let task = Task { [weak self] in
            guard let self else { return }
            let resolution = await self.resolveEmbeddingBackend()
            guard let backend = resolution.backend else {
                await MainActor.run {
                    self.appendAndPersist(BookChatMessage(
                        role: .assistant,
                        text: "Couldn't run library retrieval — no embedding backend available."
                    ))
                    self.isThinking = false
                    self.streamTask = nil
                }
                return
            }
            if let note = resolution.fallbackNote {
                await MainActor.run { self.fallbackNote = note }
            }
            let library = await self.buildOrReuseLibraryIndex(backend: backend)
            // A question about a draft has the draft to go by.
            guard library.totalParagraphCount > 0 || draft != nil else {
                await MainActor.run {
                    self.appendAndPersist(BookChatMessage(
                        role: .assistant,
                        text: "No books are indexed for the current backend yet. Open each book's chat pane once to build its index, or run a bulk index from the Library window."
                    ))
                    self.isThinking = false
                    self.streamTask = nil
                }
                return
            }
            // Use the most recent prior user turn as conversational
            // context for the embedding. Without this, a short
            // follow-up like "what about Lacan's own texts?" embeds
            // against ~5 words and cosine search surfaces off-topic
            // paragraphs. Entity / alias matching stays on the bare
            // current query — those are intentionally precise to
            // what the user just asked.
            let priorUserQuery = self.messages.dropLast().reversed()
                .first(where: { $0.role == .user })?.text
            // "What is missing here?" says nothing of the subject.
            let queryForEmbedding = [draft?.brief.subject, priorUserQuery, query]
                .compactMap(\.self).joined(separator: "\n\n")
            let queryVector = await self.embedQuery(
                queryForEmbedding, using: backend
            )
            guard let queryVector else {
                await MainActor.run {
                    self.appendAndPersist(BookChatMessage(
                        role: .assistant,
                        text: "Couldn't embed the query. Try again or switch backends in Settings → AI."
                    ))
                    self.isThinking = false
                    self.streamTask = nil
                }
                return
            }
            if self.asksEachBook {
                await self.askEachBook(
                    query, earlier: priorUserQuery, queryVector: queryVector,
                    in: library, with: chosenBackend
                )
                return
            }
            // Entity + alias boosts. Same gating as the per-book
            // path — when the user disables entity retrieval in
            // Settings, both NER hits and aliases skip.
            let keywordIndex = self.libraryKeywordIndex
            let topK = self.maxRetrievedParagraphs
            let rrfK = self.rrfK
            let scope = self.scopedURLs
            let excluded = self.leftOutURLs
            let maxParaChars = self.maxParagraphChars
            // Heavy retrieval — brute-force cosine across every
            // paragraph in every source, plus entity + alias scans
            // that walk every paragraph. Both are O(library) and
            // dominate the wall time on big libraries. Push them
            // off the main actor so the UI stays live; without this
            // the @MainActor Task inherits actor isolation and the
            // search blocks the event loop for the whole pass.
            let exactHits = await LibraryChatTools.exactPassages(
                for: query, entries: self.library?.entries ?? [],
                scope: scope, excluded: excluded,
                search: LibrarySearchModel.app, limit: topK
            )
            let hits = await Task.detached(priority: .userInitiated) {
                () -> [LibraryEmbeddingIndex.Hit] in
                // BM25 over per-book metadata (title + author +
                // section headings). Surfaces books that match the
                // query on the title/author/headings axis but didn't
                // happen to score high on cosine — the textbook case
                // is an author-name query.
                let keywordHits = keywordIndex?.search(query: query, topK: 20) ?? []
                return library.search(
                    queryVector: queryVector,
                    topK: topK * LibraryEmbeddingIndex.spareHits,
                    names: library.names(in: query),
                    keywordHits: keywordHits,
                    exactHits: exactHits,
                    rrfK: rrfK,
                    restrictTo: scope,
                    excluding: excluded
                )
            }.value
            let resolvedHits = LibraryEmbeddingIndex.selection(
                of: hits, for: query, count: topK
            )
            // Build a per-turn registry so `[book:N]` indices stay
            // consistent across the initial context AND any later
            // tool-result renders. The Ollama path doesn't use tools
            // yet — registry-rendering still works fine for it,
            // there just won't be any subsequent renders.
            let registry = LibraryChatTools.TurnBookRegistry()
            // Library-at-a-glance preamble so the model knows the
            // corpus shape (total books + top authors) rather than
            // treating the initial-retrieval slice as the universe.
            // Computed from the catalog snapshot — instant.
            let overview = LibraryChatTools.LibraryOverview.build(
                from: self.indexedEntries
            )
            let context = LibraryChatTools.renderInitialContext(
                hits: resolvedHits,
                registry: registry,
                maxParaChars: maxParaChars,
                overview: overview
            )
            var notes = ""
            var knownHits = resolvedHits
            if LibraryChatTools.readsNotes, LibraryChatTools.asksAboutNotes(query),
               let found = try? await self.searchNotes(
                   .init(query: query), queryVector: queryVector, backend: backend,
                   registry: registry, scope: scope, excluded: excluded
               ) {
                notes = "\n\n" + found.text
                knownHits += found.hits
            }
            let brief = draft.map { $0.brief.text + "\n\n" } ?? ""
            let userPrompt = brief + context + notes + "\n\nQuestion: " + query

            switch chosenBackend {
            case .cloudHaiku, .cloudSonnet:
                await self.runCloudSendAgentic(
                    userPrompt: userPrompt,
                    initialHits: knownHits,
                    registry: registry,
                    library: library,
                    backend: backend,
                    model: chosenBackend == .cloudSonnet ? .sonnet5_5 : .haiku5_5
                )
            case .localOllama:
                await self.runOllamaSendAgentic(
                    userPrompt: userPrompt,
                    initialHits: knownHits,
                    registry: registry,
                    library: library,
                    backend: backend
                )
            }
        }
        streamTask?.cancel()
        streamTask = task
    }

    /// Wipe the transcript. Doesn't touch the federated index —
    /// rebuilding it is much cheaper than rebuilding per-book
    /// embedding indexes (it's just a sidecar read pass).
    func clear() {
        streamTask?.cancel()
        messages.removeAll()
        errorMessage = nil
        fallbackNote = nil
        try? FileManager.default.removeItem(at: transcriptURL)
    }

    // MARK: - Backend resolution + library index

    private func resolveEmbeddingBackend() async -> (
        backend: (any EmbeddingBackend)?,
        fallbackNote: String?
    ) {
        switch embeddingBackendChoice {
        case .appleNL:
            return (NLSentenceEmbeddingBackend(language: .english), nil)
        case .ollama:
            do {
                let backend = try await OllamaEmbeddingBackend.make(
                    model: ollamaEmbeddingModel
                )
                return (backend, nil)
            } catch {
                let note = "Ollama embedding unavailable (\(error.localizedDescription)). Using Apple NLEmbedding instead."
                return (NLSentenceEmbeddingBackend(language: .english), note)
            }
        case .voyage:
            do {
                let backend = try await VoyageEmbeddingBackend.make(
                    model: voyageModel
                )
                return (backend, nil)
            } catch {
                let note = "Voyage embedding unavailable (\(error.localizedDescription)). Using Apple NLEmbedding instead."
                return (NLSentenceEmbeddingBackend(language: .english), note)
            }
        case .gemini:
            do {
                let backend = try await GeminiEmbeddingBackend.make(
                    model: geminiModel,
                    outputDimensionality: geminiOutputDimensionality
                )
                return (backend, nil)
            } catch {
                let note = "Gemini embedding unavailable (\(error.localizedDescription)). Using Apple NLEmbedding instead."
                return (NLSentenceEmbeddingBackend(language: .english), note)
            }
        }
    }

    private func buildOrReuseLibraryIndex(
        backend: any EmbeddingBackend
    ) async -> LibraryEmbeddingIndex {
        if let cached = libraryIndex,
           cached.backend.identifier == backend.identifier,
           cached.backend.dimension == backend.dimension {
            return cached
        }
        libraryStatus = .building
        // Snapshot entries from the live LibraryStore (zero-cost — just a
        // published array read), then open the digests on a detached task.
        // That takes about a second for thousands of books, and longer when
        // digests have to be made first, so it must not block the main actor.
        //
        // Falls back to a fresh LibraryStore() when no live
        // reference is attached (unit tests / standalone usage).
        let entries = library == nil ? LibraryStore().entries : indexedEntries
        let (index, keywordIndex) = await Task.detached(priority: .userInitiated) {
            (
                LibraryEmbeddingIndex.build(libraryEntries: entries, backend: backend),
                LibraryKeywordIndex(libraryEntries: entries)
            )
        }.value
        libraryIndex = index
        libraryKeywordIndex = keywordIndex
        libraryStatus = .ready(
            indexed: index.stats.indexed,
            unindexed: index.stats.unindexed,
            mismatch: index.stats.backendMismatch
        )
        return index
    }

    /// What a draft adds, while the chat is beside one.
    private var draft: DraftContext?

    /// The books to look in: a draft's own, or all.
    private var indexedEntries: [LibraryEntry] { draft?.books ?? library?.entries ?? [] }

    private func answer(about draft: DraftContext) {
        let urls = { (books: [LibraryEntry]?) in books.map { Set($0.map(\.epubURL)) } }
        let books = urls(draft.books)
        // Only these books are opened, which takes a moment instead of the
        // seconds that a whole library does.
        if self.draft == nil || urls(self.draft?.books) != books { invalidateLibraryIndex() }
        self.draft = draft
        setScope(urls: books, titles: draft.books?.map(\.title) ?? [])
    }

    /// Looking up a topic goes through the whole library, whatever the
    /// scope, so a chat that keeps to a project's books does without.
    private var offeredTools: [Tool] {
        draft == nil ? LibraryChatTools.tools
            : LibraryChatTools.tools.filter { $0.name != "search_topic" }
    }

    /// Force a fresh library-index rebuild on the next send.
    /// Surfaced via the chat pane so the user can pick up
    /// newly-indexed books without quitting the app.
    func invalidateLibraryIndex() {
        libraryIndex = nil
        libraryKeywordIndex = nil
        libraryStatus = .idle
    }

    /// Restrict retrieval to a subset of the library — used by the
    /// Library window's "Chat with Selected" action. `urls` is the
    /// canonical EPUB URL set; `titles` are the display labels for
    /// the chat-pane status row. Pass `nil` / empty to reset to
    /// the whole library.
    func setScope(urls: Set<URL>?, titles: [String]) {
        if let urls, !urls.isEmpty {
            scopedURLs = urls
            scopedTitles = titles
        } else {
            scopedURLs = nil
            scopedTitles = []
        }
    }

    /// Reset retrieval scope to the whole library. Surfaced as a
    /// "Clear" affordance in the chat pane's status row when a
    /// scope is active.
    func clearScope() {
        scopedURLs = nil
        scopedTitles = []
    }

    /// Add a book to the deny-list for the rest of this chat
    /// session. Library retrieval skips it on subsequent sends.
    /// Idempotent — adding the same book twice is a no-op.
    func excludeBook(url: URL, title: String) {
        excludedBookURLs.insert(url)
        excludedBookTitles[url] = title
    }

    /// What a question leaves out: the excluded books and, when the whole
    /// library is asked, papers.
    var leftOutURLs: Set<URL> {
        scopedURLs == nil
            ? excludedBookURLs.union(PaperShelf.shared.leftOutOfChat) : excludedBookURLs
    }

    /// Drop every exclusion. Surfaced as the "Clear" button next
    /// to the exclusion banner in the chat pane.
    func clearExclusions() {
        excludedBookURLs.removeAll()
        excludedBookTitles.removeAll()
    }

    private func embedQuery(
        _ query: String, using backend: any EmbeddingBackend
    ) async -> [Float]? {
        do {
            let vectors = try await backend.embedQuery([query])
            return vectors.first
        } catch {
            return nil
        }
    }

    // MARK: - Asking each book

    private func askEachBook(
        _ question: String, earlier: String?, queryVector: [Float],
        in index: LibraryEmbeddingIndex, with chat: ChatBackend
    ) async {
        defer {
            toolStatus = nil
            isThinking = false
            streamTask = nil
        }
        let entries = library?.entries ?? []
        let excluded = leftOutURLs
        let names = index.names(in: question)

        /// The best passages in these books, or in all.
        func passages(in books: Set<URL>?, count: Int) async -> [LibraryEmbeddingIndex.Hit] {
            let exact = await LibraryChatTools.exactPassages(
                for: question, entries: entries, scope: books, excluded: excluded,
                search: LibrarySearchModel.app, limit: count
            )
            return await Task.detached(priority: .userInitiated) {
                LibraryEmbeddingIndex.selection(
                    of: index.search(
                        queryVector: queryVector,
                        topK: count * LibraryEmbeddingIndex.spareHits,
                        names: names, exactHits: exact,
                        restrictTo: books, excluding: excluded
                    ),
                    for: question, count: count
                )
            }.value
        }

        let scope = scopedURLs
        let chosen = scope.map { scope in
            let urls = Set(scope.map(\.canonicalForFile))
                .subtracting(excluded.map(\.canonicalForFile))
            return entries.filter { urls.contains($0.epubURL.canonicalForFile) }
                .map { AskEachBook.Book(url: $0.epubURL, title: $0.title, author: $0.author) }
        }
        let (books, leftOut) = AskEachBook.books(
            for: await passages(in: scope, count: 200), chosen: chosen
        )

        var answered = 0
        var silent: [AskEachBook.Book] = [], unread: [AskEachBook.Book] = []
        var failed: [AskEachBook.Book] = [], failure: String?, failuresInARow = 0
        do {
            for (number, book) in books.enumerated() {
                toolStatus = "Asking \(number + 1) of \(books.count): \(book.title)…"
                let hits = await passages(in: [book.url], count: AskEachBook.passagesPerBook)
                try Task.checkCancellation()
                guard !hits.isEmpty else {
                    unread.append(book)
                    continue
                }
                let registry = LibraryChatTools.TurnBookRegistry()
                let prompt = AskEachBook.prompt(
                    question: question, earlier: earlier, book: book,
                    passages: LibraryChatTools.renderPassages(
                        hits, registry: registry, maxParaChars: maxParagraphChars
                    )
                )
                let answer: String
                do {
                    answer = try await self.answer(
                        system: AskEachBook.systemPrompt(longForm: useLongFormSynthesis),
                        prompt: prompt, with: chat
                    )
                } catch {
                    try Task.checkCancellation()
                    failed.append(book)
                    failure = error.localizedDescription
                    failuresInARow += 1
                    // The next ones would fail too.
                    if failuresInARow == 2 {
                        failed += books.dropFirst(number + 1)
                        break
                    }
                    continue
                }
                failuresInARow = 0
                try Task.checkCancellation()
                guard let text = AskEachBook.message(for: answer, from: book) else {
                    silent.append(book)
                    continue
                }
                answered += 1
                let message = BookChatMessage(role: .assistant, text: text)
                messages.append(message)
                finalizeAgenticDraft(
                    id: message.id, registry: registry, accumulatedHits: hits
                )
            }
        } catch {
            // Stopped by the user.
            return
        }
        if let closing = AskEachBook.closing(
            answered: answered, silent: silent, unread: unread, leftOut: leftOut,
            failed: failed, error: failure
        ) {
            appendAndPersist(BookChatMessage(role: .assistant, text: closing))
        } else if books.isEmpty {
            appendAndPersist(BookChatMessage(
                role: .assistant, text: "No book has a passage close to this question."
            ))
        }
    }

    /// One answer without tools or history.
    private func answer(
        system: String, prompt: String, with chat: ChatBackend
    ) async throws -> String {
        let maxTokens = useLongFormSynthesis ? 1600 : 800
        switch chat {
        case .cloudHaiku, .cloudSonnet:
            let response = try await client.send(AnthropicMessageRequest(
                model: chat == .cloudSonnet ? .sonnet5_5 : .haiku5_5,
                maxTokens: maxTokens,
                system: .cached(system, ttl: .oneHour),
                messages: [Message(role: .user, content: .plain(prompt))],
                thinking: .disabled,
                tools: nil
            ))
            return response.content.compactMap { block in
                if case .text(let text) = block { text } else { nil }
            }.joined()
        case .localOllama:
            var text = ""
            // The passages are already chosen, so long thinking adds little
            // but takes minutes over all the books.
            for try await event in ollama.chatAgenticStream(
                model: ollamaModel, messages: [.system(system), .user(prompt)], tools: [],
                think: "low"
            ) {
                if case .textDelta(let delta) = event { text += delta }
            }
            return text
        }
    }

    // MARK: - Sending

    /// Cloud send with tool use enabled. Issues an initial request
    /// with `search_library` in the tools list, then dispatches any
    /// `tool_use` blocks the model emits and loops until either the
    /// model returns text-only or `agenticMaxIterations` is hit.
    ///
    /// Non-streaming for v1 — Anthropic's streaming-with-tool-use
    /// surface interleaves block kinds and needs more parser
    /// surgery; landing the agentic loop without that complexity
    /// first lets us validate the retrieval-quality win on its own,
    /// then add streaming as a focused follow-up.
    ///
    /// Tool dispatch reuses the same federated retriever the
    /// initial pass uses (cosine + entity + alias + per-book BM25)
    /// so the model's mid-answer searches get the same quality as
    /// the initial pull. The per-turn `registry` keeps `[book:N]`
    /// indices stable across the initial render + every tool
    /// result, so a citation the model emits at the end resolves
    /// correctly no matter which retrieval surfaced the paragraph.
    private func runCloudSendAgentic(
        userPrompt: String,
        initialHits: [LibraryEmbeddingIndex.Hit],
        registry: LibraryChatTools.TurnBookRegistry,
        library: LibraryEmbeddingIndex,
        backend: any EmbeddingBackend,
        model: CloudModel
    ) async {
        defer {
            isThinking = false
            streamTask = nil
        }
        // Accumulate every hit the model has seen this turn —
        // citation validation runs over the union so a marker
        // pointing into a tool-discovered paragraph still passes.
        var accumulatedHits: [LibraryEmbeddingIndex.Hit] = initialHits
        // Snapshot the state the detached tool-dispatch task will
        // need. Read on @MainActor here so the inner Task.detached
        // closure doesn't have to hop back.
        let keywordIndex = self.libraryKeywordIndex
        let topKDefault = self.maxRetrievedParagraphs
        let rrfK = self.rrfK
        let scope = self.scopedURLs
        let excluded = self.leftOutURLs
        let maxParaChars = self.maxParagraphChars

        let trimmed = trimChatHistory(
            Array(messages.dropLast()), maxTurns: maxHistoryTurns
        )
        var apiMessages = buildAnthropicMessages(
            history: trimmed,
            currentUserPrompt: userPrompt
        )

        let draftId = appendDraftAssistant()
        let maxIterations = agenticMaxIterations
        var iteration = 0

        do {
            while true {
                let request = AnthropicMessageRequest(
                    model: model,
                    maxTokens: useLongFormSynthesis ? 3300 : 2000,
                    system: .cached(systemPrompt, ttl: .oneHour),
                    messages: apiMessages,
                    thinking: .disabled,
                    tools: maxIterations > 0
                        ? offeredTools
                        : nil
                )
                let response = try await client.send(request)
                try Task.checkCancellation()

                // Pull out text + tool_use blocks. Unknown blocks
                // we drop quietly — they're a forward-compat hatch.
                var textChunks: [String] = []
                var toolCalls: [(id: String, name: String, inputJSON: Data)] = []
                for block in response.content {
                    switch block {
                    case .text(let s): textChunks.append(s)
                    case .toolUse(let id, let name, let json):
                        toolCalls.append((id, name, json))
                    case .unknown: break
                    }
                }

                // Append any text the model emitted on this round
                // into the visible draft so the user sees progress
                // even when the model is mid-loop.
                let combinedText = textChunks.joined()
                if !combinedText.isEmpty {
                    appendToDraft(id: draftId, text: combinedText)
                    isThinking = false
                }

                // Final answer reached: either no tool calls or
                // iteration cap hit. Finalize the draft using the
                // registry-derived validity sets so citations are
                // checked against everything the model saw.
                if toolCalls.isEmpty || iteration >= maxIterations {
                    finalizeAgenticDraft(
                        id: draftId,
                        registry: registry,
                        accumulatedHits: accumulatedHits
                    )
                    return
                }

                // Echo the assistant turn's blocks back into the
                // running messages array — the API requires the
                // full assistant turn (including tool_use blocks)
                // to precede the matching tool_result user turn.
                var assistantBlocks: [ContentBlock] = []
                for block in response.content {
                    switch block {
                    case .text(let s):
                        assistantBlocks.append(.text(s, cacheControl: nil))
                    case .toolUse(let id, let name, let json):
                        assistantBlocks.append(.toolUse(id: id, name: name, inputJSON: json))
                    case .unknown: break
                    }
                }
                apiMessages.append(Message(
                    role: .assistant, content: .blocks(assistantBlocks)
                ))

                // Dispatch every tool call from this round in
                // parallel-shaped order (sequential dispatch is
                // simpler and matches how the model expects to read
                // them back; the cost of one extra round-trip is
                // already paid).
                var resultBlocks: [ContentBlock] = []
                for call in toolCalls {
                    let resultText: String
                    let isError: Bool
                    let peekQuery = Self.previewQuery(for: call.inputJSON)
                    toolStatus = switch call.name {
                    case "search_topic": "Looking up topic: \"\(peekQuery)\"…"
                    case "search_notes": "Looking through your notes…"
                    default: "Searching: \"\(peekQuery)\"…"
                    }
                    do {
                        switch call.name {
                        case "search_library":
                            let (text, hits) = try await dispatchSearchLibrary(
                                call: call,
                                library: library,
                                backend: backend,
                                registry: registry,
                                keywordIndex: keywordIndex,
                                topKDefault: topKDefault,
                                rrfK: rrfK,
                                scope: scope,
                                excluded: excluded,
                                maxParaChars: maxParaChars
                            )
                            accumulatedHits.append(contentsOf: hits)
                            resultText = text
                        case "search_topic":
                            resultText = try await dispatchSearchTopic(
                                call: call,
                                registry: registry,
                                backend: backend
                            )
                        case "find_text":
                            let (text, hits) = try await LibraryChatTools.findText(
                                inputJSON: call.inputJSON,
                                entries: self.library?.entries ?? [],
                                scope: scope,
                                excluded: excluded,
                                registry: registry,
                                search: LibrarySearchModel.app,
                                maxParaChars: maxParaChars
                            )
                            accumulatedHits.append(contentsOf: hits)
                            resultText = text
                        case "search_notes":
                            let (text, hits) = try await dispatchSearchNotes(
                                inputJSON: call.inputJSON, backend: backend,
                                registry: registry, scope: scope, excluded: excluded
                            )
                            accumulatedHits.append(contentsOf: hits)
                            resultText = text
                        default:
                            throw LibraryChatToolError.unknownTool(call.name)
                        }
                        isError = false
                    } catch {
                        resultText = "\(call.name) failed: \(error.localizedDescription)"
                        isError = true
                    }
                    toolStatus = nil
                    resultBlocks.append(.toolResult(
                        toolUseID: call.id,
                        content: resultText,
                        isError: isError
                    ))
                }
                iteration += 1
                if iteration == maxIterations {
                    resultBlocks.append(.text(LibraryChatTools.lastRound, cacheControl: nil))
                }
                apiMessages.append(Message(
                    role: .user, content: .blocks(resultBlocks)
                ))
            }
        } catch is CancellationError {
            toolStatus = nil
            removeDraft(id: draftId)
            return
        } catch let error as AnthropicAPIError {
            toolStatus = nil
            replaceDraftWithError(
                id: draftId, message: error.localizedDescription
            )
        } catch {
            toolStatus = nil
            replaceDraftWithError(
                id: draftId, message: error.localizedDescription
            )
        }
    }

    /// Best-effort decode of the model's tool input just to peek
    /// at the `query` for the status indicator. Falls back to a
    /// generic label when the JSON isn't what we expected — the
    /// real decode + error surfacing happens in
    /// `dispatchSearchLibrary` below.
    private static func previewQuery(for inputJSON: Data) -> String {
        guard let obj = try? JSONSerialization.jsonObject(with: inputJSON)
                as? [String: Any],
              let q = obj["query"] as? String, !q.isEmpty
        else { return "library" }
        // Tighten the label so a long query doesn't blow the
        // status line out. 60 chars is plenty for a peek.
        return q.count <= 60 ? q : String(q.prefix(57)) + "…"
    }

    /// Run one `search_library` call from the model. Throws if the
    /// tool name doesn't match, the args don't decode, or the
    /// embed step fails — caller surfaces the throw as a
    /// `tool_result` with `isError: true` so the model can recover
    /// (try a different query, give up gracefully).
    private func dispatchSearchLibrary(
        call: (id: String, name: String, inputJSON: Data),
        library: LibraryEmbeddingIndex,
        backend: any EmbeddingBackend,
        registry: LibraryChatTools.TurnBookRegistry,
        keywordIndex: LibraryKeywordIndex?,
        topKDefault: Int,
        rrfK: Double,
        scope: Set<URL>?,
        excluded: Set<URL>,
        maxParaChars: Int
    ) async throws -> (text: String, hits: [LibraryEmbeddingIndex.Hit]) {
        guard call.name == "search_library" else {
            throw LibraryChatToolError.unknownTool(call.name)
        }
        let args = try JSONDecoder().decode(
            LibraryChatTools.SearchLibraryArgs.self, from: call.inputJSON
        )
        let toolQuery = args.query
        let toolTopK = args.topK ?? topKDefault
        guard let vec = await embedQuery(toolQuery, using: backend) else {
            throw LibraryChatToolError.embedFailed
        }
        let exactHits = await LibraryChatTools.exactPassages(
            for: toolQuery, entries: self.library?.entries ?? [],
            scope: scope, excluded: excluded,
            search: LibrarySearchModel.app, limit: toolTopK
        )
        let hits = await Task.detached(priority: .userInitiated) {
            () -> [LibraryEmbeddingIndex.Hit] in
            let keywordHits = keywordIndex?.search(query: toolQuery, topK: 20) ?? []
            return library.search(
                queryVector: vec,
                topK: toolTopK * LibraryEmbeddingIndex.spareHits,
                names: library.names(in: toolQuery),
                keywordHits: keywordHits,
                exactHits: exactHits,
                rrfK: rrfK,
                restrictTo: scope,
                excluding: excluded
            )
        }.value
        let resolvedHits = LibraryEmbeddingIndex.selection(
            of: hits, for: toolQuery, count: toolTopK
        )
        let text = LibraryChatTools.renderToolResult(
            query: toolQuery,
            hits: resolvedHits,
            registry: registry,
            maxParaChars: maxParaChars
        )
        return (text, resolvedHits)
    }

    /// Dispatcher for `search_topic` (R-Chat-Cross-Corpus
    /// Phase 3). Pulls the `LibraryConceptGraph` from the
    /// process-lifetime cache — first invocation in a session
    /// builds it (~40s on a 2k-book library), subsequent ones
    /// return instantly. Then renders the book-level coverage
    /// for the requested concept via `renderTopicToolResult`,
    /// extending the turn registry so the surfaced books get
    /// stable `[book:N]` indices alongside any books
    /// `search_library` already registered this turn.
    ///
    /// `backend` is unused but kept on the signature for symmetry
    /// with `dispatchSearchLibrary`; it would be needed if we
    /// added a vector-based concept fuzzy-match path (rather
    /// than the current string-based one).
    private func dispatchSearchTopic(
        call: (id: String, name: String, inputJSON: Data),
        registry: LibraryChatTools.TurnBookRegistry,
        backend: any EmbeddingBackend
    ) async throws -> String {
        guard call.name == "search_topic" else {
            throw LibraryChatToolError.unknownTool(call.name)
        }
        let args = try JSONDecoder().decode(
            LibraryChatTools.SearchTopicArgs.self, from: call.inputJSON
        )
        let bookLimit = args.bookLimit ?? 8
        guard let library = self.library else {
            throw LibraryChatToolError.libraryUnavailable
        }
        let entries = library.entries
        let identifier = backend.identifier
        let graph = await LibraryConceptGraphCache.shared.graph(
            libraryEntries: entries,
            backendIdentifier: identifier
        )
        // Author lookup: walk the catalog once and project URL →
        // author so the renderer can label new books in the
        // tool_result with their authors (matches search_library's
        // shape).
        var authorByURL: [URL: String] = [:]
        for entry in entries {
            if let author = entry.author, !author.isEmpty {
                authorByURL[entry.epubURL] = author
            }
        }
        return LibraryChatTools.renderTopicToolResult(
            topic: args.topic,
            graph: graph,
            registry: registry,
            bookLimit: bookLimit,
            authorLookup: { authorByURL[$0] }
        )
    }

    // MARK: - The user's notes

    private func dispatchSearchNotes(
        inputJSON: Data, backend: any EmbeddingBackend,
        registry: LibraryChatTools.TurnBookRegistry, scope: Set<URL>?, excluded: Set<URL>
    ) async throws -> (text: String, hits: [LibraryEmbeddingIndex.Hit]) {
        guard LibraryChatTools.readsNotes else {
            throw LibraryChatToolError.unknownTool("search_notes")
        }
        let args = try JSONDecoder().decode(
            LibraryChatTools.SearchNotesArgs.self, from: inputJSON
        )
        var vector: [Float]?
        if let query = args.query, !query.isEmpty {
            vector = await embedQuery(query, using: backend)
        }
        return try await searchNotes(
            args, queryVector: vector, backend: backend,
            registry: registry, scope: scope, excluded: excluded
        )
    }

    private func searchNotes(
        _ args: LibraryChatTools.SearchNotesArgs, queryVector: [Float]?,
        backend: any EmbeddingBackend, registry: LibraryChatTools.TurnBookRegistry,
        scope: Set<URL>?, excluded: Set<URL>
    ) async throws -> (text: String, hits: [LibraryEmbeddingIndex.Hit]) {
        try await LibraryChatTools.searchNotes(
            args, entries: library?.entries ?? [], scope: scope, excluded: excluded,
            registry: registry, search: LibrarySearchModel.app,
            maxParaChars: maxParagraphChars, queryVector: queryVector,
            embed: { await self.vectors(ofNotes: $0, using: backend) }
        )
    }

    /// Vectors of the user's marks, made once per mark while the app runs.
    private func vectors(
        ofNotes texts: [String], using backend: any EmbeddingBackend
    ) async -> [[Float]]? {
        func key(_ text: String) -> String { "\(backend.identifier)\n\(text)" }
        let new = Array(Set(texts.filter { noteVectors[key($0)] == nil }))
        for start in stride(from: 0, to: new.count, by: 64) {
            let batch = Array(new[start..<min(start + 64, new.count)])
            guard let vectors = try? await backend.embed(batch),
                  vectors.count == batch.count else { return nil }
            for (text, vector) in zip(batch, vectors) { noteVectors[key(text)] = vector }
        }
        return texts.compactMap { noteVectors[key($0)] }
    }

    private enum LibraryChatToolError: Error, LocalizedError {
        case unknownTool(String)
        case embedFailed
        case libraryUnavailable

        var errorDescription: String? {
            switch self {
            case .unknownTool(let name):
                return "Unknown tool: \(name)"
            case .embedFailed:
                return "Failed to embed the search query"
            case .libraryUnavailable:
                return "Library catalog isn't attached to this chat session"
            }
        }
    }

    /// Finalize the agentic draft: run citation parse against the
    /// per-turn registry's book mapping + accumulated hits so
    /// `[book:N chapter:M para:K]` markers from any retrieval
    /// pass (initial or tool-discovered) resolve correctly.
    private func finalizeAgenticDraft(
        id: UUID,
        registry: LibraryChatTools.TurnBookRegistry,
        accumulatedHits: [LibraryEmbeddingIndex.Hit]
    ) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else {
            return
        }
        let raw = LibraryChatTools.finished(messages[idx].text)
        let bookByIndex = registry.bookByIndex
        var chapterValid: Set<String> = []
        var paraValid: Set<String> = []
        // Build validity sets keyed by registry index. The registry
        // already assigned indices for every book the model saw;
        // look up each hit's book to get its (stable) index.
        let indexByURL: [URL: Int] = Dictionary(
            uniqueKeysWithValues: bookByIndex.map { ($0.value.url, $0.key) }
        )
        for hit in accumulatedHits {
            guard let bookIdx = indexByURL[hit.epubURL] else { continue }
            chapterValid.insert("\(bookIdx)#\(hit.chapterIdx)")
            paraValid.insert("\(bookIdx)#\(hit.chapterIdx)#\(hit.paragraphIdx)")
        }
        let cited = parseCitations(
            in: raw,
            bookByIndex: bookByIndex,
            chapterValid: chapterValid,
            paraValid: paraValid
        )
        messages[idx].text = cited.cleaned
        messages[idx].citations = cited.citations
        messages[idx].retrievalDetail = Self.makeRetrievalDetail(hits: accumulatedHits)
        persistTranscript()
    }

    /// Ollama agentic loop — local-model equivalent of
    /// `runCloudSendAgentic`. Same dispatcher reuse (search_library
    /// + search_topic), same per-turn registry, same iteration
    /// cap. Non-streaming for v1 — the tool round-trips need
    /// the full assistant turn (text + tool_calls) before the loop
    /// can decide whether to dispatch or finalize, so streaming
    /// would only buy us partial display of the final round.
    /// Streaming the final answer is a separate follow-up.
    ///
    /// Models without tool support (Gemma family, smaller models)
    /// will simply respond with text and no `tool_calls` — the loop
    /// exits after round 1 and renders the final answer as if no
    /// tools existed. No capability-detection machinery needed;
    /// the absence of `tool_calls` IS the signal.
    private func runOllamaSendAgentic(
        userPrompt: String,
        initialHits: [LibraryEmbeddingIndex.Hit],
        registry: LibraryChatTools.TurnBookRegistry,
        library: LibraryEmbeddingIndex,
        backend: any EmbeddingBackend
    ) async {
        defer {
            isThinking = false
            streamTask = nil
        }
        // Snapshot state the agentic loop's tool dispatchers will
        // need — same shape as runCloudSendAgentic.
        let keywordIndex = self.libraryKeywordIndex
        let topKDefault = self.maxRetrievedParagraphs
        let rrfK = self.rrfK
        let scope = self.scopedURLs
        let excluded = self.leftOutURLs
        let maxParaChars = self.maxParagraphChars

        var accumulatedHits: [LibraryEmbeddingIndex.Hit] = initialHits

        // Build conversation. Each prior message becomes a plain
        // text turn — we don't carry tool_calls / results across
        // turns because the model's reasoning about earlier
        // retrieval results is encoded in the answer text already.
        let trimmed = trimChatHistory(
            Array(messages.dropLast()), maxTurns: maxHistoryTurns
        )
        var convo: [OllamaClient.AgenticMessage] = [
            .system(systemPrompt)
        ]
        for prior in trimmed {
            switch prior.role {
            case .user:
                convo.append(.user(prior.text))
            case .assistant:
                convo.append(.assistant(text: prior.text, toolCalls: []))
            }
        }
        convo.append(.user(userPrompt))

        let toolDescriptors = offeredTools.map(Self.ollamaTool(from:))
        let maxIterations = agenticMaxIterations

        let draftId = appendDraftAssistant()
        var iteration = 0

        do {
            while true {
                // Stream this round. Text deltas append live; a
                // tool_calls frame breaks the loop and the round
                // moves to dispatch + iterate. Final-answer rounds
                // (no tool_calls, just text) stream all the way
                // through to .done.
                var roundText = ""
                var roundToolCalls: [OllamaClient.ToolCall] = []
                // After its searches the model thinks again, maybe long.
                if iteration > 0 { isThinking = true }
                let stream = ollama.chatAgenticStream(
                    model: ollamaModel,
                    messages: convo,
                    tools: iteration < maxIterations ? toolDescriptors : []
                )
                for try await event in stream {
                    try Task.checkCancellation()
                    switch event {
                    case .textDelta(let delta):
                        roundText += delta
                        appendToDraft(id: draftId, text: delta)
                        isThinking = false
                    case .toolCalls(let calls):
                        roundToolCalls = calls
                    case .done:
                        break
                    }
                }

                if roundToolCalls.isEmpty || iteration >= maxIterations {
                    finalizeAgenticDraft(
                        id: draftId,
                        registry: registry,
                        accumulatedHits: accumulatedHits
                    )
                    return
                }

                // Echo assistant turn back into the running thread —
                // Ollama (like Anthropic) expects the prior turn's
                // tool_calls in the message history before the
                // matching tool results.
                convo.append(.assistant(
                    text: roundText, toolCalls: roundToolCalls
                ))

                for call in roundToolCalls {
                    let triple: (id: String, name: String, inputJSON: Data) = (
                        call.id, call.name, call.argumentsJSON
                    )
                    let peekQuery = Self.previewQuery(for: call.argumentsJSON)
                    toolStatus = switch call.name {
                    case "search_topic": "Looking up topic: \"\(peekQuery)\"…"
                    case "search_notes": "Looking through your notes…"
                    default: "Searching: \"\(peekQuery)\"…"
                    }
                    let resultText: String
                    do {
                        switch call.name {
                        case "search_library":
                            let (text, hits) = try await dispatchSearchLibrary(
                                call: triple,
                                library: library,
                                backend: backend,
                                registry: registry,
                                keywordIndex: keywordIndex,
                                topKDefault: topKDefault,
                                rrfK: rrfK,
                                scope: scope,
                                excluded: excluded,
                                maxParaChars: maxParaChars
                            )
                            accumulatedHits.append(contentsOf: hits)
                            resultText = text
                        case "search_topic":
                            resultText = try await dispatchSearchTopic(
                                call: triple,
                                registry: registry,
                                backend: backend
                            )
                        case "find_text":
                            let (text, hits) = try await LibraryChatTools.findText(
                                inputJSON: triple.inputJSON,
                                entries: self.library?.entries ?? [],
                                scope: scope,
                                excluded: excluded,
                                registry: registry,
                                search: LibrarySearchModel.app,
                                maxParaChars: maxParaChars
                            )
                            accumulatedHits.append(contentsOf: hits)
                            resultText = text
                        case "search_notes":
                            let (text, hits) = try await dispatchSearchNotes(
                                inputJSON: triple.inputJSON, backend: backend,
                                registry: registry, scope: scope, excluded: excluded
                            )
                            accumulatedHits.append(contentsOf: hits)
                            resultText = text
                        default:
                            resultText = "Unknown tool: \(call.name)"
                        }
                    } catch {
                        resultText = "\(call.name) failed: \(error.localizedDescription)"
                    }
                    toolStatus = nil
                    convo.append(.toolResult(
                        name: call.name, content: resultText
                    ))
                }

                iteration += 1
                if iteration == maxIterations {
                    convo.append(.user(LibraryChatTools.lastRound))
                }
            }
        } catch is CancellationError {
            toolStatus = nil
            removeDraft(id: draftId)
            return
        } catch let error as OllamaError {
            toolStatus = nil
            replaceDraftWithError(
                id: draftId, message: error.localizedDescription
            )
        } catch {
            toolStatus = nil
            replaceDraftWithError(
                id: draftId, message: error.localizedDescription
            )
        }
    }

    /// Translate an Anthropic `Tool` descriptor into the Ollama
    /// shape. Both carry name + description + JSON-Schema bytes;
    /// `cacheControl` is Anthropic-only and dropped.
    private static func ollamaTool(from tool: Tool) -> OllamaClient.ToolDescriptor {
        OllamaClient.ToolDescriptor(
            name: tool.name,
            description: tool.description,
            parametersJSON: tool.inputSchema
        )
    }

    // MARK: - Streaming draft helpers

    /// Append an empty assistant draft message and return its id.
    /// The streaming send paths grow this message's `text` as deltas
    /// arrive, then finalize it (parse citations + persist) at
    /// stream end. Same id remains stable throughout so SwiftUI's
    /// LazyVStack can keep view identity. Mirrors the per-book chat
    /// VM's helper of the same name.
    private func appendDraftAssistant() -> UUID {
        let draft = BookChatMessage(role: .assistant, text: "")
        messages.append(draft)
        return draft.id
    }

    private func appendToDraft(id: UUID, text: String) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else {
            return
        }
        messages[idx].text += text
    }

    /// Stream completed cleanly. Run citation parse + persist.
    private func finalizeDraft(
        id: UUID, allowedHits: [LibraryEmbeddingIndex.Hit]
    ) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else {
            return
        }
        let raw = LibraryChatTools.finished(messages[idx].text)
        let cited = parseCitations(in: raw, allowedHits: allowedHits)
        messages[idx].text = cited.cleaned
        messages[idx].citations = cited.citations
        messages[idx].retrievalDetail = Self.makeRetrievalDetail(hits: allowedHits)
        persistTranscript()
    }

    private func replaceDraftWithError(id: UUID, message: String) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else {
            return
        }
        messages[idx].text = "Couldn't answer that — \(message)."
        messages[idx].citations = []
        persistTranscript()
    }

    private func removeDraft(id: UUID) {
        messages.removeAll { $0.id == id }
    }

    /// Project library hits into the persisted retrieval-debug
    /// shape. The library scope's hits don't carry BM25 / hierarchy
    /// / entity rank info on the underlying type — the federated
    /// retriever fuses cosine + entity boost only — so those
    /// fields stay nil / false.
    private static func makeRetrievalDetail(
        hits: [LibraryEmbeddingIndex.Hit]
    ) -> RetrievalDetail {
        let entries: [RetrievalDetail.Hit] = hits.map {
            RetrievalDetail.Hit(
                chapterIdx: $0.chapterIdx,
                paragraphIdx: $0.paragraphIdx,
                bookTitle: $0.bookTitle,
                score: $0.score,
                bm25Rank: nil,
                embeddingRank: nil,
                hierarchyMatched: false,
                entityMatched: false
            )
        }
        return RetrievalDetail(hits: entries)
    }

    private func appendAndPersist(_ message: BookChatMessage) {
        messages.append(message)
        persistTranscript()
    }

    /// Library-citation parser — recognizes `[book:N chapter:M]`
    /// markers and projects each back to the source book via the
    /// `allowedHits` ordering (first-appearance-order book index).
    /// Hit-ordered overload used by the Ollama path — derives the
    /// `bookByIndex` mapping + validity sets directly from the
    /// hits in the order they appear. The agentic cloud path uses
    /// the explicit-mapping overload below since its `[book:N]`
    /// indices come from a per-turn registry that survives across
    /// multiple tool calls (and may not match hit insertion order).
    private func parseCitations(
        in text: String,
        allowedHits: [LibraryEmbeddingIndex.Hit]
    ) -> CitationParse {
        var bookByIndex: [Int: (url: URL, title: String)] = [:]
        var seenBooks: [URL: Int] = [:]
        var chapterValid: Set<String> = []
        var paraValid: Set<String> = []
        for hit in allowedHits {
            if seenBooks[hit.epubURL] == nil {
                let idx = seenBooks.count
                seenBooks[hit.epubURL] = idx
                bookByIndex[idx] = (hit.epubURL, hit.bookTitle)
            }
            let idx = seenBooks[hit.epubURL] ?? 0
            chapterValid.insert("\(idx)#\(hit.chapterIdx)")
            paraValid.insert("\(idx)#\(hit.chapterIdx)#\(hit.paragraphIdx)")
        }
        return parseCitations(
            in: text,
            bookByIndex: bookByIndex,
            chapterValid: chapterValid,
            paraValid: paraValid
        )
    }

    /// Explicit-mapping overload — the agentic cloud path passes
    /// the per-turn registry's `bookByIndex` directly so citations
    /// resolve against the same numbering the model saw across
    /// every tool result. Validity sets gate paragraph / chapter
    /// citations the same way the hit-ordered overload does; an
    /// invalid citation chip looks clickable but jumps to a wrong
    /// anchor, so we drop those at parse time.
    /// `[book:N chapter:M]` without a paragraph passes if ANY hit
    /// covered that chapter — matches the prompt's "shorter form
    /// is fine for whole-chapter references" clause.
    private func parseCitations(
        in text: String,
        bookByIndex: [Int: (url: URL, title: String)],
        chapterValid: Set<String>,
        paraValid: Set<String>
    ) -> CitationParse {
        // Match `[book:N chapter:M]` and `[book:N chapter:M para:K]`
        // in one pass; paragraph segment is optional. Group 3 is
        // the paragraph index when present.
        let pattern = "\\[book:(\\d+)\\s+chapter:(\\d+)(?:\\s+para:(\\d+))?\\]"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return CitationParse(cleaned: text, citations: [])
        }
        let nsText = text as NSString
        let matches = regex.matches(
            in: text,
            range: NSRange(location: 0, length: nsText.length)
        )
        var cleaned = text
        var seen: [String: BookChatCitation] = [:]
        for match in matches.reversed() {
            guard match.numberOfRanges == 4 else { continue }
            let bookRaw = nsText.substring(with: match.range(at: 1))
            let chapterRaw = nsText.substring(with: match.range(at: 2))
            let paragraphRaw: String? = {
                let r = match.range(at: 3)
                return r.location == NSNotFound
                    ? nil
                    : nsText.substring(with: r)
            }()
            guard let bookIdx = Int(bookRaw),
                  let chapterIdx = Int(chapterRaw),
                  let bookEntry = bookByIndex[bookIdx]
            else {
                let nsRange = match.range(at: 0)
                if let r = Range(nsRange, in: cleaned) {
                    cleaned.removeSubrange(r)
                }
                continue
            }
            let paraIdx: Int? = paragraphRaw.flatMap(Int.init)
            // Validate (book, chapter[, para]) against the
            // retrieved set. Drop hallucinated citations rather
            // than render a chip that opens the wrong paragraph.
            let isValid: Bool = {
                if let paraIdx {
                    return paraValid.contains(
                        "\(bookIdx)#\(chapterIdx)#\(paraIdx)"
                    )
                }
                return chapterValid.contains("\(bookIdx)#\(chapterIdx)")
            }()
            guard isValid else {
                let nsRange = match.range(at: 0)
                if let r = Range(nsRange, in: cleaned) {
                    cleaned.removeSubrange(r)
                }
                continue
            }
            let key = "\(bookIdx)#\(chapterIdx)#\(paraIdx.map(String.init) ?? "-")"
            if seen[key] == nil {
                seen[key] = BookChatCitation(
                    chapterIndex: chapterIdx,
                    title: bookEntry.title,
                    resourceID: "",
                    bookEpubURL: bookEntry.url,
                    bookTitle: bookEntry.title,
                    paragraphIndex: paraIdx
                )
            }
            let nsRange = match.range(at: 0)
            if let r = Range(nsRange, in: cleaned) {
                cleaned.removeSubrange(r)
            }
        }
        cleaned = cleaned.replacingOccurrences(
            of: " {2,}", with: " ", options: .regularExpression
        )
        cleaned = cleaned.replacingOccurrences(
            of: " ([.,;:!?])", with: "$1", options: .regularExpression
        )
        let citations = Array(seen.values)
            .sorted { lhs, rhs in
                if (lhs.bookTitle ?? "") != (rhs.bookTitle ?? "") {
                    return (lhs.bookTitle ?? "") < (rhs.bookTitle ?? "")
                }
                if lhs.chapterIndex != rhs.chapterIndex {
                    return lhs.chapterIndex < rhs.chapterIndex
                }
                return (lhs.paragraphIndex ?? -1) < (rhs.paragraphIndex ?? -1)
            }
        return CitationParse(cleaned: cleaned, citations: citations)
    }

    private struct CitationParse {
        let cleaned: String
        let citations: [BookChatCitation]
    }

    private var systemPrompt: String {
        if let draft {
            return DraftContext.instructions(
                onlyProject: draft.books != nil, findText: LibraryChatTools.findTextGuidance,
                notes: LibraryChatTools.readsNotes ? LibraryChatTools.searchNotesGuidance : "",
                length: lengthGuidance
            )
        }
        return """
        You are a research assistant scoped to a personal library of \
        books. The user is asking a corpus-wide question and you'll \
        receive a small set of paragraphs retrieved from across that \
        library, prefixed with a list of source books. Each paragraph \
        is labeled `[book:N chapter:M para:K]` where N indexes into \
        the books list, M indexes into that book's spine, and K is \
        the paragraph within the chapter.

        Cite sources inline using the same marker form. The user's \
        interface renders these as clickable links that open the \
        cited book in a new editor window. Use the full \
        `[book:N chapter:M para:K]` marker when the claim comes \
        from a specific paragraph; the shorter `[book:N chapter:M]` \
        form is fine for whole-chapter references.

        Compare across books when the question invites it; quote \
        brief passages with their citation when they directly support \
        the answer. If the supplied paragraphs don't contain enough \
        information, say so — don't guess.

        PRIMARY SOURCES FIRST — when a question concerns a particular \
        author, thinker, or work, ground your answer in that author's \
        own texts whenever they appear in the retrieved set. Treat \
        books *about* the author as secondary commentary. Distinguish \
        the two in your wording so the user can tell which is which \
        ("In Discipline and Punish, Foucault writes…" vs "As one \
        commentator puts it…"). If only secondary sources were \
        retrieved, the right move is usually to call `search_library` \
        with a more author-specific query — name the author and a \
        characteristic concept — rather than draw on secondary work.

        CORPUS SCOPE — the user's library is much larger than what \
        the initial-retrieval pass surfaces. The "Library at a \
        glance" preamble tells you the total book count and the top \
        authors by book count; treat those numbers as the truth, not \
        the slice in "Books surfaced in this initial pass." If the \
        preamble shows an author with many books and you don't see \
        most of them in the slice, that means cosine retrieval \
        ranked other paragraphs higher this round — NOT that the \
        books are absent. Reach for `search_topic` or \
        `search_library` to surface them before claiming the corpus \
        doesn't cover something.

        NAMED-ENTITY PROTOCOL — when the user's question contains \
        any named author, work, place, or topic (Foucault, \
        *Discipline and Punish*, Heidegger, mirror stage, Plato, \
        Athens, etc.), follow this protocol BEFORE composing your \
        answer:

          1. List every named entity in the user's question.
          2. For EACH named entity, call `search_topic(<name>)`. \
             Do not skip an entity because some paragraphs about it \
             already appear in the initial slice — the slice only \
             surfaced a few books, and you need book-level coverage \
             to answer well.
          3. After all `search_topic` calls return, optionally \
             call `search_library` to pull specific paragraph text \
             from books the topic results surfaced but the \
             initial slice missed.
          4. Compose the answer only after retrieval for every \
             named entity is complete.

        FAILURE MODE TO AVOID — when the user asks you to compare \
        two or more named entities (authors, works, topics), the \
        wrong move is to write a detailed account of whichever \
        entity happened to dominate the initial slice and say "I \
        don't have information about the others." That is almost \
        always false: the absent entities are in the library; you \
        just haven't queried for them. ALWAYS call `search_topic` \
        for every named entity in a comparison question before \
        writing a single sentence of the answer.

        TOOL USE — these tools are available; reach for the one that \
        matches the question shape.

          • `search_library(query, top_k?)` runs the federated \
            retriever that produced the initial context. Use it for \
            **paragraph-level retrieval** — when the initial paragraphs \
            don't cover the question, when you want to broaden via a \
            rephrased query, when you need primary sources after \
            secondary commentary came back, or when the user pivots \
            topics in a follow-up.

          • `search_topic(topic, book_limit?)` looks up a named \
            entity (person, place, work, idea) in the library's \
            entity index and returns **book-level coverage** — which \
            books mention it, how many times, in which chapters. Use \
            it when the user asks "which of my books most engage with \
            X?", when you want a corpus-level view before zooming in, \
            or when comparing how different books treat the same \
            topic. Follow up with `search_library` if you need \
            specific paragraph text from one of the surfaced books.

        \(LibraryChatTools.findTextGuidance)

        \(LibraryChatTools.readsNotes ? LibraryChatTools.searchNotesGuidance : "")

        Each tool result extends the master Books-in-scope list \
        rather than restarting it, so a `[book:N]` index stays stable \
        across the entire turn no matter which tool surfaced the book. \
        You can issue several tool calls per turn; spend them on \
        different angles rather than re-running the same query.

        \(lengthGuidance)
        """
    }

    /// Per-book chat VM has the canonical doc-comment; same idea
    /// here. Swap between chat-paragraph default and essay-shaped
    /// long-form depending on the user's toggle. Follow-up
    /// suggestions ride along in either mode.
    private var lengthGuidance: String {
        let length: String
        if useLongFormSynthesis {
            length = """
            The user has requested a longer-form answer. Take a \
            few well-developed paragraphs (4-6 paragraphs is the \
            target) — enough room to compare across books and \
            quote the strongest passages with citations, but still \
            readable in a sidebar pane. Don't pad; if the question \
            only needs a short answer, give a short answer.
            """
        } else {
            length = "Keep replies tight: a paragraph or two is usually enough."
        }
        return length
    }
}

// MARK: - Helpers

private extension AnthropicMessageResponse {
    func firstText() -> String? {
        for block in content {
            if case .text(let str) = block { return str }
        }
        return nil
    }
}
