import EPUB
import Foundation
import os

/// The year each book first came out, remembered in a file because finding
/// it means opening the book.
public final class BookYears: Sendable {

    private struct Known: Codable {
        /// Nil when the book doesn't say.
        var year: Int?
        /// The file's date when it was read.
        var modified: Date
    }

    private let file: URL
    private let books: OSAllocatedUnfairLock<[String: Known]>

    public init(file: URL) {
        self.file = file
        let saved = (try? Data(contentsOf: file)).flatMap {
            try? JSONDecoder().decode([String: Known].self, from: $0)
        }
        books = OSAllocatedUnfairLock(initialState: saved ?? [:])
    }

    public var known: [UUID: Int] {
        books.withLock { books in
            Dictionary(uniqueKeysWithValues: books.compactMap { key, book in
                guard let id = UUID(uuidString: key), let year = book.year else { return nil }
                return (id, year)
            })
        }
    }

    /// Read the books that are new or have changed. Takes long the first
    /// time. Returns whether anything was read.
    public func find(
        for wanted: [(id: UUID, epubURL: URL)], left: (Int) -> Void = { _ in }
    ) -> Bool {
        let known = books.withLock { $0 }
        let new = wanted.compactMap { id, url -> (String, URL, Date)? in
            let values = try? url.resourceValues(forKeys: [
                .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey,
            ])
            // Not here, or waiting in iCloud. Another time.
            guard let modified = values?.contentModificationDate,
                  values?.ubiquitousItemDownloadingStatus != .notDownloaded
            else { return nil }
            if let seen = known[id.uuidString]?.modified,
               abs(seen.timeIntervalSince(modified)) < 1 { return nil }
            return (id.uuidString, url, modified)
        }
        for (index, (key, url, modified)) in new.enumerated() {
            if index.isMultiple(of: 25) { left(new.count - index) }
            let book = autoreleasepool {
                Known(year: FirstPublished.year(epubURL: url), modified: modified)
            }
            books.withLock { $0[key] = book }
            if index % 250 == 249 { save() }
        }
        if !new.isEmpty { save() }
        return !new.isEmpty
    }

    private func save() {
        guard let data = books.withLock({ try? JSONEncoder().encode($0) }) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: file, options: .atomic)
    }
}

/// Finds the year a work first came out. The date in an EPUB's description
/// is that of the edition, often the e-book, so the copyright page is read
/// for an earlier one.
public enum FirstPublished {

    public static func year(epubURL: URL) -> Int? {
        // A copyright page is short. Skipping long chapters saves most of
        // the work.
        guard let book = try? EPUBTextReader.contents(
            epubURL: epubURL, chaptersUpTo: 60_000
        ) else { return nil }
        let edition = BookReference(opf: book.packageFile)?.year.flatMap { Int($0) }
        let pages = book.chapters.compactMap { $0.xhtml.flatMap(year(onPage:)) }
        return (pages + [edition].compactMap { $0 }).min()
    }

    /// The earliest year a copyright page gives for the text. Nil for other
    /// pages.
    static func year(onPage xhtml: String) -> Int? {
        let text = plainText(xhtml)
        guard text.count < 12_000,
              text.range(of: copyrightPage, options: [.regularExpression, .caseInsensitive]) != nil
        else { return nil }
        let latest = Calendar(identifier: .gregorian).component(.year, from: Date()) + 1
        return text.split(separator: "\n").flatMap { line -> [Int] in
            statements.flatMap { matches(of: $0, in: String(line)) }
                .flatMap { matches(of: anyYear, in: $0) }
                .compactMap { Int($0) }
        }.filter { (1450...latest).contains($0) }.min()
    }

    private static func matches(of pattern: NSRegularExpression, in text: String) -> [String] {
        let whole = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: whole.length))
            .map { whole.substring(with: $0.range) }
    }

    private static let copyrightPage =
        "©|\\bcopyright\\b|\\ball rights reserved\\b|\\bISBN\\b|\\bdroits réservés\\b|\\bAlle Rechte\\b"

    /// A year, but not one of a life ("1882-1941") or part of a number.
    private static let anyYear = try! NSRegularExpression(
        pattern: #"(?<![\dA-BD-Zabd-z\-–—./])(?:1[4-9]|20)\d\d(?!\d|\.\d|\s?[\-–—]\s?(?:\d|\)|\.|,|$))"#
    )

    /// "First published in Great Britain in 1962", "© 1975, 1995 by".
    private static let statements = [
        #"\b(?:first|originally|original edition|erstmals|erstausgabe|originalausgabe|première|publié)\b.{0,120}"#,
        #"(?:©|\(c\)|\bcopyright\b).{0,120}"#,
    ].map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }

    private static func plainText(_ xhtml: String) -> String {
        var text = xhtml
        for (pattern, replacement) in [
            ("(?s)<head[ >].*?</head>", ""),
            ("\\s+", " "),
            ("(?i)<br[^>]*>|</(?:p|div|h[1-6]|li|td|tr|section)>", "\n"),
            ("<[^>]*>", ""),
            ("&(?:copy|#169|#xA9);", "©"),
            ("&(?:nbsp|#160|#xA0);", " "),
            ("&(?:ndash|mdash|#8211|#8212|#x2013|#x2014);", "–"),
            ("&amp;", "&"),
        ] {
            text = text.replacingOccurrences(
                of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive]
            )
        }
        return text
    }
}
