import XCTest
import AI
import PDFIngest
@testable import Pipeline

/// The estimate is rough by design, so these check how it moves, not
/// exact dollars.
final class CostEstimatorTests: XCTestCase {

    private func estimate(
        pages: Int, model: CloudModel? = .sonnet5_5, limit: Double = 1000,
        isBatch: Bool = false
    ) -> CostEstimator.Estimate {
        CostEstimator.estimate(
            profile: DocumentProfile(isLikelyScan: true, pageCount: pages),
            pageModel: model, spendingLimit: limit, isBatch: isBatch
        )
    }

    func test_noPagesCostNothing() {
        XCTAssertEqual(estimate(pages: 0), .empty)
    }

    func test_onlyTheTextCallsWhenPagesAreReadOnThisMac() {
        let result = estimate(pages: 400, model: nil)
        XCTAssertEqual(result.estimatedCalls, 2)
        XCTAssertLessThan(result.estimatedCostUSD, 0.02)
    }

    func test_everyPageIsCounted() {
        let result = estimate(pages: 400)
        XCTAssertEqual(result.estimatedCalls, 402)
        XCTAssertEqual(
            result.estimatedCostUSD,
            400 * CostEstimator.costPerPage(.sonnet5_5), accuracy: 0.02
        )
        XCTAssertFalse(result.clampedByCap)
    }

    func test_readersArePricedByTheirModel() {
        let flash = CostEstimator.costPerPage(.gemini35FlashLite)
        let sonnet = CostEstimator.costPerPage(.sonnet5_5)
        let opus = CostEstimator.costPerPage(.opus5_6)
        XCTAssertGreaterThan(flash, 0)
        XCTAssertLessThan(flash, sonnet)
        XCTAssertLessThan(sonnet, opus)
    }

    func test_batchesCostHalfPerPage() {
        let full = estimate(pages: 400).estimatedCostUSD
        let half = estimate(pages: 400, isBatch: true).estimatedCostUSD
        XCTAssertEqual(half / full, 0.5, accuracy: 0.01)
    }

    func test_estimateStopsAtTheSpendingLimit() {
        let result = estimate(pages: 1000, limit: 5)
        XCTAssertEqual(result.estimatedCostUSD, 5)
        XCTAssertTrue(result.clampedByCap)
        XCTAssertLessThan(result.estimatedCalls, 1000)
        XCTAssertGreaterThan(result.estimatedCalls, 0)
    }
}
