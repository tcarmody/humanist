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

    private func hit(_ number: Int, _ text: String) -> LibraryEmbeddingIndex.Hit {
        .init(epubURL: book, bookTitle: "", bookAuthor: nil, chapterIdx: 0,
              paragraphIdx: number, text: text, score: 0)
    }

    private func order(
        _ texts: [String], _ count: Int, for question: String = "What is power?"
    ) -> [Int] {
        LibraryEmbeddingIndex.selection(
            of: texts.enumerated().map { hit($0, $1) }, for: question, count: count
        ).map(\.paragraphIdx)
    }

    private let power = "Power is not something that is acquired, seized, or shared, something "
        + "that one holds on to or allows to slip away."
    private let violence = "Violence can always destroy power; out of the barrel of a gun grows "
        + "the most effective command, but what never can grow out of it is power."
    private let entry = "Arendt, Hannah. On Violence. New York: Harcourt, Brace and World, 1970."

    func test_scrapsComeLast() {
        let texts = ["Iron, 12, 40", power, "CHAPTER IV", violence]
        XCTAssertEqual(order(texts, 2), [1, 3])
        XCTAssertEqual(order(texts, 4), [1, 3, 0, 2])
    }

    func test_listsOfSourcesComeAfterProse() {
        XCTAssertEqual(order(["Iron, 12, 40", entry, power, violence], 4), [2, 3, 1, 0])
    }

    func test_aQuestionAboutSourcesKeepsLists() {
        XCTAssertEqual(
            order([entry, power], 2, for: "What is in the bibliography on violence?"), [0, 1]
        )
    }

    func test_theSamePassageFromAnotherCopyIsLeftOut() {
        let scanned = power.replacingOccurrences(of: "seized", with: "seizcd").uppercased()
        XCTAssertEqual(order([power, scanned, power, violence], 3), [0, 3])
    }

    func test_aPassageQuotedInALongerOneIsKept() {
        let comment = "Foucault's account has often been misread. " + power + " " + violence
            + " Read together, these two sentences show how far apart their authors stand, since "
            + "the one describes a relation and the other a capacity that people have in common."
        XCTAssertEqual(order([comment, power], 2), [0, 1])
    }

    func test_passagesWithoutTextAreKept() {
        XCTAssertEqual(order(["", ""], 2), [0, 1])
    }

    func test_listsOfSourcesAreRecognized() {
        for text in [
            entry,
            "———. The Human Condition. 2nd ed. Chicago: University of Chicago Press, 1998.",
            "Butler, Judith. “Performative Acts and Gender Constitution.” Theatre Journal 40, no. 4 (1988): 519–31.",
            "12. Michel Foucault, Discipline and Punish, trans. Alan Sheridan (New York: Vintage, 1979), 26.",
            "Copyright © 1970 by Hannah Arendt. All rights reserved. Printed in the United States.",
            "Also by Hannah Arendt: The Origins of Totalitarianism, Between Past and Future",
            "The Origins of Totalitarianism Eichmann in Jerusalem Between Past and Future Men in Dark Times Crises of the Republic",
            "McLuhan, M. 1967. The Medium Is the Message. New York: Bantam.",
            "Lee, Dwight E., ed. The Outbreak of the First World War: Causes and Responsibilities. Lexington, Mass., 1970, 1975.",
            "9. Walter Benjamin, ‘The Work of Art in an Age of Mechanical Reproduction’ in Illuminations (London, 1968).",
            "William James, “The Continuity of Experience,” in The Writings of William James, 296.",
            "1. The Decline and Fall of the Roman Empire, vol. 1, chap. 4.",
            "13. On the concept of the aura, see Miriam Bratu Hansen, \"Benjamin's Aura,\"",
            "Hannah Arendt: the last interview and other conversations / Hannah Arendt.",
            "THE WILL TO BELIEVE AND HUMAN IMMORTALITY, William James. (0-486-20291-7)",
            "*** END OF THIS PROJECT GUTENBERG EBOOK THE DECLINE AND FALL OF THE ROMAN EMPIRE ***",
        ] {
            XCTAssertTrue(PassageKind.isListOfSources(text), text)
        }
    }

    func test_proseIsNotAListOfSources() {
        for text in [
            power, violence,
            "In 1951, when The Origins of Totalitarianism appeared, Arendt was still stateless, and she would not become a citizen until December.",
            "See Quentin Skinner, Liberty before Liberalism (Cambridge: Cambridge University Press, 1998), who argues that this view was already common, and that it is mistaken to trace it to Hobbes.",
            "Darwin, Charles, was the fifth child of a wealthy doctor; he had been sent to Edinburgh in 1825.",
            "Among the guests were Virginia Woolf, Leonard Woolf, Clive Bell, Lytton Strachey and Maynard Keynes, who had arrived late.",
            "28. Similarly, Walter Benjamin describes the aura of the work of art as a “unique phenomenon of distance,” in “The Work of Art in the Age of Mechanical Reproduction,” Illuminations (New York: Schocken, 1969), 222.",
            "THE MEMORY OF THESE SERVICES WAS SOON LOST, AND THE SENATE FORGOT THAT IT HAD ONCE FEARED THE LEGIONS OF THE NORTH.",
            "Paris, July 1789. Crowds gathered in the gardens of the palace, and by evening the first barricades stood near the river.",
            "Virginia Woolf (January 25, 1882 – March 28, 1941) was an English novelist and essayist, regarded as one of the foremost modernist writers of the twentieth century.",
            "“Shall I compare thee to a summer's day? / Thou art more lovely and more temperate.” The comparison fails at once.",
        ] {
            XCTAssertFalse(PassageKind.isListOfSources(text), text)
        }
    }

    /// Writes down what chat would get for some questions on a real library,
    /// with the selection of 2026-12-29 and with the present one. Set
    /// HUMANIST_RANK_QUESTIONS to a JSON file of `[{"id", "question"}]`,
    /// HUMANIST_RANK_FOLDER to a folder with COPIES of `library.json`,
    /// `passages.sqlite` and the embeddings, and HUMANIST_RANK_OUT to a file
    /// for the results.
    @MainActor
    func test_probe_ranking() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let questionsPath = env["HUMANIST_RANK_QUESTIONS"],
              let folderPath = env["HUMANIST_RANK_FOLDER"], let out = env["HUMANIST_RANK_OUT"]
        else { throw XCTSkip("Set HUMANIST_RANK_… to compare rankings.") }
        struct Question: Decodable { let id: String, question: String }
        struct Catalog: Decodable { let entries: [LibraryEntry] }
        struct Passage: Encodable {
            let place: String, title: String, author: String?, text: String
            let isScrap: Bool, isListOfSources: Bool
            /// The first earlier passage of the pool that this one repeats.
            let repeats: Int?
        }
        struct Row: Encodable {
            let id: String, question: String, secondsBefore: Double, secondsAfter: Double
            /// Every passage looked up, best first.
            let pool: [Passage]
            /// Places of the chosen passages.
            let before: [String], after: [String]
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
        func place(_ hit: LibraryEmbeddingIndex.Hit) -> String {
            "\(idByURL[hit.epubURL]?.uuidString ?? "?")#\(hit.chapterIdx)#\(hit.paragraphIdx)"
        }

        var rows: [Row] = []
        for item in questions {
            guard let vector = try await backend.embedQuery([item.question]).first else { continue }
            var exact: [LibraryEmbeddingIndex.Hit] = []
            if let words = ExactWords(question: item.question) {
                exact = try await index.passages(with: words, limit: 12).compactMap {
                    guard let entry = byID[$0.libraryID] else { return nil }
                    return .init(
                        epubURL: entry.epubURL, bookTitle: entry.title, bookAuthor: entry.author,
                        chapterIdx: $0.passage.chapterIdx, paragraphIdx: $0.passage.paragraphIdx,
                        text: $0.passage.text, score: 0
                    )
                }
            }
            func search(_ topK: Int) -> [LibraryEmbeddingIndex.Hit] {
                library.search(
                    queryVector: vector, topK: topK, names: library.names(in: item.question),
                    keywordHits: keywords.search(query: item.question, topK: 20), exactHits: exact
                )
            }
            let start = Date()
            let old = search(36)
            func isScrap(_ hit: LibraryEmbeddingIndex.Hit) -> Bool {
                hit.text.map { $0.count < LibraryEmbeddingIndex.scrapLength } ?? false
            }
            let before = (old.filter { !isScrap($0) } + old.filter(isScrap)).prefix(12)
            let middle = Date()
            let pool = search(12 * LibraryEmbeddingIndex.spareHits)
            let after = LibraryEmbeddingIndex.selection(of: pool, for: item.question, count: 12)
            let end = Date()
            let prints = pool.map { PassagePrint($0.text ?? "") }
            rows.append(Row(
                id: item.id, question: item.question,
                secondsBefore: middle.timeIntervalSince(start),
                secondsAfter: end.timeIntervalSince(middle),
                pool: pool.enumerated().map { number, hit in
                    Passage(
                        place: place(hit), title: hit.bookTitle, author: hit.bookAuthor,
                        text: hit.text ?? "", isScrap: isScrap(hit),
                        isListOfSources: PassageKind.isListOfSources(hit.text ?? ""),
                        repeats: prints[..<number].firstIndex { prints[number].repeats($0) }
                    )
                },
                before: before.map(place), after: after.map(place)
            ))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(rows).write(to: URL(fileURLWithPath: out))
    }
}
