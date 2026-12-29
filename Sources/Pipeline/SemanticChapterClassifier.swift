import Foundation
import Document

/// Labels chapters by what they are. `AppleFoundationModelClassifier`
/// does this on the Mac.
///
/// Returning `nil` is the explicit "no label" outcome — the caller
/// emits the chapter without an `epub:type`. We prefer absence over
/// guessing, since a wrong label changes how readers display the
/// chapter (skipping front matter, jumping to bibliography, etc.).
public protocol SemanticChapterClassifier: Sendable {
    /// Classify one chapter. Returns the validated EPUB 3
    /// structural-semantics label (`chapter`, `preface`,
    /// `bibliography`, ...) or nil when:
    ///  * the engine refused / returned an unknown label;
    ///  * the underlying model isn't available.
    func classify(chapter: Chapter) async -> String?
}

/// The labels a classifier may give, roughly in the order of a book.
public enum SemanticChapterLabel: String, CaseIterable, Sendable {
    case frontmatter
    case preface
    case foreword
    case introduction
    case acknowledgments
    case dedication
    case prologue
    case chapter
    case conclusion
    case epilogue
    case afterword
    case appendix
    case bibliography
    case glossary
    case index
    case notes
}
