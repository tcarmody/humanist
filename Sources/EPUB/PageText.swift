import Foundation

/// Where one scanned page's text stands in a chapter, as UTF-16 ranges.
public struct PageText: Sendable, Equatable {
    /// The last paragraph of the page before. A paragraph that runs over a
    /// page break is stored whole on the page it starts on, so the end of
    /// it may be printed on this page.
    public var carriedOver: NSRange?
    /// The page's own text, then its footnotes.
    public var own: [NSRange]

    public init?(anchorId: String, pageIndex: Int, in chapter: String) {
        guard let body = PageContentReplacer.bodyRange(of: anchorId, in: chapter)
        else { return nil }
        own = [NSRange(body, in: chapter)]
        for note in PageRefresher.noteAsides(in: chapter) where note.page == pageIndex {
            own.append(NSRange(note.range, in: chapter))
        }
        guard let marker = PageContentReplacer.markerStart(of: anchorId, in: chapter)
        else { return }
        // Only text between the last page marker and this one.
        var before = chapter.startIndex..<marker
        if let last = Self.last(#"id=["']hu-page-"#, in: chapter, before) {
            before = last.upperBound..<marker
        }
        guard let open = Self.last(#"<p[\s>]"#, in: chapter, before),
              let close = chapter.range(of: "</p>", range: open.lowerBound..<marker)
        else { return }
        // A heading or picture in between means the paragraph had ended.
        let rest = chapter[close.upperBound..<marker]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.isEmpty || rest == "<p>" {
            carriedOver = NSRange(open.lowerBound..<close.upperBound, in: chapter)
        }
    }

    /// Foundation ignores `.backwards` for regular expressions.
    private static func last(
        _ pattern: String, in text: String, _ range: Range<String.Index>
    ) -> Range<String.Index>? {
        var found: Range<String.Index>?
        var rest = range
        while let next = text.range(of: pattern, options: .regularExpression, range: rest) {
            found = next
            rest = next.upperBound..<range.upperBound
        }
        return found
    }
}

/// Which pages have been proofread, kept inside the EPUB.
public struct ProofreadPages: Sendable, Equatable, Codable {
    /// Page marker to a fingerprint of the page's text when it was checked.
    public var checked: [String: String] = [:]

    public init() {}

    public static let pathInsideEPUB = "META-INF/com.humanist.proofread.json"

    public static func read(workingDirectory: URL) -> ProofreadPages {
        let url = workingDirectory.appendingPathComponent(pathInsideEPUB)
        return (try? Data(contentsOf: url)).flatMap {
            try? JSONDecoder().decode(ProofreadPages.self, from: $0)
        } ?? ProofreadPages()
    }

    public func write(workingDirectory: URL) throws {
        let url = workingDirectory.appendingPathComponent(Self.pathInsideEPUB)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url)
    }

    public mutating func markChecked(_ anchorId: String, in chapter: String) {
        guard let body = PageContentReplacer.body(of: anchorId, in: chapter) else { return }
        checked[anchorId] = PageSnapshots.fingerprint(of: body)
    }

    /// False again once the page's text has changed.
    public func isChecked(_ anchorId: String, in chapter: String) -> Bool {
        guard let recorded = checked[anchorId],
              let body = PageContentReplacer.body(of: anchorId, in: chapter)
        else { return false }
        return PageSnapshots.fingerprint(of: body) == recorded
    }
}
