import EPUB
import Foundation

/// An EPUB read for citing it: what it is, and which page a passage is on.
public struct CitableBook: Sendable {
    public let reference: BookReference?
    public let pages: PrintedPages
    let chapters: [String?]

    /// Opens the EPUB, so call it off the main thread.
    public init(epubURL: URL) throws {
        let text = try EPUBTextReader.contents(epubURL: epubURL)
        reference = BookReference(opf: text.packageFile)
        chapters = text.chapters.map(\.xhtml)
        var lists: [String: String] = [:]
        for file in text.navigation {
            lists.merge(PrintedPages.list(in: file.text, path: file.path)) { first, _ in first }
        }
        pages = PrintedPages(chapters: text.chapters, lists: lists)
    }

    /// Reads only what a bibliography needs. Nil for a file that can't be
    /// read, or that iCloud keeps elsewhere: fetching it could take long.
    public static func reference(epubURL: URL) -> BookReference? {
        let status = try? epubURL.resourceValues(
            forKeys: [.ubiquitousItemDownloadingStatusKey]
        ).ubiquitousItemDownloadingStatus
        if let status, status == .notDownloaded { return nil }
        return (try? EPUBTextReader.packageFile(epubURL: epubURL)).flatMap(BookReference.init(opf:))
    }

    /// The page of a paragraph, as `ParagraphExtractor` counts them.
    public func place(chapter: Int, paragraph: Int) -> CitationPlace? {
        guard let xhtml = xhtml(chapter),
              let location = ParagraphExtractor.location(in: xhtml, paragraphIdx: paragraph)
        else { return nil }
        return pages.page(chapter: chapter, at: location).map { CitationPlace($0, to: nil) }
    }

    /// The page or pages of a selection, by the visible characters before
    /// its start and before its end.
    public func place(chapter: Int, from start: Int, to end: Int) -> CitationPlace? {
        guard let xhtml = xhtml(chapter), let first = pages.page(
            chapter: chapter, at: PrintedPages.location(after: start, in: xhtml)
        ) else { return nil }
        let last = pages.page(
            chapter: chapter,
            at: PrintedPages.location(after: max(start, end - 1), in: xhtml)
        )
        return CitationPlace(first, to: last)
    }

    /// The page of text that begins `offset` characters into the element
    /// with this id, or into the chapter.
    public func place(chapter: Int, elementID: String?, offset: Int) -> CitationPlace? {
        guard let xhtml = xhtml(chapter) else { return nil }
        var start: Int?
        if let elementID {
            let id = NSRegularExpression.escapedPattern(for: elementID)
            let element = (xhtml as NSString).range(
                of: "<[^<>]*\\sid\\s*=\\s*[\"']\(id)[\"'][^<>]*>", options: .regularExpression
            )
            guard element.location != NSNotFound else { return nil }
            start = element.location
        }
        let location = PrintedPages.location(
            after: offset, in: xhtml, from: start, countingSpace: true
        )
        return pages.page(chapter: chapter, at: location).map { CitationPlace($0, to: nil) }
    }

    /// The paragraph where a page begins, for the pages of a citation:
    /// "201", "201–203" or "PDF p. 35".
    public func passage(onPage text: String) -> (chapter: Int, paragraph: Int)? {
        let isOfScan = text.hasPrefix("PDF")
        let label = text.replacing(#/^PDF pp?\. /#, with: "").prefix { !"\u{2013}-,; ".contains($0) }
        guard !label.isEmpty, let place = pages.place(of: String(label), isOfScan: isOfScan),
              let xhtml = xhtml(place.chapter) else { return nil }
        return (place.chapter, ParagraphExtractor.paragraph(in: xhtml, at: place.location))
    }

    /// The text of each chapter's paragraphs, as `ParagraphExtractor` counts
    /// them, with its words as they are printed.
    public func paragraphs() -> [[String]] {
        chapters.map { $0.map { ParagraphExtractor.searchablePassages(in: $0).map(\.text) } ?? [] }
    }

    /// The page on which one paragraph begins and the one on which another,
    /// perhaps the same, ends. Nil if the book doesn't say.
    public func pages(
        from start: (chapter: Int, paragraph: Int), to end: (chapter: Int, paragraph: Int)
    ) -> (first: PrintedPages.Page, last: PrintedPages.Page)? {
        guard let first = xhtml(start.chapter).flatMap({
            ParagraphExtractor.location(in: $0, paragraphIdx: start.paragraph)
        }), let last = xhtml(end.chapter).flatMap({
            ParagraphExtractor.end(in: $0, paragraphIdx: end.paragraph)
        }), let from = pages.page(chapter: start.chapter, at: first),
            let to = pages.page(chapter: end.chapter, at: last) else { return nil }
        return (from, to)
    }

    /// The same as it stands in a citation.
    public func place(
        from start: (chapter: Int, paragraph: Int), to end: (chapter: Int, paragraph: Int)
    ) -> CitationPlace? {
        pages(from: start, to: end).map { CitationPlace($0.first, to: $0.last) }
    }

    private func xhtml(_ chapter: Int) -> String? {
        chapters.indices.contains(chapter) ? chapters[chapter] : nil
    }
}
