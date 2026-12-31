import AI
import EPUB
import Foundation
import LibraryIndexing

/// Finds where the user's other books discuss what a selected passage
/// discusses. Runs on the vectors that library chat uses, without a chat
/// model, so with an on-device embedding model it is free and private.
enum RelatedPassages {

    static let count = 20
    /// More would let one long book on the subject fill the list.
    static let perBook = 2
    /// Embedding models read only the start of a long text.
    static let longestQuery = 2_000

    /// The passages closest in meaning to `text`, best first, from every
    /// book but the one at `url` and other copies of it.
    static func find(
        _ text: String, vector: [Float], from url: URL, title: String, author: String?,
        in library: LibraryEmbeddingIndex
    ) -> [LibraryEmbeddingIndex.Hit] {
        let copies = library.sources.filter {
            isCopy($0, ofTitle: title, author: author)
        }.map(\.epubURL)
        let hits = library.search(
            queryVector: vector,
            topK: count * LibraryEmbeddingIndex.spareHits,
            excluding: Set(copies + [url])
        )
        let selected = PassagePrint(text)
        // An empty question: the selection isn't one that asks for sources.
        let chosen = LibraryEmbeddingIndex.selection(of: hits, for: "", count: hits.count)
        var taken: [URL: Int] = [:]
        var found: [LibraryEmbeddingIndex.Hit] = []
        for hit in chosen where found.count < count {
            guard let passage = hit.text, passage.count >= LibraryEmbeddingIndex.scrapLength,
                  !PassageKind.isListOfSources(passage),
                  // The same words, in an anthology or a copy under another title.
                  !PassagePrint(passage).repeats(selected),
                  taken[hit.epubURL, default: 0] < perBook
            else { continue }
            taken[hit.epubURL, default: 0] += 1
            found.append(hit)
        }
        return found
    }

    private static func isCopy(
        _ source: LibraryEmbeddingIndex.Source, ofTitle title: String, author: String?
    ) -> Bool {
        let wanted = DuplicateDetector.normalizeTitle(title)
        return !wanted.isEmpty
            && DuplicateDetector.normalizeTitle(source.bookTitle) == wanted
            && DuplicateDetector.normalizeAuthor(source.bookAuthor ?? "")
                == DuplicateDetector.normalizeAuthor(author ?? "")
    }
}

/// The library's passages, opened once for all reader windows.
@MainActor
final class SharedLibraryIndex {
    static let shared = SharedLibraryIndex()

    private struct Key: Equatable {
        let backend: String, dimension: Int
        /// Books indexed, added or removed since make the index out of date.
        let changes: Int, books: [LibraryEntry.ID]
    }

    private var key: Key?
    private var opening: Task<LibraryEmbeddingIndex, Never>?

    func index(
        for entries: [LibraryEntry], backend: any EmbeddingBackend
    ) async -> LibraryEmbeddingIndex {
        let wanted = Key(
            backend: backend.identifier, dimension: backend.dimension,
            changes: VectorIndexCoordinator.shared.changes, books: entries.map(\.id)
        )
        if let opening, key == wanted { return await opening.value }
        let task = Task.detached(priority: .userInitiated) {
            LibraryEmbeddingIndex.build(libraryEntries: entries, backend: backend)
        }
        key = wanted
        opening = task
        return await task.value
    }
}

/// One reader window's list of related passages.
@MainActor
final class RelatedPassagesModel: ObservableObject {
    enum State: Equatable {
        /// Nothing looked up yet.
        case idle
        case searching
        case found([Passage])
        case failed(String)
    }

    struct Passage: Identifiable, Equatable {
        let id: Int
        let url: URL
        let title: String
        let author: String?
        let chapterIdx: Int
        let paragraphIdx: Int
        let text: String
    }

    @Published private(set) var state: State = .idle
    /// The passage the list belongs to.
    @Published private(set) var selection = ""
    private var search: Task<Void, Never>?

    func find(_ text: String, from url: URL, title: String) {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        search?.cancel()
        selection = text
        guard let library = OpenRouter.library else {
            state = .failed("Your library isn\u{2019}t open yet. Try again in a moment.")
            return
        }
        state = .searching
        let entries = library.entries
        let path = url.canonicalForFile
        let entry = entries.first { $0.epubURL.canonicalForFile == path }
        search = Task { [weak self] in
            let state = await Self.search(
                text, from: url, title: entry?.title ?? title, author: entry?.author,
                in: entries
            )
            guard !Task.isCancelled else { return }
            self?.state = state
        }
    }

    private static func search(
        _ text: String, from url: URL, title: String, author: String?, in entries: [LibraryEntry]
    ) async -> State {
        let resolution = await BackendResolver.resolveForChat()
        guard let backend = resolution.backend else {
            return .failed("Your Mac has no embedding model to compare passages with.")
        }
        let index = await SharedLibraryIndex.shared.index(for: entries, backend: backend)
        guard index.totalParagraphCount > 0 else {
            // The usual cause: the model that indexed the books isn't running.
            return .failed(resolution.fallbackNote ?? """
                No books are indexed yet. Choose Build Missing Indexes in the \
                Library window\u{2019}s toolbar first.
                """)
        }
        do {
            let query = String(text.prefix(RelatedPassages.longestQuery))
            guard let vector = try await backend.embedQuery([query]).first else {
                return .failed("The embedding model gave no answer. Try again.")
            }
            let hits = await Task.detached(priority: .userInitiated) {
                RelatedPassages.find(
                    text, vector: vector, from: url, title: title, author: author, in: index
                )
            }.value
            return .found(hits.enumerated().map { number, hit in
                Passage(
                    id: number, url: hit.epubURL, title: hit.bookTitle, author: hit.bookAuthor,
                    chapterIdx: hit.chapterIdx, paragraphIdx: hit.paragraphIdx,
                    text: hit.text ?? ""
                )
            })
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
