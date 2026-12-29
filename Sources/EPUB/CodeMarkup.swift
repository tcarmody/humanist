import Foundation
import Document

/// XHTML for listings and callout boxes, shared by the chapter writer
/// and the editor's page-replacement fragment.
enum CodeMarkup {
    /// `hu-code` marks listings this app wrote. The search and chat
    /// indexes look for it (see `ParagraphExtractor`).
    static func block(_ text: String, language: String?, id: String? = nil) -> String {
        let idAttr = id.map { " id=\"\(XMLEscape.attribute($0))\"" } ?? ""
        let classAttr = language.map {
            " class=\"language-\(XMLEscape.attribute($0))\""
        } ?? ""
        return "<pre\(idAttr) class=\"hu-code\"><code\(classAttr)>"
            + XMLEscape.text(text) + "</code></pre>\n"
    }

    static func calloutOpen(_ kind: CalloutKind) -> String {
        // EPUB's own vocabulary has no current word for a warning;
        // "notice" covers both, and the class keeps them apart.
        let epubType: String
        switch kind {
        case .note, .warning: epubType = "notice"
        case .tip: epubType = "tip"
        case .sidebar: epubType = "sidebar"
        }
        return "<aside epub:type=\"\(epubType)\""
            + " class=\"callout callout-\(kind.rawValue)\">\n"
    }

    static let calloutClose = "</aside>\n"
}
