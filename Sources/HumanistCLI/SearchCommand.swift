import Foundation
import ArgumentParser
import EPUB
import LibraryIndexing

/// `humanist-cli search "exact words"` — full-text search across the
/// library. Brings the index up to date first, reading only books that
/// changed since the last run.
struct SearchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "search",
        abstract: "Find words or an exact phrase inside every book in the library.",
        discussion: """
        Every word must appear in a passage. Put quotation marks around an \
        exact phrase. Capitals and accents are ignored.
        """
    )

    @Argument(help: "Words to find. Omit to only update the index.")
    var words: [String] = []

    @Option(name: .long, help: "Path to library.json. Defaults to the app's catalog.")
    var catalog: String?

    @Option(name: .long, help: "Path to the search index. Defaults to the app's. Required with --catalog.")
    var index: String?

    @Option(name: .long, help: "Books to list.")
    var books: Int = 10

    @Option(name: .long, help: "Passages to show per book.")
    var passages: Int = 3

    @Flag(name: .long, help: "Search the index as it is, without updating it.")
    var noUpdate = false

    private struct Catalog: Decodable {
        struct Entry: Decodable {
            let id: UUID
            let epubURL: URL
            let relativePath: String?
            let title: String
            let author: String?
        }
        let entries: [Entry]
    }

    func validate() throws {
        // Updating drops books the catalog doesn't list, so another
        // catalog would empty the app's own index.
        if catalog != nil, index == nil {
            throw ValidationError("--catalog needs --index, a separate index for that library.")
        }
    }

    func run() async throws {
        guard let catalogURL = catalog.map({ URL(fileURLWithPath: $0) })
                ?? CLILibraryLocation.defaultCatalogURL() else {
            throw ValidationError(
                "No library found. Pass --catalog to point at your library.json."
            )
        }
        let entries = try JSONDecoder().decode(
            Catalog.self, from: Data(contentsOf: catalogURL)
        ).entries
        let indexURL = index.map { URL(fileURLWithPath: $0) } ?? FullTextIndex.defaultURL
        let fullText = try FullTextIndex(url: indexURL)

        if !noUpdate {
            try await update(
                fullText, entries: entries, catalogURL: catalogURL, indexURL: indexURL
            )
        }

        // The shell strips the outer quotes, so an argument with a
        // space in it was a quoted phrase.
        let input = words
            .map { $0.contains(" ") && !$0.contains("\"") ? "\"\($0)\"" : $0 }
            .joined(separator: " ")
            // The words are complete; don't match the last as a prefix.
            + " "
        guard let query = FullTextQuery(input) else {
            if words.isEmpty { return }
            throw ValidationError("Nothing to search for.")
        }
        let started = Date()
        let matches = try await fullText.books(matching: query)
        let elapsed = Date().timeIntervalSince(started) * 1000
        let total = matches.reduce(0) { $0 + $1.count }
        print("\(total) passages in \(matches.count) books (\(String(format: "%.1f", elapsed)) ms)")

        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for match in matches.prefix(books) {
            guard let entry = byID[match.libraryID] else { continue }
            let author = entry.author.map { " — \($0)" } ?? ""
            print("\n\(entry.title)\(author) (\(match.count))")
            for passage in try await fullText.passages(
                matching: query, in: match.libraryID, limit: passages
            ) {
                print("  ch. \(passage.chapterIdx + 1): \(excerpt(passage.text, query: query))")
            }
        }
    }

    private func update(
        _ fullText: FullTextIndex, entries: [Catalog.Entry],
        catalogURL: URL, indexURL: URL
    ) async throws {
        let started = Date()
        var indexed = 0, passages = 0, unchanged = 0, absent = 0
        var failures: [String] = []
        for (position, entry) in entries.enumerated() {
            do {
                let url = resolve(entry, catalogURL: catalogURL)
                switch try await fullText.update(entry.id, epubURL: url) {
                case .unchanged: unchanged += 1
                case .notOnThisMac: absent += 1
                case .indexed(let count):
                    indexed += 1
                    passages += count
                    if indexed % 50 == 0 {
                        print("Indexed \(indexed) books (\(position + 1) of \(entries.count) checked)")
                    }
                }
            } catch {
                failures.append("\(entry.title): \(error.localizedDescription)")
            }
        }
        try await fullText.removeBooks(notIn: Set(entries.map(\.id)))

        let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
        // The write-ahead log holds recent changes until it's folded in.
        let bytes = ["", "-wal"].reduce(Int64(0)) { sum, suffix in
            let attributes = try? FileManager.default
                .attributesOfItem(atPath: indexURL.path + suffix)
            return sum + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
        }
        print("""
            Index: \(indexed) books indexed (\(passages) passages) in \(seconds) s, \
            \(unchanged) unchanged, \(absent) not on this Mac, \(failures.count) failed; \
            \(bytes / 1_000_000) MB
            """)
        for failure in failures.prefix(10) { print("  failed: \(failure)") }
    }

    /// The stored path may be another Mac's. A shared catalog sits in
    /// `<output folder>/.humanist/`, which `relativePath` hangs off.
    private func resolve(_ entry: Catalog.Entry, catalogURL: URL) -> URL {
        guard !FileManager.default.fileExists(atPath: entry.epubURL.path),
              let relativePath = entry.relativePath else { return entry.epubURL }
        return catalogURL
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(relativePath)
    }

    /// A line of context around the first match, matches in [brackets].
    private func excerpt(_ text: String, query: FullTextQuery) -> String {
        guard let first = query.matchRanges(in: text).first else {
            return String(text.prefix(120))
        }
        let start = text.index(
            first.lowerBound, offsetBy: -60, limitedBy: text.startIndex
        ) ?? text.startIndex
        let end = text.index(
            first.upperBound, offsetBy: 60, limitedBy: text.endIndex
        ) ?? text.endIndex
        let before = text[start..<first.lowerBound]
        let after = text[first.upperBound..<end]
        let lead = start > text.startIndex ? "…" : ""
        let trail = end < text.endIndex ? "…" : ""
        return "\(lead)\(before)[\(text[first])]\(after)\(trail)"
    }
}
