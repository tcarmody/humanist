import AI
import SwiftUI
import XCTest
@testable import Humanist

@MainActor
final class LocalChatModelsTests: XCTestCase {

    private func remarks(
        _ name: String, gigabytes: Double = 5, can: Set<String>?, cloud: Bool = false
    ) -> String {
        LocalChatModels(memoryBytes: 32 << 30).remarks(on: OllamaModel(
            name: name, sizeBytes: Int64(gigabytes * 1e9), capabilities: can, isCloud: cloud
        )).joined(separator: " ")
    }

    func test_says_whether_a_model_can_search() {
        XCTAssertTrue(remarks("a:1b", can: ["completion", "tools"]).contains("Can search"))
        XCTAssertTrue(remarks("a:1b", can: ["completion"]).contains("Can't search"))
        XCTAssertEqual(remarks("a:1b", can: nil), "")
    }

    func test_warns_about_models_the_mac_has_no_room_for() {
        XCTAssertTrue(remarks("qwen4:latest", gigabytes: 35.9, can: nil).contains("Too large"))
        XCTAssertFalse(remarks("inkling-2-mini:latest", gigabytes: 20.2, can: nil).contains("Too large"))
    }

    func test_says_that_a_cloud_model_is_not_local() {
        XCTAssertTrue(remarks("glm-5.4:cloud", gigabytes: 0, can: nil, cloud: true).contains("servers"))
    }

    func test_the_list_marks_what_speaks_against_a_model() {
        let models = LocalChatModels(memoryBytes: 32 << 30)
        XCTAssertEqual(models.title(of: OllamaModel(
            name: "qwen4:latest", sizeBytes: 35_891_786_705,
            capabilities: ["completion", "tools"], isCloud: false
        )), "qwen4:latest (\(LocalChatModels.size(35.9)), too large for this Mac)")
        XCTAssertEqual(models.title(of: OllamaModel(
            name: "a:1b", sizeBytes: 2_000_000_000, capabilities: ["completion"], isCloud: false
        )), "a:1b (2 GB, can't search)")
    }

    func test_warns_about_memory_only_with_two_models() {
        // Nothing listed, as when Ollama isn't running.
        let models = LocalChatModels(memoryBytes: 32 << 30)
        XCTAssertNil(models.memoryWarning(for: ["gemma4:12b-mlx"]))
        XCTAssertTrue(
            models.memoryWarning(for: ["gemma4:12b-mlx", "inkling-2-mini:latest"])?
                .contains("a lot of memory") == true
        )
    }

    /// With HUMANIST_PICTURES set to a folder, and Ollama running, leaves a
    /// picture of the section there.
    func test_picture_of_the_picker() async throws {
        guard let folder = ProcessInfo.processInfo.environment["HUMANIST_PICTURES"] else {
            throw XCTSkip("HUMANIST_PICTURES isn't set")
        }
        await LocalChatModels.shared.refresh()
        await LocalChatModels.shared.askAboutThinking(of: "inkling-2-mini")
        let view = NSHostingView(rootView: Form {
            Section("Chat Model") { LocalModelPicker(model: .constant("inkling-2-mini")) }
            Section("Suggestions") {
                SuggestedModels(model: .constant("inkling-2-mini"), models: .shared)
            }
        }.formStyle(.grouped).frame(width: 520, height: 760))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 760),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        try await Task.sleep(for: .seconds(1))
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("local-models.png"))
    }
}
