import AI
import Foundation

/// What one book may spend on cloud models, shared by every cloud call
/// its conversion makes.
///
/// The price of a call is only known once it's done, so a caller first
/// sets aside an estimate, then settles it with what the call used. That
/// keeps several pages read at once from passing the limit together.
public actor CloudBudget {
    /// In US dollars.
    public nonisolated let limit: Double
    /// Calls let through so far.
    public private(set) var calls = 0
    /// Dollars spent by the calls that have been settled.
    public private(set) var spent = 0.0
    /// Tokens used so far, by model.
    public private(set) var modelUsage: [CloudModel: AggregateUsage] = [:]
    private var setAside = 0.0

    /// Token totals of one model. Codable because the queue keeps them
    /// with the job.
    public struct AggregateUsage: Sendable, Codable, Equatable {
        public var inputTokens: Int
        public var outputTokens: Int
        public var cacheCreationInputTokens: Int
        public var cacheReadInputTokens: Int

        public init(
            inputTokens: Int = 0,
            outputTokens: Int = 0,
            cacheCreationInputTokens: Int = 0,
            cacheReadInputTokens: Int = 0
        ) {
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
            self.cacheCreationInputTokens = cacheCreationInputTokens
            self.cacheReadInputTokens = cacheReadInputTokens
        }

        public var total: Int {
            inputTokens + outputTokens + cacheCreationInputTokens + cacheReadInputTokens
        }
    }

    public init(limit: Double) {
        self.limit = max(0, limit)
    }

    /// Sets `estimate` dollars aside for one call. False when that would
    /// pass the limit, and then the call must not be made.
    public func reserve(_ estimate: Double) -> Bool {
        // The tolerance keeps ten calls of $0.10 inside $1.
        guard limit > 0, spent + setAside + estimate <= limit + 1e-9 else {
            return false
        }
        setAside += estimate
        calls += 1
        return true
    }

    /// Sets aside `estimate` dollars for each of up to `count` calls and
    /// returns how many fit.
    public func reserve(_ estimate: Double, count: Int) -> Int {
        var granted = 0
        while granted < count, reserve(estimate) { granted += 1 }
        return granted
    }

    /// Gives back what is still set aside. A batch calls this when it's
    /// done, for the pages that came back without a bill.
    public func release() { setAside = 0 }

    /// Replaces what `reserve` set aside with what the call cost. Pass no
    /// usage when it failed. Batches cost half.
    public func settle(
        _ estimate: Double, usage: Usage? = nil, model: CloudModel,
        isBatch: Bool = false
    ) {
        setAside = max(0, setAside - estimate)
        guard let usage else { return }
        spent += model.pricing.cost(for: usage) * (isBatch ? 0.5 : 1)
        var total = modelUsage[model] ?? AggregateUsage()
        total.inputTokens += usage.inputTokens
        total.outputTokens += usage.outputTokens
        total.cacheCreationInputTokens += usage.cacheCreationInputTokens
        total.cacheReadInputTokens += usage.cacheReadInputTokens
        modelUsage[model] = total
    }
}
