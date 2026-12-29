import XCTest
import AI
@testable import Pipeline

/// Private mode never builds a cloud reader, whatever keys are saved.
final class ProcessingModePlumbingTests: XCTestCase {

    func test_options_default_to_private_mode() {
        let options = PDFToEPUBPipeline.Options()
        XCTAssertEqual(options.processingMode, .privateLocal,
                       "First-launch / unconfigured callers must default to local-only")
    }

    func test_options_carry_explicit_processing_mode() {
        let cloud = PDFToEPUBPipeline.Options(processingMode: .cloud)
        XCTAssertEqual(cloud.processingMode, .cloud)

        let privateMode = PDFToEPUBPipeline.Options(processingMode: .privateLocal)
        XCTAssertEqual(privateMode.processingMode, .privateLocal)
    }

    /// Other Options fields keep their defaults regardless of mode —
    /// `.cloud` is purely additive infrastructure, not a re-config.
    func test_setting_cloud_does_not_disturb_other_options() {
        let options = PDFToEPUBPipeline.Options(processingMode: .cloud)
        XCTAssertEqual(options.dpi, 400)
        XCTAssertEqual(options.languages, [.en])
        XCTAssertEqual(options.ocrQuality, .accurate)
        XCTAssertFalse(options.emitDebugLog)
        XCTAssertFalse(options.useWholePageOCR)
    }

    // MARK: - Whole-page reader

    private func reader(
        _ mode: ProcessingMode, key: String?
    ) -> (any PageOCREngine)? {
        PDFToEPUBPipeline.makeActivePageOCREngine(
            options: .init(
                processingMode: mode, anthropicAPIKeyProvider: { key },
                useWholePageOCR: true
            ),
            budget: CloudBudget(limit: 1)
        )
    }

    func test_privateModeHasNoCloudReader() {
        XCTAssertNil(reader(.privateLocal, key: "sk-test"))
    }

    func test_cloudModeWithoutAKeyHasNoCloudReader() {
        XCTAssertNil(reader(.cloud, key: nil))
    }

    func test_cloudModeWithAKeyHasACloudReader() {
        XCTAssertNotNil(reader(.cloud, key: "sk-test"))
    }
}
