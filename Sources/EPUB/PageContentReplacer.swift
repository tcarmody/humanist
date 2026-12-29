import Foundation

/// Splice operation that replaces the body of a single Humanist
/// page (between two `<span id="hu-page-N">` anchors) inside an
/// XHTML chapter.
///
/// `PageRefresher` builds on this for Re-OCR, which also has to look
/// after paragraphs, pictures and notes shared with other pages.
public enum PageContentReplacer {

    /// Replace the body of the page identified by `anchorId` in
    /// `chapterText` with `newXHTML`. The page body is everything
    /// between the end of the element with `anchorId` and the
    /// start of the next `<span … id="hu-page-N">` (or, for the last
    /// page in a chapter, the footnotes section or `</body>`). The anchor itself is left
    /// in place — only its content is replaced.
    ///
    /// Returns nil when the anchor isn't found in the chapter
    /// (caller should treat this as a soft failure: the chapter
    /// doesn't contain that page anchor, skip it).
    public static func replaceBody(
        of anchorId: String,
        in chapterText: String,
        with newXHTML: String
    ) -> String? {
        guard let range = bodyRange(of: anchorId, in: chapterText) else {
            return nil
        }
        let trimmed = newXHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        let spliced = "\n\(trimmed)\n"
        var result = chapterText
        result.replaceSubrange(range, with: spliced)
        return result
    }

    /// Extract the body of the page identified by `anchorId` from
    /// `chapterText`. Used by V-Refresh v2 to fingerprint each page
    /// before re-OCR — the comparison decides whether the page was
    /// edited since the last automated pass.
    ///
    /// Returns nil when the anchor isn't found.
    public static func body(
        of anchorId: String,
        in chapterText: String
    ) -> String? {
        guard let range = bodyRange(of: anchorId, in: chapterText) else {
            return nil
        }
        return String(chapterText[range])
    }

    /// What `body` returned before it left out the marker's closing tag
    /// and the footnotes. Snapshots in existing books were taken from it.
    static func earlierBody(
        of anchorId: String, in chapterText: String
    ) -> String? {
        guard let range = bodyRange(of: anchorId, in: chapterText, earlier: true)
        else { return nil }
        return String(chapterText[range])
    }

    /// Start of the element with `anchorId`.
    static func markerStart(
        of anchorId: String, in chapterText: String
    ) -> String.Index? {
        guard let id = ["id=\"\(anchorId)\"", "id='\(anchorId)'"].lazy
            .compactMap({ chapterText.range(of: $0) }).first else { return nil }
        return chapterText.range(
            of: "<", options: .backwards,
            range: chapterText.startIndex..<id.lowerBound
        )?.lowerBound
    }

    /// Start of the section that holds a chapter's footnotes.
    static func notesSection(in text: String) -> String.Index? {
        text.range(
            of: #"<section\b[^>]*(epub:type="(foot|end|rear)notes"|role="doc-endnotes")"#,
            options: [.regularExpression, .caseInsensitive]
        )?.lowerBound
    }

    /// Locate the page-body range in `chapterText`.
    static func bodyRange(
        of anchorId: String,
        in chapterText: String,
        earlier: Bool = false
    ) -> Range<String.Index>? {
        let needles = ["id=\"\(anchorId)\"", "id='\(anchorId)'"]
        var anchorOpenIdx: String.Index?
        for needle in needles {
            if let r = chapterText.range(of: needle) {
                anchorOpenIdx = r.lowerBound
                break
            }
        }
        guard let anchorOpenIdx else { return nil }

        guard let openTagClose = chapterText.range(
            of: ">", range: anchorOpenIdx..<chapterText.endIndex
        ) else { return nil }
        var bodyStart = openTagClose.upperBound
        // Step over the marker's own closing tag.
        if !earlier, let close = chapterText.range(
            of: #"^\s*</(span|a|div)>"#, options: .regularExpression,
            range: bodyStart..<chapterText.endIndex
        ), chapterText[..<openTagClose.lowerBound].last != "/" {
            bodyStart = close.upperBound
        }

        let bodyEnd: String.Index
        if let nextAnchor = nextHuPageAnchor(after: bodyStart, in: chapterText) {
            bodyEnd = nextAnchor
        } else if let bodyClose = chapterText.range(
            of: "</body>", options: [.caseInsensitive, .backwards]
        ) {
            bodyEnd = bodyClose.lowerBound
        } else {
            bodyEnd = chapterText.endIndex
        }
        if !earlier, let notes = notesSection(in: chapterText),
           notes >= bodyStart, notes < bodyEnd {
            return bodyStart..<notes
        }
        return bodyStart..<bodyEnd
    }

    /// Find the start index of the next `<span … id="hu-page-N">`
    /// element after `idx`. Returns nil when no further page
    /// anchor exists (typical for the final page in a chapter).
    private static func nextHuPageAnchor(
        after idx: String.Index, in text: String
    ) -> String.Index? {
        var search = idx
        while search < text.endIndex {
            guard let openTag = text.range(
                of: "<span", options: .caseInsensitive,
                range: search..<text.endIndex
            ) else { return nil }
            guard let closeTag = text.range(
                of: ">", range: openTag.upperBound..<text.endIndex
            ) else { return nil }
            let tagBody = text[openTag.upperBound..<closeTag.lowerBound]
            if tagBody.range(
                of: #"id=["']hu-page-\d+["']"#,
                options: .regularExpression
            ) != nil {
                return openTag.lowerBound
            }
            search = closeTag.upperBound
        }
        return nil
    }
}
