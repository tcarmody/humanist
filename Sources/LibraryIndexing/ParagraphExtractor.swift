import Foundation
import CryptoKit
import EPUB

/// Pulls paragraph-level chunks out of an EPUB's spine. Each chunk is
/// the visible text inside one `<p>`, `<h1>`–`<h6>`, `<blockquote>`,
/// `<li>` or `<pre class="hu-code">` element, with inner tags stripped and a small named-
/// entity decode applied (same posture as `BookChatViewModel.stripTags`).
///
/// A chapter whose text is mostly outside those elements, such as one that
/// sets its paragraphs in `<div>`s, is read by `LooseText` instead.
///
/// Whitespace-only or single-character chunks are dropped — they don't
/// carry retrieval signal and they'd inflate the index. Long chunks
/// (>3000 chars) are kept whole; sentence-level chunking is a future
/// optimization that mostly helps on textbook-style content.
///
/// Lives in `LibraryIndexing` (split out of `BookEmbeddingIndex`) so
/// both the Humanist app and `humanist-cli` can drive the same
/// paragraph-extraction pass without the latter pulling in the rest
/// of the chat view-model surface.
public enum ParagraphExtractor {
    public struct Item: Sendable {
        public let chapterIdx: Int
        public let paragraphIdx: Int
        public let text: String
        public let textHash: String

        public init(
            chapterIdx: Int,
            paragraphIdx: Int,
            text: String,
            textHash: String
        ) {
            self.chapterIdx = chapterIdx
            self.paragraphIdx = paragraphIdx
            self.text = text
            self.textHash = textHash
        }
    }

    /// Walk the book's spine and emit one Item per paragraph-level
    /// element in source order. `chapterIdx` is the spine position;
    /// `paragraphIdx` increments per item within the chapter.
    public static func extract(from book: EPUBBook) -> [Item] {
        var out: [Item] = []
        for (chapterIdx, resourceID) in book.spine.enumerated() {
            guard let resource = book.resourcesByID[resourceID],
                  let xhtml = resource.text else { continue }
            let chunks = paragraphs(in: xhtml)
            for (paragraphIdx, text) in chunks.enumerated() {
                out.append(Item(
                    chapterIdx: chapterIdx,
                    paragraphIdx: paragraphIdx,
                    text: text,
                    textHash: hash(text)
                ))
            }
        }
        return out
    }

    /// Plain-text paragraphs from one chapter's XHTML, in source
    /// order. Visible for unit tests.
    public static func paragraphs(in xhtml: String) -> [String] {
        read(xhtml).chunks.map(\.text)
    }

    /// Element id to scroll to for the chunk at `paragraphIdx`.
    ///
    /// `paragraphIdx` counts every chunk extracted here (headings and
    /// list items too), while the `hu-p-N-M` ids in the XHTML count
    /// only `<p>` elements, so the id has to be looked up rather than
    /// built from the number. A chunk without an id, such as most
    /// headings, resolves to the closest block that has one. Nil when
    /// the chapter has no such chunk or no ids.
    public static func anchorID(
        in xhtml: String, paragraphIdx: Int
    ) -> String? {
        let (chunks, isLoose) = read(xhtml)
        guard chunks.indices.contains(paragraphIdx) else { return nil }
        return nearestID(
            to: chunks[paragraphIdx].range,
            in: ids(in: xhtml, loose: isLoose)
        )
    }

    /// Where in the source the words of the chunk at `paragraphIdx` begin,
    /// after any tags, one of which can mark a new page.
    static func location(in xhtml: String, paragraphIdx: Int) -> Int? {
        let chunks = read(xhtml).chunks
        guard chunks.indices.contains(paragraphIdx) else { return nil }
        let range = chunks[paragraphIdx].range
        let tags = (xhtml as NSString).range(
            of: "(?:\\s|<[^>]*>)+", options: [.regularExpression, .anchored], range: range
        )
        return tags.location == NSNotFound ? range.location : NSMaxRange(tags)
    }

    /// The last character of that chunk.
    static func end(in xhtml: String, paragraphIdx: Int) -> Int? {
        let chunks = read(xhtml).chunks
        guard chunks.indices.contains(paragraphIdx) else { return nil }
        return max(chunks[paragraphIdx].range.location, NSMaxRange(chunks[paragraphIdx].range) - 1)
    }

    /// The paragraph that `location` is in, or the one before it.
    static func paragraph(in xhtml: String, at location: Int) -> Int {
        read(xhtml).chunks.lastIndex { $0.range.location <= location } ?? 0
    }

    /// The same chunks as `paragraphs(in:)`, one for one, with text
    /// suited to exact matching and the id to scroll to.
    ///
    /// Inline tags vanish instead of becoming spaces, so a drop cap
    /// (`<span>T</span>he`) stays one word. The embedding path keeps
    /// its spacing because changing it would re-embed every book.
    static func searchablePassages(
        in xhtml: String
    ) -> [(text: String, anchorID: String?)] {
        let (chunks, isLoose) = read(xhtml)
        let ids = Self.ids(in: xhtml, loose: isLoose)
        let nsText = xhtml as NSString
        return chunks.map { chunk in
            (searchableText(nsText.substring(with: chunk.range)),
             nearestID(to: chunk.range, in: ids))
        }
    }

    /// The source of each of those chunks, with its own element.
    static func sources(in xhtml: String) -> [String] {
        let nsText = xhtml as NSString
        return read(xhtml).chunks.map { nsText.substring(with: $0.range) }
    }

    private static func searchableText(_ element: String) -> String {
        var s = element.replacingOccurrences(
            // Line breaks and nested blocks separate words, and so do
            // note markers (`word<sup>1</sup>`).
            of: "</?(?:br|p|div|li|ul|ol|h[1-6]|blockquote|t[rdh]|table|sup)\\b[^>]*>",
            with: " ", options: [.regularExpression, .caseInsensitive]
        )
        s = s.replacingOccurrences(
            of: "<[^>]+>", with: "", options: .regularExpression
        )
        s = HTMLEntities.decode(s)
        s = s.replacingOccurrences(
            of: "\\s+", with: " ", options: .regularExpression
        )
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ids on block elements, in source order. Loose text has them on
    /// anything, so there every element counts but the page itself.
    private static func ids(
        in xhtml: String, loose: Bool
    ) -> [(location: Int, id: String)] {
        let elements = loose
            ? "(?!html\\b|head\\b|body\\b|meta\\b|link\\b|style\\b)[a-z][a-z0-9:]*"
            : "(?:p|h[1-6]|blockquote|li|pre)"
        let pattern = "<" + elements + "\\b[^>]*?\\sid\\s*=\\s*"
            + "(?:\"([^\"]+)\"|'([^']+)')"
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive]
        ) else { return [] }
        let nsText = xhtml as NSString
        return regex.matches(
            in: xhtml, range: NSRange(location: 0, length: nsText.length)
        ).map { match in
            let quoted = match.range(at: 1)
            let id = quoted.location == NSNotFound ? match.range(at: 2) : quoted
            return (match.range.location, nsText.substring(with: id))
        }
    }

    /// The id on or inside `target`, else the closest one either side.
    private static func nearestID(
        to target: NSRange, in ids: [(location: Int, id: String)]
    ) -> String? {
        // Binary search for the first id at or after the target.
        var low = 0
        var high = ids.count
        while low < high {
            let middle = (low + high) / 2
            if ids[middle].location < target.location {
                low = middle + 1
            } else {
                high = middle
            }
        }
        let after = low < ids.count ? ids[low] : nil
        let before = low > 0 ? ids[low - 1] : nil
        guard let after else { return before?.id }
        guard let before, !NSLocationInRange(after.location, target) else {
            return after.id
        }
        return target.location - before.location < after.location - target.location
            ? before.id : after.id
    }

    /// Whether the chapter's text is mostly outside the elements that
    /// normally hold paragraphs. Every other chapter keeps its numbering,
    /// because saved indexes refer to chunks by number.
    static func readsLooseText(in xhtml: String) -> Bool {
        looseText(in: xhtml, besides: elementMatches(in: xhtml).map(\.range)) != nil
    }

    private static func looseText(
        in xhtml: String, besides covered: [NSRange]
    ) -> [LooseText.Run]? {
        let runs = LooseText.runs(in: xhtml)
        var inside = 0, outside = 0
        var next = 0
        for run in runs {
            while next < covered.count, NSMaxRange(covered[next]) <= run.text.location {
                next += 1
            }
            if next < covered.count, NSLocationInRange(run.text.location, covered[next]) {
                inside += run.visibleCount
            } else {
                outside += run.visibleCount
            }
        }
        // A title page or a caption isn't worth renumbering a chapter for.
        return outside >= 500 && outside > inside ? runs : nil
    }

    private static func read(
        _ xhtml: String
    ) -> (chunks: [(text: String, range: NSRange)], isLoose: Bool) {
        let nsText = xhtml as NSString
        let matches = elementMatches(in: xhtml)
        // Skip empty / single-glyph chunks. They're chapter
        // separators or ornaments, not retrieval-worthy text.
        if let runs = looseText(in: xhtml, besides: matches.map(\.range)) {
            return (runs.compactMap { run in
                let text = stripInnerTags(nsText.substring(with: run.text))
                return text.count >= 2 ? (text, run.element) : nil
            }, true)
        }
        return (matches.compactMap { match in
            let text = stripInnerTags(nsText.substring(with: match.range(at: 2)))
            return text.count >= 2 ? (text, match.range) : nil
        }, false)
    }

    private static func elementMatches(in xhtml: String) -> [NSTextCheckingResult] {
        // Match every paragraph-bearing element. `[\\s\\S]*?` is the
        // non-greedy any-char (including newlines) match; Swift's
        // NSRegularExpression doesn't accept the inline `s` flag,
        // so the explicit char class stands in.
        //
        // Listings count only when this app wrote them (`hu-code`).
        // Taking every `<pre>` would renumber the chunks of publisher
        // books, and saved indexes refer to chunks by number.
        let pattern = "<(p|h[1-6]|blockquote|li|pre(?=[^>]*\\bhu-code\\b))\\b[^>]*>([\\s\\S]*?)</\\1>"
        guard let regex = try? NSRegularExpression(
            pattern: pattern, options: [.caseInsensitive]
        ) else { return [] }
        return regex.matches(
            in: xhtml,
            range: NSRange(location: 0, length: (xhtml as NSString).length)
        )
    }

    /// Strip every nested tag from a paragraph's inner XHTML and
    /// decode the small set of named entities the chat path already
    /// handles. Numeric refs pass through; the embedder treats them
    /// as opaque tokens.
    ///
    /// Tags get replaced with a space (not empty) so that adjacent
    /// inline tags don't fuse the words on either side
    /// (`a<em>b</em>c` shouldn't read as `abc`). The post-pass
    /// collapses whitespace runs and tightens spaces before
    /// punctuation that the tag substitution may have introduced
    /// (`link ./` → `link.` after closing-tag-followed-by-period).
    private static func stripInnerTags(_ inner: String) -> String {
        var s = inner.replacingOccurrences(
            of: "<[^>]+>", with: " ", options: .regularExpression
        )
        // In order, with `&amp;` last: `&amp;lt;` is the text `&lt;`.
        let entities = [
            ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
            ("&apos;", "'"), ("&nbsp;", " "), ("&amp;", "&"),
        ]
        for (k, v) in entities {
            s = s.replacingOccurrences(of: k, with: v)
        }
        s = s.replacingOccurrences(
            of: "\\s+", with: " ", options: .regularExpression
        )
        s = s.replacingOccurrences(
            of: " ([.,;:!?])", with: "$1", options: .regularExpression
        )
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// SHA-256 hex of the paragraph text. Used to invalidate stale
    /// vectors when a paragraph is edited — the textHash diverges
    /// from what's in the sidecar and the build() pass re-embeds it.
    public static func hash(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
