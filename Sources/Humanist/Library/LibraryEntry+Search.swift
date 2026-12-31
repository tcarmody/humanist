import Foundation
import AI
import LibraryIndexing

extension LibraryEntry {
    var searchable: LibraryBook {
        LibraryBook(id: id, epubURL: epubURL, title: title, author: author)
    }
}

extension LibraryEmbeddingIndex {
    static func build(
        libraryEntries: [LibraryEntry],
        backend: any EmbeddingBackend,
        store: EmbeddingsSidecarStore = EmbeddingsSidecarStore(),
        makesMissing: Bool = true
    ) -> LibraryEmbeddingIndex {
        build(
            books: libraryEntries.map(\.searchable), backend: backend,
            store: store, makesMissing: makesMissing
        )
    }
}

extension LibraryKeywordIndex {
    init(
        libraryEntries: [LibraryEntry],
        store: EmbeddingsSidecarStore = EmbeddingsSidecarStore()
    ) {
        self.init(books: libraryEntries.map(\.searchable), store: store)
    }
}
