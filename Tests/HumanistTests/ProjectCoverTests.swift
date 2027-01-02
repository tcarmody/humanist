import AppKit
import EPUB
import Writing
import XCTest
@testable import Humanist

@MainActor
final class ProjectCoverTests: XCTestCase {

    private func size(_ jpeg: Data?) throws -> [Int] {
        let data = try XCTUnwrap(jpeg)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8])
        let image = try XCTUnwrap(NSBitmapImageRep(data: data))
        return [image.pixelsWide, image.pixelsHigh]
    }

    private func picture(_ width: Int, _ height: Int) throws -> Data {
        let image = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try XCTUnwrap(image.representation(using: .png, properties: [:]))
    }

    func test_everyDesignIsDrawn() throws {
        var cover = ProjectCover(project: UUID())
        var all: Set<Data> = []
        for design in [ProjectCover.Design.plain, .label, .arches] {
            cover.design = design
            let jpeg = cover.jpeg(title: "On Bridges", author: "A. Writer")
            XCTAssertEqual(try size(jpeg), [1600, 2400])
            all.insert(jpeg!)
        }
        XCTAssertEqual(all.count, 3)
        cover.design = .none
        XCTAssertNil(cover.jpeg(title: "On Bridges", author: ""))
    }

    func test_ownPictures() throws {
        var cover = ProjectCover(project: UUID())
        XCTAssertFalse(cover.usePicture(Data("no picture".utf8)))
        XCTAssertEqual(cover.design, .plain)
        XCTAssertTrue(cover.usePicture(try picture(3000, 4800)))
        XCTAssertEqual(try size(cover.jpeg(title: "", author: "")), [1500, 2400])
        // What is clear in the picture is white, not black.
        let pixel = try XCTUnwrap(NSBitmapImageRep(data: cover.picture!)?.colorAt(x: 5, y: 5))
        XCTAssertGreaterThan(pixel.redComponent, 0.95)
    }

    func test_isKeptAndExported() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ReadingStore(directory: folder)
        var project = WritingProject(title: "On Bridges", author: "A. Writer", by: "a")
        let section = project.add("Water", by: "a")
        var cover = ProjectCover.stored(for: project, in: store)
        cover.design = .arches
        cover.tone = .paper
        cover.keep(in: store, sync: nil)
        let kept = ProjectCover.stored(for: project, in: store)
        XCTAssertEqual(kept.design, .arches)
        XCTAssertEqual(kept.tone, .paper)

        let file = folder.appendingPathComponent("book.epub")
        let jpeg = cover.jpeg(title: "On Bridges", author: "A. Writer")
        try BookWriter.write(
            project.manuscript(texts: [section: [DraftBlock(.paragraph, "Text.")]], unwritten: .leaveOut),
            cover: jpeg, to: file
        )
        XCTAssertEqual(try CoverExtractor.coverImageData(epubURL: file), jpeg)
        XCTAssertEqual(try EPUBBook.open(epubURL: file).spine.count, 2)
    }
}
