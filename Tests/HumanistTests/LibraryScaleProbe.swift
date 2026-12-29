import AI
import XCTest
@testable import Humanist
@testable import LibraryIndexing

/// Measures library chat and Topics on a library of any size, made of copies
/// of real sidecars. Set HUMANIST_SCALE_EMBEDDINGS to a folder with `.emb`
/// files, which is only read, and HUMANIST_SCALE_BOOKS to the number of books.
@MainActor
final class LibraryScaleProbe: XCTestCase {

    private struct Backend: EmbeddingBackend {
        let identifier: String, dimension: Int
        func embed(_ texts: [String]) async throws -> [[Float]] { [] }
    }

    /// Memory that belongs to the process, in MB. Mapped files don't count.
    private var footprint: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size
        )
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Int(info.phys_footprint) / 1_048_576
    }

    private func timed<T>(_ label: String, _ work: () -> T) -> T {
        let start = Date()
        let result = work()
        print(String(
            format: "%@: %.2f s, footprint %d MB",
            label, Date().timeIntervalSince(start), footprint
        ))
        return result
    }

    func test_probe_scale() throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["HUMANIST_SCALE_EMBEDDINGS"],
              let wanted = Int(env["HUMANIST_SCALE_BOOKS"] ?? "")
        else { throw XCTSkip("Set HUMANIST_SCALE_… to measure a large library.") }
        let originals = try FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "emb" }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("library-scale-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)

        // Copies on APFS take no space.
        var entries: [LibraryEntry] = []
        for number in 0..<wanted {
            let id = UUID()
            try FileManager.default.copyItem(
                at: originals[number % originals.count],
                to: temp.appendingPathComponent("\(id.uuidString).emb")
            )
            entries.append(LibraryEntry(
                id: id, epubURL: temp.appendingPathComponent("\(id.uuidString).epub"),
                title: "Book \(number)", languages: ["en"], addedAt: Date()
            ))
        }
        let store = EmbeddingsSidecarStore(baseDirectory: temp)
        let sample = try EmbeddingsSidecarBinaryFormat.decode(Data(contentsOf: originals[0]))
        let backend = Backend(
            identifier: sample.backendIdentifier, dimension: sample.dimension
        )
        print("Footprint at the start: \(footprint) MB")

        _ = timed("Make digests") {
            LibraryEmbeddingIndex.build(libraryEntries: entries, backend: backend, store: store)
        }
        let library = timed("Open digests") {
            LibraryEmbeddingIndex.build(libraryEntries: entries, backend: backend, store: store)
        }
        print("Books \(library.stats.indexed), passages \(library.totalParagraphCount)")
        let keywords = timed("Title and heading index") {
            LibraryKeywordIndex(libraryEntries: entries, store: store)
        }
        _ = keywords.search(query: "history of england")

        var name = ""
        let question = sample.paragraphs[sample.paragraphs.count / 2].vector
        for run in 1...3 {
            _ = timed("Search \(run)") { library.search(queryVector: question, topK: 36) }
        }
        let graph = timed("Topics") {
            LibraryConceptGraph.build(libraryEntries: entries, store: store)
        }
        name = graph.conceptsByBreadth().max { $0.totalMentions < $1.totalMentions }?.canonical ?? ""
        print("Topics in several books: \(graph.concepts.count). Most mentioned: \(name)")
        _ = timed("Search with that name") {
            library.search(queryVector: question, topK: 36, names: [name])
        }
        _ = timed("Books of that topic") { graph.coverage(of: name) }
        _ = timed("Related topics") { graph.related(to: name) }

        // How many of the 36 closest passages does one byte per dimension find?
        // On a library without copies, whose passages all differ.
        let distinct = LibraryEmbeddingIndex.build(
            libraryEntries: Array(entries.prefix(originals.count)), backend: backend, store: store
        )
        var exact: [(key: String, vector: [Float])] = []
        for entry in entries.prefix(originals.count) {
            let kept = Set((store.digest(for: entry.epubURL, libraryID: entry.id)).map { digest in
                (0..<digest.passageCount).map { digest.position(of: $0) }
                    .map { "\($0.chapterIdx)#\($0.paragraphIdx)" }
            } ?? [])
            for item in store.read(for: entry.epubURL, libraryID: entry.id)?.paragraphs ?? []
            where kept.contains("\(item.chapterIdx)#\(item.paragraphIdx)") {
                exact.append((
                    "\(entry.epubURL.path)#\(item.chapterIdx)#\(item.paragraphIdx)", item.vector
                ))
            }
            if exact.count > 60_000 { break }
        }
        let known = Set(exact.map { $0.key.components(separatedBy: "#")[0] })
        var found = 0, first = 0
        let questions = 20
        for number in 0..<questions {
            let query = exact[(number * 7919) % exact.count].vector
            let best = exact.map { (key: $0.key, score: BookEmbeddingIndex.cosine($0.vector, query)) }
                .sorted { $0.score > $1.score }.prefix(36).map(\.key)
            let hits = distinct.search(
                queryVector: query, topK: 36,
                restrictTo: Set(known.map { URL(fileURLWithPath: $0) })
            ).map { "\($0.epubURL.path)#\($0.chapterIdx)#\($0.paragraphIdx)" }
            found += Set(best).intersection(hits).count
            first += Set(best.prefix(12)).isSubset(of: hits) ? 1 : 0
        }
        print("Same passages in the first 36: \(found) of \(questions * 36). "
            + "All of the closest 12 among them: \(first) of \(questions) questions")
    }
}
