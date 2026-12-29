import XCTest
import CoreGraphics
import AI
import Document
import OCR
@testable import Pipeline

/// Request fields and usage accounting for the Gemini page engine.
/// Batch entries wrap the same body the one-page path sends, so they
/// cover both.
final class GeminiPageOCREngineTests: XCTestCase {

    private func makeEngine(
        budget: CloudBudget = CloudBudget(limit: 5)
    ) -> GeminiPageOCREngine {
        GeminiPageOCREngine(
            apiKeyProvider: { "k" },
            budget: budget,
            model: CloudModel.gemini35FlashLite.rawValue,
            thinkingLevel: "minimal"
        )
    }

    private func requestBody() throws -> [String: Any] {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try XCTUnwrap(context.makeImage())
        let data = try XCTUnwrap(makeEngine().buildBatchEntryData(
            pageImage: image, languages: [.en], pageIndex: 0
        ))
        let entry = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        return try XCTUnwrap(entry["request"] as? [String: Any])
    }

    func test_request_opts_out_of_google_request_storage() throws {
        XCTAssertEqual(try requestBody()["store"] as? Bool, false)
    }

    func test_request_pins_minimal_thinking_and_sends_no_sampling_params() throws {
        let config = try XCTUnwrap(
            requestBody()["generationConfig"] as? [String: Any]
        )
        let thinking = config["thinkingConfig"] as? [String: Any]
        XCTAssertEqual(thinking?["thinkingLevel"] as? String, "minimal")
        for key in ["temperature", "topP", "topK"] {
            XCTAssertNil(config[key], key)
        }
    }

    func test_thinking_tokens_count_as_output() async throws {
        let budget = CloudBudget(limit: 5)
        let json = #"""
        {"candidates":[{"content":{"parts":[{"text":"<p>Hi</p>"}]},"finishReason":"STOP"}],
         "usageMetadata":{"promptTokenCount":100,"candidatesTokenCount":20,"thoughtsTokenCount":30}}
        """#
        _ = await makeEngine(budget: budget).parseBatchResponseOutcome(
            rawJSON: Data(json.utf8), pageIndex: 0
        )
        let usage = await budget.modelUsage[.gemini35FlashLite]
        XCTAssertEqual(usage?.inputTokens, 100)
        XCTAssertEqual(usage?.outputTokens, 50)
    }
}
