import AI
import Foundation

/// Builds the engines one conversion uses, from its options. A cloud
/// engine is nil outside Cloud mode or without an API key, and the
/// conversion then carries on without it.
extension PDFToEPUBPipeline {

    /// The key is read once, so a key changed during a conversion counts
    /// from the next one.
    static func makeClaudeEngine<Engine>(
        options: Options, budget: CloudBudget,
        construct: (AnthropicAPIClient, CloudBudget) -> Engine
    ) -> Engine? {
        guard options.processingMode == .cloud,
              let key = options.anthropicAPIKeyProvider(),
              !key.isEmpty else { return nil }
        return construct(AnthropicAPIClient(apiKeyProvider: { key }), budget)
    }

    static func makeClaudeTOCParser(
        options: Options, budget: CloudBudget
    ) -> ClaudeTOCParser? {
        makeClaudeEngine(options: options, budget: budget) {
            ClaudeTOCParser(client: $0, budget: $1)
        }
    }

    static var afmAvailable: Bool {
        if case .available = AppleFoundationModelClient.availability {
            return true
        }
        return false
    }

    /// Claude in Cloud mode, with Apple's model on this Mac when Claude
    /// has no answer. Apple's model alone otherwise.
    static func makeMetadataExtractor(
        options: Options, budget: CloudBudget
    ) -> (any BookMetadataExtractor)? {
        let cloud = makeClaudeEngine(options: options, budget: budget) {
            ClaudeMetadataExtractor(client: $0, budget: $1)
        }
        let local = afmAvailable ? AppleFoundationModelMetadataExtractor() : nil
        guard let cloud else { return local }
        guard let local else { return cloud }
        return FallbackBookMetadataExtractor(primary: cloud, fallback: local)
    }

    /// Labels chapters as preface, notes and so on, on this Mac.
    static func makeChapterClassifier(
        options: Options
    ) -> (any SemanticChapterClassifier)? {
        options.organizeBooks && afmAvailable
            ? AppleFoundationModelClassifier() : nil
    }

    static func makeClaudePageOCREngine(
        options: Options, budget: CloudBudget,
        captureSink: ClaudePageOCREngine.CaptureSink? = nil
    ) -> ClaudePageOCREngine? {
        guard options.readsWholePages else { return nil }
        let mode: ClaudePageOCREngine.Mode
        if options.useManuscriptMode {
            mode = .manuscript(hand: options.manuscriptHand)
        } else if options.useEarlyPrintMode {
            mode = .earlyPrint(typeface: options.earlyPrintTypeface)
        } else {
            mode = .typeset
        }
        return makeClaudeEngine(options: options, budget: budget) {
            ClaudePageOCREngine(
                client: $0, budget: $1, mode: mode, captureSink: captureSink
            )
        }
    }

    /// The cloud model that reads whole pages. Claude reads manuscripts
    /// whatever provider is chosen, and takes over from Gemini when that
    /// has no key.
    static func makeActivePageOCREngine(
        options: Options, budget: CloudBudget,
        captureSink: ClaudePageOCREngine.CaptureSink? = nil
    ) -> (any PageOCREngine)? {
        guard options.readsWholePages else { return nil }
        if options.processingMode == .cloud, !options.useManuscriptMode,
           let model = options.pageOCRProvider.geminiModel,
           let key = options.geminiAPIKeyProvider(), !key.isEmpty {
            // OCR gains nothing from thinking, which is billed as output.
            return GeminiPageOCREngine(
                apiKeyProvider: { key },
                budget: budget,
                model: model.rawValue,
                captureSink: captureSink,
                thinkingLevel: "minimal"
            )
        }
        return makeClaudePageOCREngine(
            options: options, budget: budget, captureSink: captureSink
        )
    }

    /// Collects what the whole-page readers answered, for the debug log.
    /// Pages are read at the same time, so writes take a lock.
    final class CapturedResponseStore: @unchecked Sendable {
        private var entries: [ClaudePageOCREngine.CapturedResponse] = []
        private let lock = NSLock()

        func record(_ entry: ClaudePageOCREngine.CapturedResponse) {
            lock.lock(); defer { lock.unlock() }
            entries.append(entry)
        }

        func snapshot() -> [ClaudePageOCREngine.CapturedResponse] {
            lock.lock(); defer { lock.unlock() }
            return entries
        }
    }

    /// The cloud engines of one conversion, and the budget they share.
    struct CloudEngines {
        let budget: CloudBudget
        let tocParser: ClaudeTOCParser?
        let pageEngine: (any PageOCREngine)?

        static func make(
            options: Options, captures: CapturedResponseStore?
        ) -> CloudEngines {
            let budget = CloudBudget(limit: options.spendingLimit)
            let captureSink: ClaudePageOCREngine.CaptureSink? = captures.map { store in
                { @Sendable entry in store.record(entry) }
            }
            return CloudEngines(
                budget: budget,
                tocParser: makeClaudeTOCParser(options: options, budget: budget),
                pageEngine: makeActivePageOCREngine(
                    options: options, budget: budget, captureSink: captureSink
                )
            )
        }
    }
}
