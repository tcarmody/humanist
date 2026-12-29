import AI
import Foundation
import PDFIngest

/// Guesses what a conversion will cost, from page counts and typical
/// token counts. Good enough to warn about an expensive book before it
/// starts, not to check a bill.
public enum CostEstimator {

    public struct Estimate: Sendable, Equatable, Codable {
        public var estimatedCalls: Int
        /// No more than the spending limit.
        public var estimatedCostUSD: Double
        public var perFeature: [Line]
        /// True when the book would cost more than the spending limit, so
        /// some of its pages will be read on this Mac instead.
        public var clampedByCap: Bool

        public struct Line: Sendable, Equatable, Codable {
            public var label: String
            public var model: String
            public var calls: Int
            public var costUSD: Double
        }

        public static let empty = Estimate(
            estimatedCalls: 0,
            estimatedCostUSD: 0,
            perFeature: [],
            clampedByCap: false
        )
    }

    /// What a model typically charges to read one page, in US dollars.
    public static func costPerPage(_ model: CloudModel) -> Double {
        let usage: Usage
        switch model {
        case .gemini35FlashLite:
            usage = Usage(inputTokens: 1000, outputTokens: 2000)
        case .opus5_6:
            // Opus always thinks, and thinking is billed as output.
            usage = Usage(inputTokens: 7200, outputTokens: 3600)
        default:
            // About 4,800 tokens of image at the high-resolution limit,
            // plus the instructions.
            usage = Usage(inputTokens: 7200, outputTokens: 2600)
        }
        return model.pricing.cost(for: usage)
    }

    /// What one call that reads a few pages of text costs: the book's
    /// details or its printed contents. A fraction of a cent.
    static let costPerTextCall = CloudModel.haiku5_5.pricing.cost(
        for: Usage(inputTokens: 5000, outputTokens: 1500)
    )

    /// - Parameter pageModel: The model that reads whole pages, or nil
    ///   when pages are read on this Mac.
    public static func estimate(
        profile: DocumentProfile,
        pageModel: CloudModel?,
        spendingLimit: Double,
        isBatch: Bool = false
    ) -> Estimate {
        guard profile.pageCount > 0 else { return .empty }
        var lines: [Estimate.Line] = []
        if let pageModel {
            lines.append(.init(
                label: "Reading pages", model: pageModel.rawValue,
                calls: profile.pageCount,
                costUSD: Double(profile.pageCount) * costPerPage(pageModel)
                    * (isBatch ? 0.5 : 1)
            ))
        }
        lines.append(.init(
            label: "Book details and contents page",
            model: CloudModel.haiku5_5.rawValue,
            calls: 2, costUSD: 2 * costPerTextCall
        ))
        let cost = lines.reduce(0) { $0 + $1.costUSD }
        let limit = max(0, spendingLimit)
        guard cost > limit else {
            return Estimate(
                estimatedCalls: lines.reduce(0) { $0 + $1.calls },
                estimatedCostUSD: cost, perFeature: lines, clampedByCap: false
            )
        }
        let share = limit / cost
        let kept = lines.map { line in
            Estimate.Line(
                label: line.label, model: line.model,
                calls: Int(Double(line.calls) * share),
                costUSD: line.costUSD * share
            )
        }
        return Estimate(
            estimatedCalls: kept.reduce(0) { $0 + $1.calls },
            estimatedCostUSD: limit, perFeature: kept, clampedByCap: true
        )
    }
}
