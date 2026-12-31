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
        let reference = BookReference(opf: book.packageFile)
        let pages = book.chapters.compactMap(\.xhtml)
        let authors = reference?.authors.map(\.family) ?? []
        if let year = year(onPages: pages, authors: authors) { return year }
        // Project Gutenberg gives the date its file was made.
        let files = pages + [String(decoding: book.packageFile, as: UTF8.self)]
        if files.contains(where: { $0.localizedCaseInsensitiveContains("gutenberg.org") }) {
            return nil
        }
        return reference?.year.flatMap { Int($0) }
    }

    /// The earliest year given for the text on the book's copyright page.
    /// Other pages count only if that one gives none.
    static func year(onPages pages: [String], authors: [String] = []) -> Int? {
        let candidates = pages.enumerated().compactMap { index, xhtml in
            CopyrightPage(plainText(xhtml)).map { (index: index, page: $0) }
        }
        return candidates
            .sorted { ($1.page.signs, $0.index) < ($0.page.signs, $1.index) }
            .lazy.compactMap { $0.page.year(authors: authors) }.first
    }

    private struct CopyrightPage {
        let lines: [String]
        /// How many of the things found on a copyright page it has.
        let signs: Int

        init?(_ text: String) {
            guard text.count < 12_000 else { return nil }
            signs = FirstPublished.signs.count { text.range(
                of: $0, options: [.regularExpression, .caseInsensitive]
            ) != nil }
            // Without any, only a page too short to be about something else.
            guard signs > 0 || text.count < 2_000 else { return nil }
            lines = text.split(separator: "\n").map(String.init)
        }

        func year(authors: [String]) -> Int? {
            var years: [Int] = []
            var hasCopyright = false
            var isAboutOthers = false
            for line in lines {
                if has(FirstPublished.gutenberg, line) { continue }
                let namesAuthor = authors.contains {
                    $0.count > 2 && line.localizedCaseInsensitiveContains($0)
                }
                // The book's own copyright may still come after the thanks.
                if isAboutOthers, !years.isEmpty || !namesAuthor
                    || has(FirstPublished.reprinted, line) { continue }
                // What follows these words is about the works of others.
                let thanks = start(of: FirstPublished.thanks, in: line)
                isAboutOthers = isAboutOthers || thanks != nil
                let line = String(line[..<(thanks ?? start(of: FirstPublished.otherWorks, in: line)
                    ?? line.endIndex)])
                years += FirstPublished.matches(of: FirstPublished.firstPublished, in: line)
                    .flatMap { FirstPublished.years(in: $0, from: 1450) }
                let own = FirstPublished.matches(of: FirstPublished.copyright, in: line)
                    .flatMap { FirstPublished.years(in: $0, from: 1790) }
                guard !own.isEmpty else { continue }
                // The first is the book's. Later ones may be for a poem or
                // a picture in it.
                if !hasCopyright || has(FirstPublished.originalPublisher, line)
                    || namesAuthor {
                    years += own
                }
                hasCopyright = true
            }
            return years.min()
        }

        private func has(_ pattern: NSRegularExpression, _ line: String) -> Bool {
            start(of: pattern, in: line) != nil
        }

        private func start(of pattern: NSRegularExpression, in line: String) -> String.Index? {
            pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line))
                .flatMap { Range($0.range, in: line)?.lowerBound }
        }
    }

    private static func years(in text: String, from earliest: Int) -> [Int] {
        let latest = Calendar(identifier: .gregorian).component(.year, from: Date()) + 1
        return matches(of: anyYear, in: text).compactMap { Int($0) }
            .filter { (earliest...latest).contains($0) }
    }

    private static func matches(of pattern: NSRegularExpression, in text: String) -> [String] {
        let whole = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: whole.length))
            .map { whole.substring(with: $0.range) }
    }

    private static let signs = [
        #"\ball rights reserved\b|\bdroits réservés\b|\balle rechte\b"#,
        #"\bISBN\b"#,
        #"\blibrary of congress\b|\bcatalogu?ing.in.publication\b|\bcatalogue record\b"#,
        #"\bprinted (?:and bound )?in\b"#,
        #"(?:^|\n)\s*(?:©|\(c\)|copyright\b).{0,60}?(?:1[89]|20)\d\d\b"#,
    ]

    private static func pattern(_ text: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: text, options: .caseInsensitive)
    }

    /// A year, but not one of a life ("1882-1941"), a decade, a copyright
    /// act or part of a number.
    private static let anyYear = try! NSRegularExpression(
        pattern: #"(?<![\dA-BD-Zabd-z\-–—./])(?<!\bAct )(?<!\bAct of )(?:1[4-9]|20)\d\d(?!\d|\.\d|['’]?s\b|\s?[\-–—]\s?(?:\d|\)|\.|,|$))"#
    )

    /// "First published in Great Britain in 1962", "First Vintage Books
    /// edition, 1990", but not "his first published novel".
    private static let firstPublished = pattern(
        #"\b(?:(?:first|originally|original)\b(?:\s+\S+){0,5}?\s+(?:published|publication|edition|printing|printed|issued)\b(?! (?:novel|book|work|story|poem|article|essay)s?\b)|erstmals\b|erstausgabe\b|originalausgabe\b|première édition\b|publié\b).{0,120}"#
    )

    /// "© 1975, 1995 by".
    private static let copyright = pattern(#"(?:©|\(c\)|\bcopyright\b).{0,120}"#)

    /// "© Éditions Gallimard, 1975", in a translation.
    private static let originalPublisher = pattern(#"\boriginal|\b[ée]ditions\b|\bverlag\b"#)

    /// After these come the permissions for what is quoted.
    private static let thanks = pattern(#"\bgrateful(?:ly)?\b"#)

    private static let reprinted = pattern(#"\breprint|\bused by permission\b"#)

    private static let otherWorks = pattern(
        #"\b(?:excerpts?|extracts?|texts?|selections?|quotations?|lines) from\b(?! this\b)|\bappeared (?:in|as)\b"#
    )

    private static let gutenberg = pattern(#"\bgutenberg\b|\bMichael S\. Hart\b"#)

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
