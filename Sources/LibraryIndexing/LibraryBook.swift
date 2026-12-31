import EPUB
import Foundation

/// What searching needs to know about a book in the library.
public struct LibraryBook: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let epubURL: URL
    public let title: String
    public let author: String?

    public init(id: UUID, epubURL: URL, title: String, author: String?) {
        self.id = id
        self.epubURL = epubURL
        self.title = title
        self.author = author
    }

    public var isPDF: Bool { epubURL.pathExtension.lowercased() == "pdf" }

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

    /// The books listed in a `library.json`.
    public static func all(inCatalog url: URL) throws -> [LibraryBook] {
        try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url)).entries.map {
            LibraryBook(
                id: $0.id, epubURL: location(of: $0, catalog: url),
                title: $0.title, author: $0.author
            )
        }
    }

    /// The stored path may be another Mac's. A shared catalog sits in
    /// `<output folder>/.humanist/`, which `relativePath` hangs off.
    private static func location(of entry: Catalog.Entry, catalog: URL) -> URL {
        guard !FileManager.default.fileExists(atPath: entry.epubURL.path),
              let relativePath = entry.relativePath else { return entry.epubURL }
        return catalog
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(relativePath)
    }
}

/// A link that opens a book in Humanist at a passage:
/// `humanist://book/<id>?chapter=3&paragraph=12`, counted from 0.
public struct BookLink: Equatable, Sendable {
    public static let scheme = "humanist"

    public let bookID: UUID
    public let chapterIdx: Int
    public let paragraphIdx: Int

    public init(bookID: UUID, chapterIdx: Int = 0, paragraphIdx: Int = 0) {
        self.bookID = bookID
        self.chapterIdx = chapterIdx
        self.paragraphIdx = paragraphIdx
    }

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.host() == "book",
              let id = UUID(uuidString: url.lastPathComponent) else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func number(_ name: String) -> Int {
            max(items.first { $0.name == name }?.value.flatMap(Int.init) ?? 0, 0)
        }
        self.init(
            bookID: id, chapterIdx: number("chapter"), paragraphIdx: number("paragraph")
        )
    }

    public var url: String {
        "\(Self.scheme)://book/\(bookID.uuidString)"
            + "?chapter=\(chapterIdx)&paragraph=\(paragraphIdx)"
    }
}
