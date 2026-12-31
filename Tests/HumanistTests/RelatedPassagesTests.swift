import AI
import XCTest
@testable import Humanist
@testable import LibraryIndexing

@MainActor
final class RelatedPassagesTests: XCTestCase {
    private struct Backend: EmbeddingBackend {
        let identifier = "test", dimension = 2
        func embed(_ texts: [String]) async throws -> [[Float]] { texts.map { _ in [1, 0] } }
    }

    private let selected = "Power is not something that is acquired, seized, or shared, something "
        + "that one holds on to or allows to slip away."
    private let near = "Violence can always destroy power; out of the barrel of a gun grows "
        + "the most effective command, but what never can grow out of it is power."
    private let next = "Those who oppose violence with mere power will soon find that they are "
        + "confronted not by men but by the artifacts that men have made."
    private let third = "The extreme form of power is all against one, and the extreme form of "
        + "violence is one against all, and this is never possible without instruments."
    private let list = "Arendt, Hannah. On Violence. New York: Harcourt, Brace and World, 1970."

    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/\(name).epub") }

    /// Passages a little further from the selection one after another.
    private func book(
        _ name: String, title: String, author: String?, _ texts: [String]
    ) -> LibraryEmbeddingIndex.Source {
        let sidecar = EmbeddingsSidecar(
            schemaVersion: EmbeddingsSidecar.currentSchemaVersion,
            backendIdentifier: "test", dimension: 2,
            paragraphs: texts.enumerated().map {
                .init(chapterIdx: 0, paragraphIdx: $0, textHash: "",
                      vector: [1, Float($0) / 10], text: $1)
            },
            hierarchy: nil, entities: nil
        )
        return .init(
            epubURL: url(name), bookTitle: title, bookAuthor: author,
            digest: BookDigest(data: try! BookDigest.encode(sidecar))!
        )
    }

    private func find(in sources: [LibraryEmbeddingIndex.Source]) -> [LibraryEmbeddingIndex.Hit] {
        RelatedPassages.find(
            selected, vector: [1, 0], from: url("open"),
            title: "The Will to Knowledge", author: "Michel Foucault",
            in: LibraryEmbeddingIndex(
                sources: sources, backend: Backend(),
                stats: .init(indexed: sources.count, unindexed: 0, backendMismatch: 0)
            )
        )
    }

    func test_theOpenBookAndItsOtherCopiesAreLeftOut() {
        let hits = find(in: [
            book("open", title: "The Will to Knowledge", author: "Michel Foucault", [near]),
            book("copy", title: "The Will to Knowledge", author: "Foucault, Michel", [next]),
            book("other", title: "On Violence", author: "Hannah Arendt", [third]),
        ])
        XCTAssertEqual(hits.map(\.epubURL), [url("other")])
    }

    func test_theSelectedWordsInAnAnthologyAreLeftOut() {
        let hits = find(in: [
            book("reader", title: "The Foucault Reader", author: "Paul Rabinow", [selected, near]),
        ])
        XCTAssertEqual(hits.map(\.text), [near])
    }

    func test_aBookGivesTwoPassagesAndNoSources() {
        let hits = find(in: [
            book("other", title: "On Violence", author: "Hannah Arendt", [list, near, next, third]),
        ])
        XCTAssertEqual(hits.map(\.text), [near, next])
    }

    /// Prints what is found in a real library, to read and compare. Set
    /// HUMANIST_RELATED_CATALOG to a library.json and
    /// HUMANIST_RELATED_EMBEDDINGS to its Embeddings folder. Both are only
    /// read. Needs Ollama with the model that indexed the books.
    func test_probe_realLibrary() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let catalog = env["HUMANIST_RELATED_CATALOG"],
              let embeddings = env["HUMANIST_RELATED_EMBEDDINGS"]
        else { throw XCTSkip("Set HUMANIST_RELATED_… to look through a real library.") }
        let entries = try XCTUnwrap(
            LibraryCatalog.decode(Data(contentsOf: URL(fileURLWithPath: catalog)))
        ).entries
        let backend = try await OllamaEmbeddingBackend.make(
            model: env["HUMANIST_RELATED_MODEL"] ?? EmbeddingBackendChoice.defaultOllamaModel
        )
        let library = LibraryEmbeddingIndex.build(
            libraryEntries: entries, backend: backend,
            store: EmbeddingsSidecarStore(baseDirectory: URL(fileURLWithPath: embeddings)),
            makesMissing: false
        )
        print("Books \(library.stats.indexed), passages \(library.totalParagraphCount)")
        // Spread over the library, the same ones each time.
        let step = max(library.sources.count / 10, 1)
        for number in stride(from: step / 2, to: library.sources.count, by: step) {
            let source = library.sources[number]
            let texts = (0..<source.digest.passageCount).compactMap(source.digest.text(of:))
                .filter { (300...900).contains($0.count) && !PassageKind.isListOfSources($0) }
            guard !texts.isEmpty else { continue }
            let text = texts[texts.count / 2]
            print("\n##### \(source.bookTitle)\n\(text)")
            for (name, vectors) in [
                ("as a question", try await backend.embedQuery([text])),
                ("as a passage", try await backend.embed([text])),
            ] {
                let start = Date()
                let hits = RelatedPassages.find(
                    text, vector: vectors[0], from: source.epubURL,
                    title: source.bookTitle, author: source.bookAuthor, in: library
                )
                print(String(format: "\n--- %@, %.2f s", name, Date().timeIntervalSince(start)))
                for hit in hits.prefix(6) {
                    print("* [\(hit.bookTitle)] \((hit.text ?? "").prefix(300))")
                }
            }
        }
    }
}
