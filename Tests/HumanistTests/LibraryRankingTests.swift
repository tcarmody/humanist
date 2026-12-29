import AI
import XCTest
@testable import Humanist
@testable import LibraryIndexing

final class LibraryRankingTests: XCTestCase {
    private struct Backend: EmbeddingBackend {
        let identifier = "test", dimension = 2
        func embed(_ texts: [String]) async throws -> [[Float]] { texts.map { _ in [1, 0] } }
    }

    private let book = URL(fileURLWithPath: "/tmp/a.epub")
    private let other = URL(fileURLWithPath: "/tmp/b.epub")

    private func digest(
        _ vectors: [[Float]], mentions: [String: [Int]] = [:]
    ) -> BookDigest {
        let sidecar = EmbeddingsSidecar(
            schemaVersion: EmbeddingsSidecar.currentSchemaVersion,
            backendIdentifier: "test", dimension: 2,
            paragraphs: vectors.enumerated().map {
                .init(chapterIdx: 0, paragraphIdx: $0, textHash: "", vector: $1)
            },
            hierarchy: nil,
            entities: BookEntityIndex(
                mentions: mentions.mapValues { $0.map { .init(chapterIdx: 0, paragraphIdx: $0) } },
                displayNames: [:]
            )
        )
        return BookDigest(data: try! BookDigest.encode(sidecar))!
    }

    /// Twenty paragraphs, each a little further from the question.
    private var library: LibraryEmbeddingIndex {
        LibraryEmbeddingIndex(
            sources: [.init(epubURL: book, bookTitle: "A", bookAuthor: nil, digest: digest(
                (0..<20).map { [1, Float($0) / 10] }, mentions: ["foucault": [12, 15]]
            ))],
            backend: Backend(), stats: .init(indexed: 1, unindexed: 0, backendMismatch: 0)
        )
    }

    private func exact(_ url: URL, _ paragraph: Int) -> LibraryEmbeddingIndex.Hit {
        .init(epubURL: url, bookTitle: "", bookAuthor: nil, chapterIdx: 0,
              paragraphIdx: paragraph, text: "found", score: 0)
    }

    func test_exactMatchMovesAParagraphUp() {
        let hits = library.search(queryVector: [1, 0], topK: 3, exactHits: [exact(book, 9)])
        XCTAssertEqual(hits.map(\.paragraphIdx), [9, 0, 1])
    }

    func test_exactMatchInABookWithoutVectorsGetsAPlace() {
        let hits = library.search(queryVector: [1, 0], topK: 3, exactHits: [exact(other, 4)])
        XCTAssertTrue(hits.contains { $0.epubURL == other && $0.text == "found" })
        XCTAssertEqual(hits.count, 3)
    }

    func test_withoutExactMatchesMeaningAloneDecides() {
        let hits = library.search(queryVector: [1, 0], topK: 3)
        XCTAssertEqual(hits.map(\.paragraphIdx), [0, 1, 2])
    }

    func test_passagesWithTheNameMoveUpInOrderOfMeaning() {
        let hits = library.search(queryVector: [1, 0], topK: 3, names: ["foucault"])
        XCTAssertEqual(hits.map(\.paragraphIdx), [12, 15, 0])
    }

    func test_excludedAndUnchosenBooksGiveNothing() {
        XCTAssertTrue(library.search(queryVector: [1, 0], excluding: [book]).isEmpty)
        XCTAssertTrue(library.search(queryVector: [1, 0], restrictTo: [other]).isEmpty)
    }

    func test_scrapsComeLast() {
        func hit(_ number: Int, _ text: String) -> LibraryEmbeddingIndex.Hit {
            .init(epubURL: book, bookTitle: "", bookAuthor: nil, chapterIdx: 0,
                  paragraphIdx: number, text: text, score: 0)
        }
        let long = String(repeating: "word ", count: 20)
        let hits = [hit(0, "Iron, 12, 40"), hit(1, long), hit(2, "CHAPTER IV"), hit(3, long)]
        func order(_ count: Int) -> [Int] {
            LibraryEmbeddingIndex.withoutScraps(hits, count: count).map(\.paragraphIdx)
        }
        XCTAssertEqual(order(2), [1, 3])
        XCTAssertEqual(order(4), [1, 3, 0, 2])
    }

    /// Compares rankings on a real library. Set HUMANIST_RANK_QUESTIONS to a
    /// JSON file of `[{"id", "question", "relevant": ["<library id>#chapter#paragraph"]}]`,
    /// HUMANIST_RANK_FOLDER to a folder with COPIES of `library.json`,
    /// `passages.sqlite` and the embeddings, and HUMANIST_RANK_OUT to a file
    /// for the results.
    @MainActor
    func test_probe_ranking() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let questionsPath = env["HUMANIST_RANK_QUESTIONS"],
              let folderPath = env["HUMANIST_RANK_FOLDER"], let out = env["HUMANIST_RANK_OUT"]
        else { throw XCTSkip("Set HUMANIST_RANK_… to compare rankings.") }
        struct Question: Decodable { let id: String, question: String, relevant: [String] }
        struct Catalog: Decodable { let entries: [LibraryEntry] }
        struct Row: Encodable {
            let id: String, ranking: String, seconds: Double
            /// Places of the relevant passages in the first 12, from 1.
            let places: [Int]
            /// The first 12, as in `relevant`.
            let hits: [String]
        }
        let folder = URL(fileURLWithPath: folderPath)
        let questions = try JSONDecoder().decode(
            [Question].self, from: Data(contentsOf: URL(fileURLWithPath: questionsPath))
        )
        let entries = try JSONDecoder().decode(
            Catalog.self, from: Data(contentsOf: folder.appendingPathComponent("library.json"))
        ).entries
        let store = EmbeddingsSidecarStore(baseDirectory: folder.appendingPathComponent("embeddings"))
        let backend = try await OllamaEmbeddingBackend.make(
            model: EmbeddingBackendChoice.defaultOllamaModel
        )
        let library = LibraryEmbeddingIndex.build(
            libraryEntries: entries, backend: backend, store: store
        )
        print("Books with vectors: \(library.stats.indexed), paragraphs: \(library.totalParagraphCount)")
        let keywords = LibraryKeywordIndex(libraryEntries: entries, store: store)
        let index = try FullTextIndex(url: folder.appendingPathComponent("passages.sqlite"))
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let idByURL = Dictionary(entries.map { ($0.epubURL, $0.id) }, uniquingKeysWith: { a, _ in a })
        var texts: [String: String] = [:]
        for source in library.sources {
            guard let id = idByURL[source.epubURL],
                  let sidecar = store.read(for: source.epubURL, libraryID: id) else { continue }
            for entry in sidecar.paragraphs {
                texts["\(id)#\(entry.chapterIdx)#\(entry.paragraphIdx)"] = entry.text
            }
        }
        func withText(_ hit: LibraryEmbeddingIndex.Hit) -> LibraryEmbeddingIndex.Hit {
            guard hit.text == nil, let id = idByURL[hit.epubURL] else { return hit }
            return .init(
                epubURL: hit.epubURL, bookTitle: hit.bookTitle, bookAuthor: hit.bookAuthor,
                chapterIdx: hit.chapterIdx, paragraphIdx: hit.paragraphIdx,
                text: texts["\(id)#\(hit.chapterIdx)#\(hit.paragraphIdx)"], score: hit.score
            )
        }

        var rows: [Row] = []
        for question in questions {
            guard let vector = try await backend.embedQuery([question.question]).first else { continue }
            func rank(_ name: String, limit: Int, dropsScraps: Bool) async throws {
                let start = Date()
                var exact: [LibraryEmbeddingIndex.Hit] = []
                if limit > 0, let words = ExactWords(question: question.question) {
                    exact = try await index.passages(with: words, limit: limit).compactMap {
                        guard let entry = byID[$0.libraryID] else { return nil }
                        return .init(
                            epubURL: entry.epubURL, bookTitle: entry.title, bookAuthor: entry.author,
                            chapterIdx: $0.passage.chapterIdx, paragraphIdx: $0.passage.paragraphIdx,
                            text: $0.passage.text, score: 0
                        )
                    }
                }
                let seconds = Date().timeIntervalSince(start)
                let found = library.search(
                    queryVector: vector,
                    topK: dropsScraps ? 12 * LibraryEmbeddingIndex.spareHits : 12,
                    names: library.names(in: question.question),
                    keywordHits: keywords.search(query: question.question, topK: 20),
                    exactHits: exact
                )
                let hits = (dropsScraps
                    ? LibraryEmbeddingIndex.withoutScraps(found.map(withText), count: 12) : found
                ).map {
                    "\(idByURL[$0.epubURL]?.uuidString ?? "?")#\($0.chapterIdx)#\($0.paragraphIdx)"
                }
                rows.append(Row(
                    id: question.id, ranking: name, seconds: seconds,
                    places: hits.indices.filter { question.relevant.contains(hits[$0]) }.map { $0 + 1 },
                    hits: hits
                ))
            }
            try await rank("now", limit: 0, dropsScraps: false)
            try await rank("phrases", limit: 12, dropsScraps: false)
            try await rank("no scraps", limit: 0, dropsScraps: true)
            try await rank("both", limit: 12, dropsScraps: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        try encoder.encode(rows).write(to: URL(fileURLWithPath: out))
    }
}
