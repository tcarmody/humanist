import AppKit
import Document
import EPUB
import XCTest
@testable import Humanist
@testable import OCR
@testable import Pipeline

final class ScanCropTests: XCTestCase {
    private let page = CGSize(width: 2000, height: 3000)

    func test_the_word_is_marked_inside_the_part_shown() throws {
        let crop = ScanCrop(
            page: page, box: CGRect(x: 0.5, y: 0.5, width: 0.05, height: 0.02),
            view: CGSize(width: 800, height: 300)
        )
        let mark = try XCTUnwrap(crop.mark)
        XCTAssertTrue(CGRect(origin: .zero, size: crop.shown).contains(mark))
        XCTAssertEqual(mark.midX, 400, accuracy: 60)
        XCTAssertEqual(mark.midY, 150, accuracy: 3)
        XCTAssertLessThanOrEqual(crop.shown.width, 800)
        XCTAssertTrue(CGRect(origin: .zero, size: page).contains(crop.crop))
    }

    func test_a_word_in_the_corner_keeps_the_view_on_the_page() throws {
        let crop = ScanCrop(
            page: page, box: CGRect(x: 0, y: 0.98, width: 0.05, height: 0.02),
            view: CGSize(width: 800, height: 300)
        )
        XCTAssertEqual(crop.crop.origin, .zero)
        XCTAssertEqual(try XCTUnwrap(crop.mark).minX, -3, accuracy: 0.01)
    }

    func test_without_a_word_the_whole_page_shows() {
        let crop = ScanCrop(page: page, box: nil, view: CGSize(width: 800, height: 300))
        XCTAssertNil(crop.mark)
        XCTAssertEqual(crop.shown, CGSize(width: 200, height: 300))
    }
}

@MainActor
final class ProofreadingSessionTests: XCTestCase {

    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProofreadingSessionTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: folder)
    }

    private let texts = [
        "The ship left port in 1006 with forty men & sailed on tor home.",
        "The sea was calm and the wind was fair.",
        "They came home again in the spring of 1907 with the tide.",
    ]
    private let printed = [
        "The ship left port in 1906 with forty men & sailed on for home.",
        "The sea was calm and the wind was fair.",
        "They came home again in the spring of 1901 with the tide.",
    ]

    /// Vision reads what the text has; the other reader what was printed.
    nonisolated private static func lines(_ text: String) -> [[ReadWord]] {
        [text.split(separator: " ").enumerated().map {
            ReadWord(text: String($1), box: CGRect(
                x: Double($0) * 0.06, y: 0.8, width: 0.05, height: 0.02
            ))
        }]
    }

    private func editor() async throws -> EditorViewModel {
        let url = folder.appendingPathComponent("book.epub")
        let blocks = texts.enumerated().flatMap { page, text in
            [Block.anchor(id: "hu-page-\(page)", label: "\(page + 1)"), .paragraph(runs: [InlineRun(text)])]
        }
        try EPUBBuilder().write(
            book: Book(title: "Book", author: "A", language: .en, chapters: [
                Chapter(title: "One", blocks: blocks, pageAnchors: texts.indices.map {
                    PageAnchor(pdfPage: $0, anchorId: "hu-page-\($0)")
                }),
            ]),
            to: url
        )
        // Only its name matters: the test brings its own scans.
        try Data().write(to: folder.appendingPathComponent("book.pdf"))
        let vm = EditorViewModel(epubURL: url)
        for _ in 0..<500 where vm.pageMap == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(vm.canProofread)
        return vm
    }

    private func session(_ vm: EditorViewModel) throws -> ProofreadingSession {
        let texts = texts, printed = printed
        let session = try XCTUnwrap(ProofreadingSession(vm: vm, startingAt: nil) { _, page, _ in
            let context = CGContext(
                data: nil, width: 20, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            )!
            return .init(image: context.makeImage()!, reading: .init(
                vision: Self.lines(texts[page]), second: Self.lines(printed[page])
            ))
        })
        session.includesDictionaryWords = false
        return session
    }

    private func settle(_ session: ProofreadingSession) async throws {
        for _ in 0..<500 where session.phase == .reading {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func text(_ vm: EditorViewModel) throws -> String {
        let book = try XCTUnwrap(vm.book), map = try XCTUnwrap(vm.pageMap)
        return try XCTUnwrap(vm.readChapterText(
            book.workingDirectory.appendingPathComponent(map.entries[0].xhtmlFile)
        ))
    }

    func test_words_are_fixed_in_place_and_the_next_page_follows() async throws {
        let vm = try await editor()
        let session = try session(vm)
        session.start()
        try await settle(session)
        XCTAssertEqual(session.items.map(\.word.text), ["1006", "tor"])
        XCTAssertEqual(session.suggestions.first, "1906")
        XCTAssertTrue(session.context.before.hasSuffix("left port in "))
        XCTAssertTrue(session.context.after.hasPrefix(" with forty men & sailed"))

        session.replace(with: "in 1906")
        XCTAssertEqual(session.current?.text, "tor")
        session.replace(with: "for")
        try await settle(session)
        XCTAssertTrue(try text(vm).contains(
            "The ship left port in in 1906 with forty men &amp; sailed on for home."
        ))
        XCTAssertEqual(session.replacedCount, 2)
        XCTAssertTrue(vm.isDirty)

        // The second page has nothing to check.
        XCTAssertEqual(session.phase, .pageIsClean)
        session.nextPage()
        try await settle(session)
        XCTAssertEqual(session.current?.text, "1907")
        session.keep()
        XCTAssertEqual(session.phase, .finished)
        XCTAssertEqual(session.checkedCount, 3)
        session.finish()
    }

    func test_back_returns_to_a_word_that_was_changed() async throws {
        let vm = try await editor()
        let session = try session(vm)
        session.start()
        try await settle(session)
        session.replace(with: "<1906>")
        session.back()
        XCTAssertEqual(session.current?.text, "<1906>")
        session.replace(with: "1906")
        XCTAssertTrue(try text(vm).contains("port in 1906 with forty"))
        XCTAssertEqual(session.current?.text, "tor")
        session.finish()
    }

    func test_checked_pages_are_remembered_in_the_saved_book() async throws {
        let vm = try await editor()
        let session = try session(vm)
        session.start()
        try await settle(session)
        session.replace(with: "1906")
        session.keep()
        try await settle(session)
        session.finish()
        await vm.save()

        let again = EditorViewModel(epubURL: folder.appendingPathComponent("book.epub"))
        for _ in 0..<500 where again.pageMap == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(try self.session(again).checkedCount, 2)
        XCTAssertTrue(try text(again).contains("port in 1906 with"))
    }
}
