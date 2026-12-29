import XCTest
@testable import LibraryIndexing

final class BookDigestTests: XCTestCase {

    private let long = String(repeating: "word ", count: 20)
    private var folder: URL!
    private var store: EmbeddingsSidecarStore!
    private let id = UUID()
    private var epub: URL { folder.appendingPathComponent("a.epub") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("book-digest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = EmbeddingsSidecarStore(baseDirectory: folder.appendingPathComponent("store"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func sidecar(
        _ passages: [(place: (Int, Int), text: String?, vector: [Float])],
        entities: BookEntityIndex? = nil, backend: String = "test"
    ) -> EmbeddingsSidecar {
        EmbeddingsSidecar(
            schemaVersion: EmbeddingsSidecar.currentSchemaVersion, backendIdentifier: backend,
            dimension: passages.first?.vector.count ?? 3,
            paragraphs: passages.map {
                .init(chapterIdx: $0.place.0, paragraphIdx: $0.place.1, textHash: "",
                      vector: $0.vector, text: $0.text)
            },
            hierarchy: nil, entities: entities
        )
    }

    func test_passagesSurviveTheRoundTrip() throws {
        let digest = try XCTUnwrap(BookDigest(data: BookDigest.encode(sidecar([
            ((0, 4), "Σίγα " + long, [1, 0, 0]), ((2, 1), long + "é", [0, 1, 0]),
        ]))))
        XCTAssertEqual(digest.passageCount, 2)
        XCTAssertEqual(digest.text(of: 0), "Σίγα " + long)
        XCTAssertEqual(digest.text(of: 1), long + "é")
        XCTAssertEqual(digest.position(of: 1).chapterIdx, 2)
        XCTAssertEqual(digest.position(of: 1).paragraphIdx, 1)
        XCTAssertEqual(digest.passage(at: BookDigest.place(2, 1)), 1)
        XCTAssertNil(digest.passage(at: BookDigest.place(2, 2)))
    }

    func test_scoresAreCloseToTheExactCosines() throws {
        var generator = SystemRandomNumberGenerator()
        func vector() -> [Float] { (0..<768).map { _ in .random(in: -1...1, using: &generator) } }
        let vectors = (0..<50).map { _ in vector() }, question = vector()
        let digest = try XCTUnwrap(BookDigest(data: BookDigest.encode(sidecar(
            vectors.enumerated().map { ((0, $0), long, $1) }
        ))))
        for (score, vector) in zip(digest.scores(for: .init(question)), vectors) {
            XCTAssertEqual(
                Double(score), BookEmbeddingIndex.cosine(vector, question), accuracy: 0.002
            )
        }
    }

    func test_scrapsAreLeftOutUnlessThereIsNothingElse() throws {
        let mixed = try XCTUnwrap(BookDigest(data: BookDigest.encode(sidecar([
            ((0, 0), "Index, 12", [1, 0]), ((0, 1), long, [0, 1]),
        ]))))
        XCTAssertEqual(mixed.passageCount, 1)
        XCTAssertEqual(mixed.text(of: 0), long)
        let short = try XCTUnwrap(BookDigest(data: BookDigest.encode(sidecar([
            ((0, 0), "First line", [1, 0]), ((0, 1), "Second line", [0, 1]),
        ]))))
        XCTAssertEqual(short.passageCount, 2)
    }

    func test_namesAreFoundWithTheirPlaces() throws {
        let digest = try XCTUnwrap(BookDigest(data: BookDigest.encode(sidecar(
            [((0, 0), long, [1, 0])],
            entities: BookEntityIndex(
                mentions: [
                    "plato": [.init(chapterIdx: 0, paragraphIdx: 0)],
                    "émile": [.init(chapterIdx: 1, paragraphIdx: 7), .init(chapterIdx: 3, paragraphIdx: 0)],
                    "aristotle": [.init(chapterIdx: 2, paragraphIdx: 2)],
                ],
                displayNames: ["émile": "Émile"]
            )
        ))))
        let index = try XCTUnwrap(digest.index(ofName: "émile"))
        XCTAssertEqual(digest.name(index), "émile")
        XCTAssertEqual(digest.displayName(index), "Émile")
        XCTAssertEqual(digest.places(ofName: index), [BookDigest.place(1, 7), BookDigest.place(3, 0)])
        XCTAssertEqual(digest.mentionCount(ofName: index), 2)
        XCTAssertNotNil(digest.index(ofName: "aristotle"))
        XCTAssertNil(digest.index(ofName: "kant"))
    }

    func test_brokenFilesAreRefused() throws {
        let data = try BookDigest.encode(sidecar([((0, 0), long, [1, 0])]))
        XCTAssertNil(BookDigest(data: data.dropLast()))
        XCTAssertNil(BookDigest(data: Data()))
        XCTAssertNil(BookDigest(data: Data("something else entirely".utf8)))
    }

    func test_digestFollowsItsSidecar() throws {
        XCTAssertNil(store.digest(for: epub, libraryID: id))
        store.write(sidecar([((0, 0), long, [1, 0])]), for: epub, libraryID: id)
        XCTAssertEqual(
            store.digest(for: epub, libraryID: id, makesMissing: false)?.passageCount, 1
        )

        // A sidecar written without a digest, as older versions do.
        let changed = sidecar([((0, 0), long, [1, 0]), ((0, 1), long, [0, 1])], backend: "other")
        try EmbeddingsSidecarBinaryFormat.encode(changed)
            .write(to: store.writeURL(for: epub, libraryID: id))
        XCTAssertNil(store.digest(for: epub, libraryID: id, makesMissing: false))
        XCTAssertEqual(store.countMismatched(primaryPrefix: "test"), 1)
        XCTAssertEqual(store.digest(for: epub, libraryID: id)?.passageCount, 2)
        XCTAssertEqual(store.countMismatched(primaryPrefix: "other"), 0)

        store.clear(for: epub, libraryID: id)
        XCTAssertNil(store.digest(for: epub, libraryID: id))
    }
}
