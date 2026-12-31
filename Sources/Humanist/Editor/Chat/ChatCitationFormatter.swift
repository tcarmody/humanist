import Foundation
import LibraryIndexing

/// Turn chat citations into reference strings the user can drop into
/// research notes.
///
/// Titles and authors come from the library's catalog. The publisher, year
/// and page numbers are in the EPUB itself; callers read them first with
/// `CitationDetails.load`, and a citation without them is shorter.
struct ChatCitationFormatter {
    /// One citation in Markdown. `entry` is the cited book in the library,
    /// if it is there.
    static func format(
        citation: BookChatCitation,
        entry: LibraryEntry?,
        details: CitationDetails? = nil,
        style: CitationStyle = .chicago
    ) -> String {
        let title = entry?.title ?? citation.bookTitle
        let known = details?.reference
        let book = known?.corrected(title: title ?? "", author: entry?.author)
            ?? BookReference(title: title ?? "Untitled book", author: entry?.author)
        return style.cite(book, at: details?.place ?? place(of: citation)).markdown
    }

    /// Where the passage is in a book without page numbers.
    private static func place(of citation: BookChatCitation) -> CitationPlace {
        if citation.bookEpubURL?.pathExtension.lowercased() == "pdf" {
            // A PDF's "chapter" is its page.
            return .other("p. \(citation.chapterIndex + 1)")
        }
        // Library citations carry the book's title in place of a chapter's.
        let hasChapterTitle = !citation.title.isEmpty && citation.title != citation.bookTitle
        var place = hasChapterTitle
            ? "\u{201C}\(citation.title)\u{201D}" : "ch. \(citation.chapterIndex + 1)"
        if let paragraph = citation.paragraphIndex { place += ", ¶ \(paragraph + 1)" }
        return .other(place)
    }

    /// The cited book in the library. `openBook` is the book that citations
    /// without one of their own belong to.
    @MainActor
    static func entry(
        for citation: BookChatCitation, in library: LibraryStore?, openBook: URL?
    ) -> LibraryEntry? {
        guard let url = (citation.bookEpubURL ?? openBook)?.canonicalForFile else { return nil }
        return library?.entries.first { $0.epubURL.canonicalForFile == url }
    }

    /// Markdown bulleted bibliography for the citations in one
    /// chat message. Numbered list; duplicates collapsed via the
    /// citation's id so re-citing the same passage doesn't
    /// repeat in the bibliography. `@MainActor` because the
    /// LibraryStore lookup hits @Published catalog state.
    @MainActor
    static func bibliography(
        citations: [BookChatCitation],
        library: LibraryStore?,
        openBook: URL? = nil,
        details: [String: CitationDetails] = [:],
        style: CitationStyle = .chicago
    ) -> String {
        let unique = uniqued(citations)
        guard !unique.isEmpty else { return "" }
        let lines = unique.enumerated().map { idx, citation in
            let entry = Self.entry(for: citation, in: library, openBook: openBook)
            return "\(idx + 1). \(format(citation: citation, entry: entry, details: details[citation.id], style: style))"
        }
        return lines.joined(separator: "\n")
    }

    /// Full transcript as Markdown — alternating user / assistant
    /// turns, citation chips inline as footnote markers, a single
    /// "Sources" section at the end with the deduplicated
    /// bibliography. Drops into Obsidian / a writing tool as a
    /// ready-to-edit research note.
    @MainActor
    static func transcript(
        messages: [BookChatMessage],
        library: LibraryStore?,
        openBook: URL? = nil,
        details: [String: CitationDetails] = [:],
        style: CitationStyle = .chicago,
        title: String = "Library chat transcript"
    ) -> String {
        var output: [String] = []
        output.append("# \(title)")
        output.append("")
        let dateFormatter: DateFormatter = {
            let f = DateFormatter()
            f.dateStyle = .medium
            f.timeStyle = .short
            return f
        }()
        output.append("*Exported \(dateFormatter.string(from: Date()))*")
        output.append("")

        // Build a stable footnote-id map across all assistant
        // messages: the first time a citation appears it gets
        // index N; subsequent references reuse N. Reader-friendly
        // when the same passage is cited multiple times.
        var citationOrder: [String: Int] = [:]
        var orderedCitations: [BookChatCitation] = []
        for message in messages where message.role == .assistant {
            for citation in message.citations {
                if citationOrder[citation.id] == nil {
                    citationOrder[citation.id] = orderedCitations.count + 1
                    orderedCitations.append(citation)
                }
            }
        }

        for message in messages {
            switch message.role {
            case .user:
                output.append("## You")
                output.append("")
                output.append(message.text)
            case .assistant:
                output.append("## Assistant")
                output.append("")
                // Append footnote markers at the end of the
                // message rather than re-inserting into the text
                // (which would require parsing the inline
                // `[book:N chapter:M]` markers — out of scope for
                // v1). Compact: `Sources: ¹ ² ⁵.`
                output.append(message.text)
                if !message.citations.isEmpty {
                    let markers = message.citations
                        .compactMap { citationOrder[$0.id] }
                        .map { "[^\($0)]" }
                        .joined(separator: " ")
                    if !markers.isEmpty {
                        output.append("")
                        output.append("Sources: \(markers)")
                    }
                }
            }
            output.append("")
            output.append("---")
            output.append("")
        }

        // Strip the trailing `---\n` if the last message produced
        // one — Markdown looks cleaner without a divider before
        // the Sources heading.
        if output.last == "" { output.removeLast() }
        if output.last == "---" { output.removeLast() }
        if output.last == "" { output.removeLast() }

        if !orderedCitations.isEmpty {
            output.append("")
            output.append("## Sources")
            output.append("")
            for (idx, citation) in orderedCitations.enumerated() {
                let entry = Self.entry(for: citation, in: library, openBook: openBook)
                let line = format(
                    citation: citation, entry: entry,
                    details: details[citation.id], style: style
                )
                output.append("[^\(idx + 1)]: \(line)")
            }
        }

        return output.joined(separator: "\n")
    }

    // MARK: - dedup

    private static func uniqued(
        _ citations: [BookChatCitation]
    ) -> [BookChatCitation] {
        var seen = Set<String>()
        var out: [BookChatCitation] = []
        for c in citations where seen.insert(c.id).inserted {
            out.append(c)
        }
        return out
    }
}
