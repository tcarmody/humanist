import XCTest
import AI
import PDFIngest
@testable import Pipeline

/// `ProfileWarningEvaluator` tests. Pure-function table tests over
/// representative input shapes — exercises every emitted case plus
/// the negative cases (when each warning is *not* emitted).
final class ProfileWarningTests: XCTestCase {

    // MARK: - Helpers

    private func make(
        isLikelyScan: Bool = false,
        primaryLanguage: String? = nil,
        confidence: Double = 0,
        imageXObjectsPerPage: Double = 0,
        useSurya2: Bool = false,
        useWholePageOCR: Bool = false,
        processingMode: ProcessingMode = .privateLocal,
        hasAPIKey: Bool = false,
        hasGeminiKey: Bool = false,
        surya2Available: Bool = false,
        pickerSupportedLanguages: [String] = ["en", "fr", "grc"]
    ) -> ProfileWarningInputs {
        let profile = DocumentProfile(
            primaryLanguage: primaryLanguage,
            confidence: confidence,
            isLikelyScan: isLikelyScan,
            pageCount: 100,
            imageXObjectsPerPage: imageXObjectsPerPage
        )
        return ProfileWarningInputs(
            profile: profile,
            useSurya2: useSurya2,
            useWholePageOCR: useWholePageOCR,
            processingMode: processingMode,
            hasAPIKey: hasAPIKey,
            hasGeminiKey: hasGeminiKey,
            surya2Available: surya2Available,
            pickerSupportedLanguages: pickerSupportedLanguages
        )
    }

    // MARK: - Complex-layout warning matrix

    func test_likely_scan_with_cloud_page_OCR_available_recommends_cloud() {
        // Cloud mode + Anthropic key → recommend page OCR.
        let inputs = make(
            isLikelyScan: true,
            processingMode: .cloud,
            hasAPIKey: true
        )
        XCTAssertEqual(
            ProfileWarningEvaluator.evaluate(inputs),
            [.complexLayoutRecommendCloudPageOCR]
        )
    }

    func test_likely_scan_with_gemini_key_recommends_cloud() {
        // Gemini key alone (no Anthropic) is enough — both are
        // valid page-OCR providers.
        let inputs = make(
            isLikelyScan: true,
            processingMode: .cloud,
            hasAPIKey: false,
            hasGeminiKey: true
        )
        XCTAssertEqual(
            ProfileWarningEvaluator.evaluate(inputs),
            [.complexLayoutRecommendCloudPageOCR]
        )
    }

    func test_likely_scan_in_private_mode_with_surya_recommends_surya() {
        let inputs = make(
            isLikelyScan: true,
            processingMode: .privateLocal,
            surya2Available: true
        )
        XCTAssertEqual(
            ProfileWarningEvaluator.evaluate(inputs),
            [.complexLayoutRecommendSurya]
        )
    }

    func test_likely_scan_with_no_upgrade_path_surfaces_install_hint() {
        let inputs = make(
            isLikelyScan: true,
            processingMode: .privateLocal,
            surya2Available: false
        )
        XCTAssertEqual(
            ProfileWarningEvaluator.evaluate(inputs),
            [.complexLayoutNoUpgradePathAvailable]
        )
    }

    func test_figure_dense_layout_triggers_same_warning_as_likely_scan() {
        // Born-digital art book with ≥ 1 figure every 3 pages.
        // No likely-scan flag, but the figure density alone
        // earns the complex-layout warning.
        let inputs = make(
            isLikelyScan: false,
            imageXObjectsPerPage: 0.5,
            processingMode: .cloud,
            hasAPIKey: true
        )
        XCTAssertEqual(
            ProfileWarningEvaluator.evaluate(inputs),
            [.complexLayoutRecommendCloudPageOCR]
        )
    }

    func test_figure_density_below_threshold_does_not_warn() {
        // 1 figure every ~10 pages — below the 0.3 floor.
        let inputs = make(
            isLikelyScan: false,
            imageXObjectsPerPage: 0.1,
            processingMode: .cloud,
            hasAPIKey: true
        )
        XCTAssertEqual(ProfileWarningEvaluator.evaluate(inputs), [])
    }

    func test_surya_already_picked_suppresses_complex_layout_warning() {
        let inputs = make(
            isLikelyScan: true,
            useSurya2: true,
            processingMode: .privateLocal,
            surya2Available: true
        )
        XCTAssertEqual(ProfileWarningEvaluator.evaluate(inputs), [])
    }

    func test_cloud_page_OCR_already_picked_suppresses_complex_layout_warning() {
        let inputs = make(
            isLikelyScan: true,
            useWholePageOCR: true,
            processingMode: .cloud,
            hasAPIKey: true
        )
        XCTAssertEqual(ProfileWarningEvaluator.evaluate(inputs), [])
    }

    func test_born_digital_clean_layout_emits_no_complex_layout_warning() {
        let inputs = make(
            isLikelyScan: false,
            imageXObjectsPerPage: 0,
            processingMode: .privateLocal
        )
        let warnings = ProfileWarningEvaluator.evaluate(inputs)
        XCTAssertFalse(warnings.contains(.complexLayoutRecommendCloudPageOCR))
        XCTAssertFalse(warnings.contains(.complexLayoutRecommendSurya))
        XCTAssertFalse(warnings.contains(.complexLayoutNoUpgradePathAvailable))
    }

    // MARK: - detectedLanguageUnsupported

    func test_unsupported_language_with_high_confidence_emits_warning() {
        // Welsh detected, picker only has English/French/Greek.
        let inputs = make(
            primaryLanguage: "cy", confidence: 0.85,
            pickerSupportedLanguages: ["en", "fr", "grc"]
        )
        XCTAssertTrue(
            ProfileWarningEvaluator.evaluate(inputs)
                .contains(.detectedLanguageUnsupported)
        )
    }

    func test_supported_language_does_not_emit_warning() {
        // Greek detected, picker has Greek — no mismatch.
        let inputs = make(
            primaryLanguage: "grc", confidence: 0.85,
            pickerSupportedLanguages: ["en", "fr", "grc"]
        )
        XCTAssertFalse(
            ProfileWarningEvaluator.evaluate(inputs)
                .contains(.detectedLanguageUnsupported)
        )
    }

    func test_low_confidence_does_not_emit_unsupported_warning() {
        // Confidence below the 0.7 threshold — even if the language
        // isn't in the picker, we don't warn (we don't trust the
        // detection enough).
        let inputs = make(
            primaryLanguage: "cy", confidence: 0.5,
            pickerSupportedLanguages: ["en", "fr", "grc"]
        )
        XCTAssertFalse(
            ProfileWarningEvaluator.evaluate(inputs)
                .contains(.detectedLanguageUnsupported)
        )
    }

    // MARK: - cloudModeButNoAPIKey

    func test_cloud_mode_without_key_emits_warning() {
        let inputs = make(processingMode: .cloud, hasAPIKey: false)
        XCTAssertTrue(
            ProfileWarningEvaluator.evaluate(inputs)
                .contains(.cloudModeButNoAPIKey)
        )
    }

    func test_cloud_mode_with_either_key_does_not_emit_warning() {
        for inputs in [
            make(processingMode: .cloud, hasAPIKey: true),
            make(processingMode: .cloud, hasGeminiKey: true),
        ] {
            XCTAssertEqual(ProfileWarningEvaluator.evaluate(inputs), [])
        }
    }

    func test_private_mode_never_emits_cloud_warnings() {
        let inputs = make(
            processingMode: .privateLocal, hasAPIKey: false
        )
        let warnings = ProfileWarningEvaluator.evaluate(inputs)
        XCTAssertFalse(warnings.contains(.cloudModeButNoAPIKey))
    }

    // MARK: - Empty / multi case

    func test_clean_config_emits_no_warnings() {
        let inputs = make(
            isLikelyScan: false,
            primaryLanguage: "en", confidence: 0.95,
            processingMode: .privateLocal,
            pickerSupportedLanguages: ["en"]
        )
        XCTAssertEqual(ProfileWarningEvaluator.evaluate(inputs), [])
    }

    func test_multiple_warnings_can_fire_together() {
        // Scan + Cloud mode without key → complex-layout (no
        // upgrade path since cloud unavailable + surya off) +
        // the no-API-key cloud-mode warning.
        let inputs = make(
            isLikelyScan: true,
            processingMode: .cloud,
            hasAPIKey: false
        )
        let warnings = ProfileWarningEvaluator.evaluate(inputs)
        XCTAssertTrue(warnings.contains(.complexLayoutNoUpgradePathAvailable))
        XCTAssertTrue(warnings.contains(.cloudModeButNoAPIKey))
    }
}
