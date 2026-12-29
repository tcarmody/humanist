import XCTest
import AI
import OCR
@testable import Pipeline

/// Tests `ConversionStats` — the post-conversion summary returned
/// from `PDFToEPUBPipeline.convert()`. Tests focus on the math
/// (cost rollups across models, source-tally serialization) and
/// the user-facing strings that go into the queue UI.
final class ConversionStatsTests: XCTestCase {

    // MARK: - Summary string

    func test_summary_reads_correctly_when_claude_didnt_fire() {
        let stats = ConversionStats(claudeCallCount: 0, estimatedCostUSD: 0)
        XCTAssertEqual(stats.summary, "No cloud calls")
    }

    func test_summary_includes_call_count_and_cost_when_claude_fired() {
        let stats = ConversionStats(claudeCallCount: 12, estimatedCostUSD: 0.06)
        XCTAssertEqual(stats.summary, "Cloud: 12 calls (~$0.06)")
    }

    func test_summary_calls_out_when_all_pages_trusted_embedded_text() {
        // The classic "Claude wasn't invoked, but neither was OCR"
        // scenario — we trusted the PDF's embedded text on every page.
        // Surfaced explicitly so the user doesn't think the cascade
        // approved the result; OCR was bypassed entirely.
        let stats = ConversionStats(
            pagesTrustedEmbeddedText: 42,
            pagesReOCRd: 0,
            claudeCallCount: 0
        )
        XCTAssertEqual(
            stats.summary,
            "Trusted embedded PDF text on all 42 pages — OCR did not run"
        )
    }

    func test_summary_handles_partial_mix_without_claude() {
        let stats = ConversionStats(
            pagesTrustedEmbeddedText: 10,
            pagesReOCRd: 5,
            claudeCallCount: 0
        )
        XCTAssertEqual(
            stats.summary,
            "OCR'd 5 of 15 pages (rest trusted embedded text); no cloud calls"
        )
    }

    func test_summary_prefers_claude_string_when_both_apply() {
        // Mixed verdicts AND Claude fired — the Claude line is the
        // more important signal, so it wins.
        let stats = ConversionStats(
            pagesTrustedEmbeddedText: 10,
            pagesReOCRd: 5,
            claudeCallCount: 3,
            estimatedCostUSD: 0.04
        )
        XCTAssertEqual(stats.summary, "Cloud: 3 calls (~$0.04)")
    }

    // MARK: - Q-Refused-Fallback-Surface

    func test_summary_appends_vision_fallback_count_when_nonzero() {
        let stats = ConversionStats(
            pagesReOCRd: 100,
            pagesUsingVisionFallback: 8,
            claudeCallCount: 100,
            estimatedCostUSD: 1.50
        )
        XCTAssertEqual(
            stats.summary,
            "Cloud: 100 calls (~$1.50) · 8 pages fell back to Vision"
        )
    }

    func test_summary_singular_form_for_one_fallback_page() {
        let stats = ConversionStats(
            pagesReOCRd: 100,
            pagesUsingVisionFallback: 1,
            claudeCallCount: 100,
            estimatedCostUSD: 1.50
        )
        XCTAssertEqual(
            stats.summary,
            "Cloud: 100 calls (~$1.50) · 1 page fell back to Vision"
        )
    }

    func test_summary_omits_fallback_suffix_when_zero() {
        let stats = ConversionStats(
            claudeCallCount: 12,
            estimatedCostUSD: 0.06
        )
        XCTAssertEqual(stats.summary, "Cloud: 12 calls (~$0.06)")
    }

    func test_fallback_count_round_trips_through_codable() throws {
        let original = ConversionStats(
            pagesUsingVisionFallback: 5,
            claudeCallCount: 50,
            estimatedCostUSD: 0.75
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(
            ConversionStats.self, from: data
        )
        XCTAssertEqual(decoded.pagesUsingVisionFallback, 5)
    }

    func test_legacy_json_without_fallback_field_decodes_with_zero() throws {
        // Stats from before Q-Refused-Fallback-Surface won't have
        // the new field. Decode must default it to 0 rather than
        // throw, otherwise old queue rows fail to load.
        let legacyJSON = """
        {
          "elapsed": 12.5,
          "observationsBySource": {},
          "pagesTrustedEmbeddedText": 0,
          "pagesReOCRd": 100,
          "claudeCallCount": 50,
          "claudeUsageByModel": {},
          "estimatedCostUSD": 0.75
        }
        """
        let data = Data(legacyJSON.utf8)
        let decoded = try JSONDecoder().decode(
            ConversionStats.self, from: data
        )
        XCTAssertEqual(decoded.pagesUsingVisionFallback, 0)
        XCTAssertEqual(decoded.pagesReOCRd, 100)
    }

    func test_formatted_cost_uses_under_one_cent_threshold() {
        let stats = ConversionStats(claudeCallCount: 1, estimatedCostUSD: 0.003)
        XCTAssertEqual(stats.formattedCost, "<$0.01")
    }

    func test_formatted_cost_handles_dollars() {
        let stats = ConversionStats(claudeCallCount: 100, estimatedCostUSD: 1.5)
        XCTAssertEqual(stats.formattedCost, "$1.50")
    }

    // MARK: - Stats construction

    func test_make_stringifies_observation_sources_for_codable_stability() {
        let stats = ConversionStats.make(
            elapsed: 12.5,
            observationsBySource: [.vision: 100, .tesseract: 28],
            claudeCallCount: 12,
            claudeUsageByModel: [:],
            costUSD: 0.06
        )
        XCTAssertEqual(stats.estimatedCostUSD, 0.06)
        XCTAssertEqual(stats.observationsBySource["vision"], 100)
        XCTAssertEqual(stats.observationsBySource["tesseract"], 28)
    }

    func test_summary_says_when_the_spending_limit_was_reached() {
        let stats = ConversionStats(
            pagesReOCRd: 100, pagesOverLimit: 40,
            claudeCallCount: 60, estimatedCostUSD: 10
        )
        XCTAssertEqual(
            stats.summary,
            "Cloud: 60 calls (~$10.00) · spending limit reached, 40 pages read on this Mac"
        )
    }

    // MARK: - Codable round-trip

    /// Persisted on `Job` values via the queue store's JSON
    /// encoding. Round-trip ensures stats survive an app restart.
    func test_round_trips_through_json() throws {
        let original = ConversionStats(
            elapsed: 18.4,
            observationsBySource: ["vision": 100, "claude": 12],
            pagesTrustedEmbeddedText: 5,
            pagesReOCRd: 17,
            claudeCallCount: 12,
            claudeUsageByModel: [
                "claude-sonnet-4-6": CloudBudget.AggregateUsage(
                    inputTokens: 5000, outputTokens: 1200
                )
            ],
            estimatedCostUSD: 0.033
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ConversionStats.self, from: encoded)
        XCTAssertEqual(original, decoded)
    }

    /// Stats persisted before the trust-verdict fields existed should
    /// still decode — `pagesTrustedEmbeddedText` and `pagesReOCRd`
    /// default to 0 when absent so the queue store doesn't crash on
    /// an old persisted job.
    func test_decode_legacy_stats_without_verdict_fields() throws {
        let legacyJSON = """
        {
            "elapsed": 12.0,
            "observationsBySource": {"vision": 50},
            "claudeCallCount": 0,
            "claudeUsageByModel": {},
            "estimatedCostUSD": 0.0
        }
        """
        let data = legacyJSON.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(ConversionStats.self, from: data)
        XCTAssertEqual(decoded.pagesTrustedEmbeddedText, 0)
        XCTAssertEqual(decoded.pagesReOCRd, 0)
        XCTAssertEqual(decoded.elapsed, 12.0)
    }
}

/// Token totals `CloudBudget` keeps for the summary.
final class CloudBudgetUsageTests: XCTestCase {

    func test_settle_adds_up_tokens_by_model() async {
        let budget = CloudBudget(limit: 100)
        await budget.settle(
            0, usage: Usage(inputTokens: 100, outputTokens: 50), model: .sonnet4_6
        )
        await budget.settle(
            0,
            usage: Usage(
                inputTokens: 200, outputTokens: 75,
                cacheCreationInputTokens: 1000, cacheReadInputTokens: 2000
            ),
            model: .sonnet4_6
        )
        await budget.settle(
            0, usage: Usage(inputTokens: 80, outputTokens: 30), model: .haiku4_5
        )
        let sonnet = await budget.modelUsage[.sonnet4_6]
        let haiku = await budget.modelUsage[.haiku4_5]
        XCTAssertEqual(sonnet, CloudBudget.AggregateUsage(
            inputTokens: 300, outputTokens: 125,
            cacheCreationInputTokens: 1000, cacheReadInputTokens: 2000
        ))
        XCTAssertEqual(sonnet?.total, 3425)
        XCTAssertEqual(haiku?.inputTokens, 80)
    }

    func test_aggregate_usage_codable_round_trips() throws {
        let usage = CloudBudget.AggregateUsage(
            inputTokens: 1234,
            outputTokens: 567,
            cacheCreationInputTokens: 89,
            cacheReadInputTokens: 12
        )
        let encoded = try JSONEncoder().encode(usage)
        let decoded = try JSONDecoder().decode(
            CloudBudget.AggregateUsage.self, from: encoded
        )
        XCTAssertEqual(usage, decoded)
    }
}

/// Tests for `Pricing` — the per-model rate table on `CloudModel`.
final class PricingTests: XCTestCase {
    func test_sonnet_rates() {
        let p = CloudModel.sonnet4_6.pricing
        XCTAssertEqual(p.inputPerMTok, 3.00)
        XCTAssertEqual(p.outputPerMTok, 15.00)
    }

    func test_haiku_rates() {
        let p = CloudModel.haiku4_5.pricing
        XCTAssertEqual(p.inputPerMTok, 1.00)
        XCTAssertEqual(p.outputPerMTok, 5.00)
    }

    func test_sonnet_5_5_rates() {
        let p = CloudModel.sonnet5_5.pricing
        XCTAssertEqual(p.inputPerMTok, 2.00)
        XCTAssertEqual(p.outputPerMTok, 10.00)
        XCTAssertEqual(p.cacheReadPerMTok, 0.10, accuracy: 0.0001)  // 0.05× input
        XCTAssertEqual(p.cacheCreationPerMTok, 2.50, accuracy: 0.0001)
    }

    func test_opus_5_6_rates() {
        let p = CloudModel.opus5_6.pricing
        XCTAssertEqual(p.inputPerMTok, 4.00)
        XCTAssertEqual(p.outputPerMTok, 20.00)
        XCTAssertEqual(p.cacheReadPerMTok, 0.20, accuracy: 0.0001)  // 0.05× input
    }

    func test_haiku_5_5_rates() {
        let p = CloudModel.haiku5_5.pricing
        XCTAssertEqual(p.inputPerMTok, 0.10)
        XCTAssertEqual(p.outputPerMTok, 0.50)
    }

    func test_haiku_dated_alias_uses_same_rates() {
        let p = CloudModel.haiku4_5_20251001.pricing
        XCTAssertEqual(p.inputPerMTok, 1.00)
    }

    func test_unknown_model_falls_back_to_sonnet_rates() {
        let p = CloudModel(rawValue: "claude-future-9-9").pricing
        XCTAssertEqual(p.inputPerMTok, 3.00)
    }

    func test_cache_rates_derived_from_input() {
        let p = CloudModel.sonnet4_6.pricing
        XCTAssertEqual(p.cacheCreationPerMTok, 3.75)  // 1.25× input
        XCTAssertEqual(p.cacheReadPerMTok, 0.30, accuracy: 0.001)  // 0.1× input
    }
}
