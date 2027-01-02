import AppKit
import EPUB
import LibraryIndexing

/// What a book's own file adds to a citation of it.
struct CitationDetails: Sendable {
    var reference: BookReference?
    /// Where the passage is, if the book gives page numbers.
    var place: CitationPlace?

    /// For chat citations, by their ids. `openBook` is the book that
    /// citations without one of their own belong to.
    @concurrent
    static func load(
        for citations: [BookChatCitation], openBook: URL?
    ) async -> [String: CitationDetails] {
        var out: [String: CitationDetails] = [:]
        let byBook = Dictionary(grouping: citations) { $0.bookEpubURL ?? openBook }
        for case let (url?, citations) in byBook where url.pathExtension.lowercased() != "pdf" {
            guard let book = try? CitableBook(epubURL: url) else { continue }
            for citation in citations {
                out[citation.id] = CitationDetails(
                    reference: book.reference,
                    place: citation.paragraphIndex.flatMap {
                        book.place(chapter: citation.chapterIndex, paragraph: $0)
                    }
                )
            }
        }
        return out
    }
}

/// A book's marks with what is needed to cite them.
struct MarkCitations: Sendable {
    /// The book, in Markdown.
    var book: String?
    /// "p. 201", by mark.
    var places: [UUID: String] = [:]

    @concurrent
    static func load(
        _ marks: [Annotation], in url: URL, title: String, author: String?, style: CitationStyle
    ) async -> MarkCitations {
        guard url.pathExtension.lowercased() != "pdf",
              let book = try? CitableBook(epubURL: url) else {
            return MarkCitations(
                book: style.cite(BookReference(title: title, author: author)).markdown
            )
        }
        let reference = (book.reference ?? BookReference(title: title))
            .corrected(title: title, author: author)
        var out = MarkCitations(book: style.cite(reference).markdown)
        guard !book.pages.isEmpty else { return out }
        for mark in marks where mark.kind != .bookmark {
            out.places[mark.id] = book.place(
                chapter: mark.chapterIdx, elementID: mark.paragraphAnchorId,
                offset: mark.selectionRange?.startOffset ?? 0
            )?.labeled
        }
        return out
    }
}

enum LibraryReferences {
    /// Each book as a bibliography lists it: from its file, with the title
    /// and author the library has.
    @concurrent
    static func load(_ entries: [LibraryEntry]) async -> [BookReference] {
        entries.map { entry in
            let known = entry.isPDF ? nil : CitableBook.reference(epubURL: entry.epubURL)
            return known?.corrected(title: entry.title, author: entry.author)
                ?? BookReference(title: entry.title, author: entry.author)
        }
    }

    /// For a book that is open. The library's title and author win over the
    /// file's, because the user can correct them there.
    @MainActor
    static func reference(
        for url: URL, from file: BookReference?, title: String, author: String?
    ) -> BookReference {
        let url = url.canonicalForFile
        let entry = OpenRouter.library?.entries.first { $0.epubURL.canonicalForFile == url }
        guard let file else {
            return BookReference(title: entry?.title ?? title, author: entry?.author ?? author)
        }
        return file.corrected(title: entry?.title ?? "", author: entry?.author)
    }
}

/// Puts citations on the clipboard with their italics, for apps that take
/// them, and as plain text.
@MainActor
enum CitationClipboard {
    static func copy(_ citations: [CitationText]) {
        write(
            plain: citations.map(\.plain).joined(separator: "\n"),
            html: citations.map { "<p>\($0.html)</p>" }.joined()
        )
    }

    static func copy(quotation: String, from citation: CitationText) {
        let quoted = "\u{201C}\(quotation)\u{201D}"
        let html = CitationText.escaped(quoted).replacingOccurrences(of: "\n", with: "<br>")
        write(
            plain: "\(quoted)\n\(citation.plain)",
            html: "<p>\(html)</p><p>\(citation.html)</p>"
        )
    }

    /// Several quotations, each followed by its source.
    static func copy(_ quotations: [(text: String, citation: CitationText)]) {
        write(
            plain: quotations.map { "\u{201C}\($0.text)\u{201D}\n\($0.citation.plain)" }
                .joined(separator: "\n\n"),
            html: quotations.map {
                let text = CitationText.escaped("\u{201C}\($0.text)\u{201D}").replacingOccurrences(of: "\n", with: "<br>")
                return "<p>\(text)</p><p>\($0.citation.html)</p>"
            }.joined()
        )
    }

    private static func write(plain: String, html: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(plain, forType: .string)
        pasteboard.setString("<meta charset=\"utf-8\">" + html, forType: .html)
    }

    // MARK: - Chat

    /// Copies Markdown made from chat citations, once the books cited have
    /// been looked at.
    private static func copyMarkdown(
        citing citations: [BookChatCitation], openBook: URL?,
        _ markdown: @escaping @MainActor ([String: CitationDetails]) -> String
    ) {
        Task {
            let text = markdown(await CitationDetails.load(for: citations, openBook: openBook))
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    static func copy(
        _ citation: BookChatCitation, library: LibraryStore?, openBook: URL? = nil
    ) {
        copyMarkdown(citing: [citation], openBook: openBook) { details in
            ChatCitationFormatter.format(
                citation: citation,
                entry: ChatCitationFormatter.entry(for: citation, in: library, openBook: openBook),
                details: details[citation.id], style: .current
            )
        }
    }

    static func copyBibliography(
        _ citations: [BookChatCitation], library: LibraryStore?, openBook: URL? = nil
    ) {
        copyMarkdown(citing: citations, openBook: openBook) { details in
            ChatCitationFormatter.bibliography(
                citations: citations, library: library, openBook: openBook,
                details: details, style: .current
            )
        }
    }

    static func copyTranscript(
        _ messages: [BookChatMessage], library: LibraryStore?, title: String,
        openBook: URL? = nil
    ) {
        copyMarkdown(citing: messages.flatMap(\.citations), openBook: openBook) { details in
            ChatCitationFormatter.transcript(
                messages: messages, library: library, openBook: openBook,
                details: details, style: .current, title: title
            )
        }
    }
}
