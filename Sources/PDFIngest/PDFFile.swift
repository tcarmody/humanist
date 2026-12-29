import CoreGraphics
import Foundation
import PDFKit

/// What the library and the search index need from a PDF file. Each
/// call opens its own `PDFDocument`, so all are safe off the main
/// thread.
public enum PDFFile {
    public struct Info: Sendable, Equatable {
        public let title: String
        public let author: String?
        public let pageCount: Int
    }

    /// Nil when the file isn't a readable PDF. A password-protected PDF
    /// counts as readable: the reader asks for the password.
    public static func info(of url: URL) -> Info? {
        guard let document = PDFDocument(url: url),
              document.isLocked || document.pageCount > 0 else { return nil }
        let attributes = document.documentAttributes
        func attribute(_ key: PDFDocumentAttribute) -> String? {
            (attributes?[key] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let author = attribute(.authorAttribute)
        return Info(
            title: title(
                embedded: attribute(.titleAttribute),
                filename: url.deletingPathExtension().lastPathComponent
            ),
            author: author?.isEmpty == false ? author : nil,
            pageCount: document.pageCount
        )
    }

    /// The PDF's own title, unless it's one that software filled in.
    static func title(embedded: String?, filename: String) -> String {
        guard let embedded, embedded.contains(where: \.isLetter) else {
            return filename
        }
        let lowered = embedded.lowercased()
        let junkPrefixes = ["microsoft word", "microsoft powerpoint", "untitled", "slide 1"]
        let fileEndings = [
            ".pdf", ".doc", ".docx", ".ppt", ".pptx", ".indd", ".qxd", ".qxp",
            ".tex", ".dvi", ".ps", ".rtf", ".pages",
        ]
        if junkPrefixes.contains(where: lowered.hasPrefix)
            || fileEndings.contains(where: lowered.hasSuffix) {
            return filename
        }
        return embedded
    }

    /// Calls `body` with each page's number (from 0) and text.
    public static func forEachPageText(
        of url: URL, _ body: (Int, String) throws -> Void
    ) throws {
        guard let document = PDFDocument(url: url) else {
            throw PDFIngestError.cannotOpen(url)
        }
        for index in 0..<document.pageCount {
            try autoreleasepool {
                guard let text = document.page(at: index)?.string,
                      !text.isEmpty else { return }
                try body(index, text)
            }
        }
    }

    /// The first page, no larger than `maxPixelSize` either way.
    public static func coverImage(
        of url: URL, maxPixelSize: CGFloat
    ) -> CGImage? {
        guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
        return page.thumbnail(
            of: CGSize(width: maxPixelSize, height: maxPixelSize), for: .cropBox
        ).cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}
