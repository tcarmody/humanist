import Foundation

/// Where the pages of the printed book begin in an EPUB, for the books that
/// say so.
public struct PrintedPages: Sendable {

    public struct Page: Sendable, Equatable {
        public let label: String
        /// The page of the PDF the book was converted from. The number
        /// printed on it is often a different one.
        public let isOfScan: Bool
    }

    struct Marker: Sendable, Equatable {
        let location: Int
        let page: Page
    }

    /// Markers in each chapter, in order.
    let chapters: [[Marker]]

    public var isEmpty: Bool { chapters.allSatisfy(\.isEmpty) }

    /// `lists` holds the label for each place a page list points to: a file,
    /// `#` and an id, or the file alone for its beginning.
    init(chapters: [(path: String, xhtml: String?)], lists: [String: String]) {
        var marked: [[Marker]] = [], guessed: [[Marker]] = []
        for chapter in chapters {
            let found = Self.markers(
                in: chapter.xhtml ?? "", path: chapter.path, lists: lists
            )
            marked.append(found.marked)
            guessed.append(found.guessed)
        }
        // Many books have ids for all pages and nothing that says what they
        // are, or says so for a few.
        let guessCounts = guessed.joined().count > 2 * marked.joined().count
            && Self.looksLikePages(guessed.joined())
        self.chapters = guessCounts ? guessed : marked
    }

    /// The page at `location` in a chapter's source.
    public func page(chapter: Int, at location: Int) -> Page? {
        guard chapters.indices.contains(chapter) else { return nil }
        let markers = chapters[chapter]
        if let marker = markers.last(where: { $0.location <= location }) { return marker.page }
        if markers.isEmpty { return page(ofWhole: chapter) }
        // The chapter began on the page before its first marker.
        guard let next = markers.first?.page, let number = Int(next.label), number > 1
        else { return nil }
        return Page(label: String(number - 1), isOfScan: next.isOfScan)
    }

    /// The page of a chapter without markers, if it fits between two that
    /// follow each other.
    private func page(ofWhole chapter: Int) -> Page? {
        guard let before = chapters[..<chapter].last(where: { !$0.isEmpty })?.last?.page,
              let after = chapters[chapter...].first(where: { !$0.isEmpty })?.first?.page,
              let last = Int(before.label), Int(after.label) == last + 1,
              before.isOfScan == after.isOfScan else { return nil }
        return before
    }

    /// Where a page begins.
    func place(of label: String, isOfScan: Bool) -> (chapter: Int, location: Int)? {
        for (chapter, markers) in chapters.enumerated() {
            if let marker = markers.first(where: {
                $0.page.isOfScan == isOfScan && $0.page.label.caseInsensitiveCompare(label) == .orderedSame
            }) { return (chapter, marker.location) }
        }
        return nil
    }

    // MARK: - Finding markers

    private static func markers(
        in xhtml: String, path: String, lists: [String: String]
    ) -> (marked: [Marker], guessed: [Marker]) {
        var marked: [Marker] = [], guessed: [Marker] = []
        if let label = lists[path].flatMap(cleaned) {
            marked.append(Marker(location: 0, page: Page(label: label, isOfScan: false)))
        }
        let source = xhtml as NSString
        for match in tag.matches(
            in: xhtml, range: NSRange(location: 0, length: source.length)
        ) {
            let attributes = source.substring(with: match.range(at: 2))
            let isBreak = attributes.contains("pagebreak")
            guard isBreak || attributes.contains("id") else { continue }
            let id = value(of: "id", in: attributes)
            func add(_ label: String?, to markers: inout [Marker], isOfScan: Bool = false) {
                guard let label = label.flatMap(cleaned) else { return }
                markers.append(Marker(
                    location: match.range.location, page: Page(label: label, isOfScan: isOfScan)
                ))
            }
            if let id, let label = lists["\(path)#\(id)"], cleaned(label) != nil {
                add(label, to: &marked)
            } else if isBreak {
                let end = NSMaxRange(match.range)
                let next = source.range(
                    of: "<", range: NSRange(location: end, length: source.length - end)
                )
                let inside = next.location == NSNotFound ? "" : source.substring(
                    with: NSRange(location: end, length: next.location - end)
                )
                let label = [
                    value(of: "aria-label", in: attributes), value(of: "title", in: attributes),
                    inside, id.flatMap(number(inID:)),
                ].compactMap(\.self).first { cleaned($0) != nil }
                add(label, to: &marked, isOfScan: id?.hasPrefix("hu-page-") == true)
            } else if let id, ["a", "span", "div"].contains(
                source.substring(with: match.range(at: 1)).lowercased()
            ) {
                add(number(inID: id), to: &guessed)
            }
        }
        return (marked, guessed)
    }

    /// Ids such as `page_12` are only taken for pages when there are many
    /// and they count up through the book.
    private static func looksLikePages(_ markers: some Sequence<Marker>) -> Bool {
        let numbers = markers.compactMap { Int($0.page.label) }
        guard numbers.count >= 10 else { return false }
        let rising = zip(numbers, numbers.dropFirst()).count { $0 < $1 }
        return Double(rising) >= 0.95 * Double(numbers.count - 1)
    }

    private static let tag = try! NSRegularExpression(
        pattern: "<([a-zA-Z][a-zA-Z0-9:]*)\\s([^<>]*)>"
    )

    static func value(of name: String, in attributes: String) -> String? {
        guard let range = attributes.range(
            of: "(?:^|\\s)\(name)\\s*=\\s*(?:\"[^\"]*\"|'[^']*')", options: .regularExpression
        ), let equals = attributes[range].firstIndex(of: "=") else { return nil }
        let quoted = attributes[range][equals...].dropFirst()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return HTMLEntities.decode(String(quoted.dropFirst().dropLast()))
    }

    private static func number(inID id: String) -> String? {
        // A large book has hundreds of thousands of ids, and the pattern is
        // slow to try on each.
        guard id.first == "p" || id.first == "P" else { return nil }
        return id.firstMatch(
            of: /^(?:page|pg|pagebreak|pagenum|pgbrk)[_\-.]?0*([1-9][0-9]*|[ivxlcdm]+)$/.ignoresCase()
        ).map { String($0.1) }
    }

    /// "Page 12." is 12. Nil for text that isn't a page number.
    static func cleaned(_ label: String) -> String? {
        label.trimmingCharacters(in: .whitespacesAndNewlines).wholeMatch(
            of: /(?:page|pg\.?|p\.?)?\s*([0-9]{1,5}|[ivxlcdm]{1,10}|[a-z]{1,3}-?[0-9]{1,4})\s*\.?/.ignoresCase()
        ).map { String($0.1) }
    }

    // MARK: - Page lists

    /// The places in an EPUB 3 navigation file's page list, or an EPUB 2
    /// NCX's. `path` is the file's own.
    static func list(in text: String, path: String) -> [String: String] {
        var out: [String: String] = [:]
        func add(_ target: String?, _ label: String) {
            guard let target, let place = resolve(target, from: path) else { return }
            let words = HTMLEntities.decode(label.replacingOccurrences(
                of: "<[^>]+>", with: "", options: .regularExpression
            ))
            if out[place] == nil { out[place] = words }
        }
        let any = "[\\s\\S]*?"
        for nav in groups("<nav\\b([^>]*)>(\(any))</nav>", in: text)
        where nav[0].contains("page-list") || nav[0].contains("doc-pagelist") {
            for link in groups("<a\\b([^>]*)>(\(any))</a>", in: nav[1]) {
                add(value(of: "href", in: link[0]), link[1])
            }
        }
        for target in groups("<(?:ncx:)?pageTarget\\b(\(any))</(?:ncx:)?pageTarget>", in: text) {
            let label = groups("<(?:ncx:)?text\\b[^>]*>(\(any))</", in: target[0]).first?[0]
            let source = groups("<(?:ncx:)?content\\b([^>]*)>", in: target[0]).first?[0]
            if let label, let source { add(value(of: "src", in: source), label) }
        }
        return out
    }

    private static func groups(_ pattern: String, in text: String) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
            match in
            (1..<match.numberOfRanges).map { source.substring(with: match.range(at: $0)) }
        }
    }

    /// `../text/ch1.xhtml#p5` from `OEBPS/nav/nav.xhtml` is
    /// `OEBPS/text/ch1.xhtml#p5`.
    static func resolve(_ target: String, from path: String) -> String? {
        let halves = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
            .map { $0.removingPercentEncoding ?? String($0) }
        guard let file = halves.first, !file.contains("://") else { return nil }
        var parts = path.split(separator: "/").map(String.init)
        if !file.isEmpty {
            _ = parts.popLast()
            for part in file.split(separator: "/") where part != "." {
                if part == ".." { _ = parts.popLast() } else { parts.append(String(part)) }
            }
        }
        let resolved = parts.joined(separator: "/")
        return halves.count > 1 && !halves[1].isEmpty ? "\(resolved)#\(halves[1])" : resolved
    }

    // MARK: - Places in the text

    /// Where in the source the text goes on after `count` characters.
    ///
    /// A web view counts them in the page it shows, from the body's start or
    /// from the element at `start`. Tags don't count there, and an entity
    /// counts as what it stands for. Leaving white space out makes the count
    /// the same however the source is laid out.
    static func location(
        after count: Int, in xhtml: String, from start: Int? = nil, countingSpace: Bool = false
    ) -> Int {
        let units = Array(xhtml.utf16)
        let source = xhtml as NSString
        func end(of text: String, from index: Int) -> Int {
            let found = source.range(
                of: text, range: NSRange(location: index, length: units.count - index)
            )
            return found.location == NSNotFound ? units.count : NSMaxRange(found)
        }
        var at: Int
        if let start {
            at = start
        } else {
            let body = source.range(of: "<body", options: .caseInsensitive)
            at = body.location == NSNotFound ? 0 : body.location
        }
        var seen = 0
        while at < units.count {
            if units[at] == 60 /* < */ {
                let isComment = units.count - at >= 4
                    && source.substring(with: NSRange(location: at, length: 4)) == "<!--"
                at = end(of: isComment ? "-->" : ">", from: at)
                continue
            }
            var length = 1, counted = countingSpace || !isSpace(units[at]) ? 1 : 0
            if units[at] == 38 /* & */ {
                let close = units[at..<min(at + 12, units.count)].firstIndex(of: 59 /* ; */)
                if let close {
                    length = close + 1 - at
                    let character = HTMLEntities.decode(
                        source.substring(with: NSRange(location: at, length: length))
                    )
                    counted = character.utf16.count { countingSpace || !isSpace($0) }
                }
            }
            if counted > 0 {
                guard seen < count else { return at }
                seen += counted
            }
            at += length
        }
        return units.count
    }

    /// What JavaScript's `\s` matches.
    private static func isSpace(_ unit: UInt16) -> Bool {
        switch unit {
        case 9...13, 32, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F,
             0x3000, 0xFEFF: true
        default: false
        }
    }
}
