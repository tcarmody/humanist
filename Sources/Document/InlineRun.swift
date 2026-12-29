import Foundation

/// A contiguous run of text with optional inline metadata (language,
/// emphasis, footnote reference). Layout-aware OCR (Claude page-OCR
/// today; Tesseract per-word italic/bold in the future) sets
/// `isItalic` / `isBold` when it detects emphasis; the local Vision
/// pathway leaves them false.
public struct InlineRun: Sendable, Equatable, Codable {
    public var text: String
    /// Overrides the parent block / book language for this run.
    public var language: BCP47?
    /// When set, the run renders as `<a epub:type="noteref" href="#id">`
    /// pointing at the matching `Footnote.id` on the same chapter. The
    /// run's `text` is the displayed marker (typically the same string
    /// as the footnote's `marker`).
    public var noterefId: String?
    /// Italic emphasis. Rendered as `<em>` in XHTML, `*…*` in
    /// Markdown, plain text in `.txt`.
    public var isItalic: Bool
    /// Bold emphasis. Rendered as `<strong>` in XHTML, `**…**` in
    /// Markdown, plain text in `.txt`.
    public var isBold: Bool
    /// Inline code: a function name, path or command set in a fixed-width
    /// font. Rendered as `<code>` in XHTML and backticks in Markdown.
    /// Prose clean-up must leave the text alone.
    public var isCode: Bool
    /// Opaque XHTML markup to emit verbatim instead of escaping
    /// `text`. Used by the page-OCR parser to pass `<math>…</math>`
    /// MathML through to the EPUB without flattening it into
    /// `<sub>`/`<sup>` runs. When non-nil, XHTML writers emit this
    /// string raw (no `XMLEscape.text`, no emphasis wrappers); the
    /// `text` field still holds a plain-text fallback used by
    /// Markdown / `.txt` outputs and by accessibility text where
    /// MathML isn't supported.
    public var rawXHTML: String?
    /// LaTeX source for math runs. Sibling outputs (`.md`, `.txt`)
    /// emit this in `$…$` / `$$…$$` delimiters instead of the
    /// tag-stripped plain-text fallback — academic toolchains
    /// (Pandoc, Obsidian, LaTeX papers) all read this notation
    /// natively. Populated by `ClaudeMathExtractor` (single Cloud
    /// call returns both MathML and LaTeX); nil for math captured
    /// from sources without LaTeX output (Surya inline-`<math>`
    /// rescues via `InlineMathSplitter`, whole-page Cloud OCR's
    /// inline `<math>` markup). When nil, writers fall back to
    /// the plain-text `text` field.
    public var latexFallback: String?

    public init(
        _ text: String,
        language: BCP47? = nil,
        noterefId: String? = nil,
        isItalic: Bool = false,
        isBold: Bool = false,
        isCode: Bool = false,
        rawXHTML: String? = nil,
        latexFallback: String? = nil
    ) {
        self.text = text
        self.language = language
        self.noterefId = noterefId
        self.isItalic = isItalic
        self.isBold = isBold
        self.isCode = isCode
        self.rawXHTML = rawXHTML
        self.latexFallback = latexFallback
    }

    /// Written out so pages saved before `isCode` existed still load
    /// when a conversion is resumed.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        language = try c.decodeIfPresent(BCP47.self, forKey: .language)
        noterefId = try c.decodeIfPresent(String.self, forKey: .noterefId)
        isItalic = try c.decodeIfPresent(Bool.self, forKey: .isItalic) ?? false
        isBold = try c.decodeIfPresent(Bool.self, forKey: .isBold) ?? false
        isCode = try c.decodeIfPresent(Bool.self, forKey: .isCode) ?? false
        rawXHTML = try c.decodeIfPresent(String.self, forKey: .rawXHTML)
        latexFallback = try c.decodeIfPresent(String.self, forKey: .latexFallback)
    }

    /// True when the two runs differ only in text, so they can be joined
    /// without losing anything. Runs with raw markup never match.
    public func hasSameStyle(as other: InlineRun) -> Bool {
        rawXHTML == nil && other.rawXHTML == nil
            && latexFallback == nil && other.latexFallback == nil
            && language == other.language && noterefId == other.noterefId
            && isItalic == other.isItalic && isBold == other.isBold
            && isCode == other.isCode
    }
}
