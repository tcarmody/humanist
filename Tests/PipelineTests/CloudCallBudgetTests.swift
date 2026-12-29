import AI
import XCTest
@testable import Pipeline

/// `CloudBudget` keeps one book's cloud calls inside a dollar limit.
final class CloudBudgetTests: XCTestCase {

    func test_callsThatFitAreLetThrough() async {
        let budget = CloudBudget(limit: 1)
        for _ in 0..<10 {
            let ok = await budget.reserve(0.1)
            XCTAssertTrue(ok)
        }
        let denied = await budget.reserve(0.1)
        XCTAssertFalse(denied)
        let calls = await budget.calls
        XCTAssertEqual(calls, 10)
    }

    func test_reservingSeveralGrantsWhatFits() async {
        let budget = CloudBudget(limit: 0.3)
        let first = await budget.reserve(0.1, count: 2)
        let second = await budget.reserve(0.1, count: 5)
        XCTAssertEqual(first, 2)
        XCTAssertEqual(second, 1)
    }

    func test_zeroOrNegativeLimitAllowsNothing() async {
        for limit in [0.0, -10] {
            let budget = CloudBudget(limit: limit)
            XCTAssertEqual(budget.limit, 0)
            let ok = await budget.reserve(0)
            XCTAssertFalse(ok)
        }
    }

    func test_settlingReplacesTheEstimateWithTheCost() async {
        // Haiku 4.5: 1M in at $1 and 200k out at $5 per million = $2.
        let usage = Usage(inputTokens: 1_000_000, outputTokens: 200_000)
        let budget = CloudBudget(limit: 5)
        _ = await budget.reserve(4)
        await budget.settle(4, usage: usage, model: .haiku4_5)
        let spent = await budget.spent
        XCTAssertEqual(spent, 2, accuracy: 1e-9)
        let fits = await budget.reserve(3)
        XCTAssertTrue(fits)
        let over = await budget.reserve(0.01)
        XCTAssertFalse(over)
    }

    func test_batchesCostHalf() async {
        let budget = CloudBudget(limit: 5)
        await budget.settle(
            0, usage: Usage(inputTokens: 1_000_000, outputTokens: 200_000),
            model: .haiku4_5, isBatch: true
        )
        let spent = await budget.spent
        XCTAssertEqual(spent, 1, accuracy: 1e-9)
    }

    func test_failedAndUnbilledCallsGiveTheirShareBack() async {
        let budget = CloudBudget(limit: 1)
        _ = await budget.reserve(1)
        await budget.settle(1, model: .haiku4_5)
        let afterFailure = await budget.reserve(1)
        XCTAssertTrue(afterFailure)
        await budget.release()
        let afterRelease = await budget.reserve(1)
        XCTAssertTrue(afterRelease)
    }

    func test_pagesReadTogetherStayInsideTheLimit() async {
        let budget = CloudBudget(limit: 1)
        let granted = await withTaskGroup(of: Bool.self) { group -> Int in
            for _ in 0..<100 {
                group.addTask { await budget.reserve(0.1) }
            }
            var count = 0
            for await ok in group where ok { count += 1 }
            return count
        }
        XCTAssertEqual(granted, 10)
    }
}
