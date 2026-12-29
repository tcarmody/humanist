import Foundation

/// A block-level unit of content. Mirrors the small set of HTML block
/// elements we actually emit. Extend as later phases add figures, lists,
/// footnotes, blockquotes, etc.
public enum Block: Sendable, Equatable, Codable {
    /// `<h1>` … `<h6>`. Level is clamped 1...6 by the writer.
    case heading(level: Int, runs: [InlineRun])

    /// `<p>`.
    case paragraph(runs: [InlineRun])

    /// Invisible page-boundary marker. Rendered as an empty
    /// `<span id="..." epub:type="pagebreak" role="doc-pagebreak"
    /// aria-label="Page N">`. Used by the editor's linked-navigation
    /// feature to align preview scroll with PDF page; honored by EPUB
    /// readers as a print-page break for "skip to page N" navigation.
    case anchor(id: String, label: String)

    /// `<figure>` with an embedded image and optional caption.
    /// `assetId` keys into the owning `Chapter.figureAssets`; the EPUB
    /// writer resolves it to the right `OEBPS/images/...` href when
    /// rendering. `alt` is the `<img alt>` (accessibility); `caption`
    /// is the inline runs that render inside `<figcaption>` (empty
    /// caption ⇒ no figcaption element).
    case figure(assetId: String, alt: String, caption: [InlineRun])

    /// `<table>` with cells laid out as a 2D grid. `rows` is row-major;
    /// each row is a list of cells in left-to-right order. `caption`
    /// renders inside `<caption>` directly under the `<table>` (empty
    /// ⇒ no caption element). The first row's `isHeader` flags drive
    /// `<thead>` placement; remaining rows go in `<tbody>`.
    case table(rows: [[TableCell]], caption: [InlineRun])

    /// P-Verse-Layout. Free-verse / irregular-poetry region. Emitted
    /// by `VerseDetector` when the region's geometry triggers the
    /// high-precision verse classifier (ragged right margin,
    /// irregular leading indents, short lines). Each `VerseLine`
    /// preserves its left-margin indent bucket so the XHTML output
    /// can recreate the printed layout via CSS.
    ///
    /// Does NOT collapse lines into paragraphs — the whole point is
    /// that line breaks and indentation are semantic. The
    /// `RegionAwareReflow` / `ParagraphReflow` prose-paragraph
    /// joining is bypassed for these regions.
    case verse(lines: [VerseLine])

    /// `<pre><code>`. A listing whose line breaks and indentation carry
    /// meaning. `text` is the whole listing with `\n` between lines and
    /// no newline at either end. `language` is the programming language
    /// when the source names it ("python"). Prose clean-up (smart
    /// dashes, spelling, sentence joining) must leave it alone.
    case code(text: String, language: String?)

    /// A boxed note, tip, warning or sidebar. Holds ordinary blocks, so
    /// a listing inside a tip stays a listing. Titles inside the box are
    /// bold paragraphs, not headings, so they never start a chapter.
    case callout(kind: CalloutKind, blocks: [Block])
}

extension Block {
    /// Every inline run in the block, in reading order, including runs
    /// inside a callout. Listings and page anchors have none.
    public var inlineRuns: [InlineRun] {
        switch self {
        case .heading(_, let runs), .paragraph(let runs): return runs
        case .figure(_, _, let caption): return caption
        case .table(let rows, let caption):
            return caption + rows.flatMap { $0.flatMap(\.runs) }
        case .verse(let lines): return lines.flatMap(\.runs)
        case .callout(_, let blocks): return blocks.flatMap(\.inlineRuns)
        case .code, .anchor: return []
        }
    }

    /// The words of a listing or callout on one line, for prompts and
    /// checks that only need to know what the text says.
    public var plainText: String {
        switch self {
        case .code(let text, _): return text
        case .callout(_, let blocks):
            return blocks.map(\.plainText)
                .filter { !$0.isEmpty }.joined(separator: " ")
        default: return inlineRuns.map(\.text).joined()
        }
    }
}
