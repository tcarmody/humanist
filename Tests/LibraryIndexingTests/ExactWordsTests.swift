import XCTest
import ZIPFoundation
@testable import LibraryIndexing

final class ExactWordsTests: XCTestCase {
    func test_questionWordsAreLeftOut_numbersAndPhrasesStay() {
        let words = ExactWords(question: "What did Adams say about “the dynamo” in 1900?")
        XCTAssertEqual(words?.phrases, [["adams"], ["the", "dynamo"], ["1900"]])
        XCTAssertNil(ExactWords(question: "What is this book about?"))
        XCTAssertEqual(ExactWords(question: "the \" sea")?.phrases, [["sea"]])
    }

    func test_rarestWordsDecideTheOrder() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExactWordsTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = try FullTextIndex(url: folder.appendingPathComponent("passages.sqlite"))
        let common = (0..<20).map { "<p>The iron trade, part \($0).</p>" }.joined()
        let a = UUID(), b = UUID()
        _ = try await index.update(a, epubURL: book(in: folder, common + "<p>Iron in 1862.</p>"))
        _ = try await index.update(b, epubURL: book(in: folder, "<p>Copper in 1862.</p>"))

        let words = try XCTUnwrap(ExactWords(question: "How much iron was sold in 1862?"))
        let all = try await index.passages(with: words, limit: 3)
        XCTAssertEqual(all.prefix(2).map(\.passage.text), ["Iron in 1862.", "Copper in 1862."])
        XCTAssertEqual(all.first?.libraryID, a)
        let one = try await index.passages(with: words, among: [b], limit: 3)
        XCTAssertEqual(one.map(\.passage.text), ["Copper in 1862."])
        let none = try await index.passages(with: words, among: [], limit: 3)
        XCTAssertEqual(none, [])
        let unknown = try XCTUnwrap(ExactWords(question: "zeppelin"))
        let nothing = try await index.passages(with: unknown, limit: 3)
        XCTAssertEqual(nothing, [])
    }

    private func book(in folder: URL, _ body: String) throws -> URL {
        let url = folder.appendingPathComponent("\(UUID().uuidString).epub")
        let archive = try Archive(url: url, accessMode: .create)
        for (path, text) in [
            ("META-INF/container.xml", """
                <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                <rootfiles><rootfile full-path="content.opf"/></rootfiles></container>
                """),
            ("content.opf", """
                <package xmlns="http://www.idpf.org/2007/opf"><manifest>\
                <item id="c" href="c.xhtml" media-type="application/xhtml+xml"/></manifest>\
                <spine><itemref idref="c"/></spine></package>
                """),
            ("c.xhtml", "<html><body>\(body)</body></html>"),
        ] {
            let data = Data(text.utf8)
            try archive.addEntry(
                with: path, type: .file, uncompressedSize: Int64(data.count)
            ) { position, size in data.subdata(in: Int(position)..<Int(position) + size) }
        }
        return url
    }
}
