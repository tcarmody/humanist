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

    /// Twenty paragraphs, each a little further from the question.
    private var library: LibraryEmbeddingIndex {
        LibraryEmbeddingIndex(
            sources: [.init(epubURL: book, bookTitle: "A", bookAuthor: nil, paragraphs: (0..<20).map {
                .init(chapterIdx: 0, paragraphIdx: $0, textHash: "", vector: [1, Float16($0) / 10])
            })],
            backend: Backend(), stats: .init(indexed: 1, unindexed: 0, backendMismatch: 0)
        )
    }

    private func exact(_ url: URL, _ paragraph: Int) -> LibraryEmbeddingIndex.Hit {
        .init(epubURL: url, bookTitle: "", bookAuthor: nil, chapterIdx: 0,
              paragraphIdx: paragraph, textHash: "", text: "found", score: 0)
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
        let entities = LibraryEntityIndex.build(libraryEntries: entries, store: store)
        let index = try FullTextIndex(url: folder.appendingPathComponent("passages.sqlite"))
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let idByURL = Dictionary(entries.map { ($0.epubURL, $0.id) }, uniquingKeysWith: { a, _ in a })
        let withVectors = Set(library.sources.compactMap { idByURL[$0.epubURL] })

        var rows: [Row] = []
        for question in questions {
            guard let vector = try await backend.embedQuery([question.question]).first else { continue }
            func rank(_ name: String, among allowed: Set<UUID>?, limit: Int) async throws {
                let start = Date()
                var exact: [LibraryEmbeddingIndex.Hit] = []
                if limit > 0, let words = ExactWords(question: question.question) {
                    exact = try await index.passages(with: words, among: allowed, limit: limit).compactMap {
                        guard let entry = byID[$0.libraryID] else { return nil }
                        return .init(
                            epubURL: entry.epubURL, bookTitle: entry.title, bookAuthor: entry.author,
                            chapterIdx: $0.passage.chapterIdx, paragraphIdx: $0.passage.paragraphIdx,
                            textHash: "", text: $0.passage.text, score: 0
                        )
                    }
                }
                let seconds = Date().timeIntervalSince(start)
                let hits = library.search(
                    queryVector: vector, topK: 12,
                    entityMatches: LibraryChatViewModel.computeLibraryEntityAnchors(
                        query: question.question, entities: entities
                    ),
                    keywordHits: keywords.search(query: question.question, topK: 20),
                    exactHits: exact
                ).map {
                    "\(idByURL[$0.epubURL]?.uuidString ?? "?")#\($0.chapterIdx)#\($0.paragraphIdx)"
                }
                rows.append(Row(
                    id: question.id, ranking: name, seconds: seconds,
                    places: hits.indices.filter { question.relevant.contains(hits[$0]) }.map { $0 + 1 },
                    hits: hits
                ))
            }
            try await rank("now", among: withVectors, limit: 0)
            try await rank("exact 12", among: withVectors, limit: 12)
            try await rank("exact 6", among: withVectors, limit: 6)
            try await rank("exact 12, all books", among: nil, limit: 12)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        try encoder.encode(rows).write(to: URL(fileURLWithPath: out))
    }
}
