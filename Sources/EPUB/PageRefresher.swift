import Document
import Foundation

/// Puts a fresh reading of one page into a chapter without losing what
/// belongs to its neighbours.
///
/// A paragraph that runs over a page break is stored whole before the
/// next page's marker, so the text between two markers isn't exactly the
/// printed page: it lacks the page's first lines and has the next page's.
/// Pictures and footnotes aren't part of the new reading either, unless
/// the reader found notes.
public enum PageRefresher {

    public enum Failure: Error, LocalizedError, Equatable {
        case pageNotFound
        case nothingRead
        case brokenMarkup

        public var errorDescription: String? {
            switch self {
            case .pageNotFound:
                return "The page's marker isn't in this file."
            case .nothingRead:
                return "No text was recognized, so the old text was kept."
            case .brokenMarkup:
                return "The new text doesn't fit into this file's markup, so the old text was kept."
            }
        }
    }

    /// - Parameter pageIndex: The PDF page, which note ids carry.
    /// - Parameter updatesPreviousPage: Whether the lines this page adds to
    ///   the previous page's last paragraph may be replaced too.
    public static func replacePage(
        _ anchorId: String, pageIndex: Int, in chapter: String,
        blocks: [Block], footnotes: [Footnote], language: BCP47,
        updatesPreviousPage: Bool = true
    ) throws -> String {
        var chapter = chapter
        // Places in one copy have to be valid in another.
        chapter.makeContiguousUTF8()
        guard let range = PageContentReplacer.bodyRange(of: anchorId, in: chapter),
              let marker = PageContentReplacer.markerStart(of: anchorId, in: chapter)
        else { throw Failure.pageNotFound }
        let oldBody = String(chapter[range])
        var before = String(chapter[..<range.lowerBound])
        var new = blocks.filter {
            if case .anchor = $0 { return false } else { return true }
        }
        guard new.contains(where: { !words(of: $0).isEmpty }) else {
            throw Failure.nothingRead
        }

        // The new last paragraph first: joining the start may remove it.
        if let paragraph = lastParagraph(in: oldBody) {
            new = keepingTail(of: String(oldBody[paragraph]), in: new)
        }
        if let paragraph = lastParagraph(in: String(chapter[..<marker])),
           let joined = joiningHead(
               of: new, to: String(before[paragraph]), language: language
           ) {
            new = joined.rest
            if updatesPreviousPage {
                before.replaceSubrange(paragraph, with: joined.paragraph)
            }
        }
        // What is left may be nothing, when the page is one stretch of a
        // longer paragraph. Don't let that take other text with it.
        if new.isEmpty, !MarkedText(oldBody).words.isEmpty {
            throw Failure.nothingRead
        }

        let body = keepingFigures(
            of: oldBody, in: new, language: language
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        var result = before + (body.isEmpty ? "\n" : "\n\(body)\n")
            + chapter[range.upperBound...]
        result = replacingNotes(
            ofPage: pageIndex, in: result, with: footnotes, language: language
        )
        if isWellFormed(chapter), !isWellFormed(result) { throw Failure.brokenMarkup }
        return result
    }

    // MARK: - Paragraphs that cross a page break

    /// `new`, with the words of the old last paragraph that come from the
    /// next page.
    private static func keepingTail(of old: String, in new: [Block]) -> [Block] {
        let text = MarkedText(old)
        // Notes and the page number can come below it.
        for index in new.indices.suffix(8).reversed() {
            guard case .paragraph(let runs) = new[index] else { continue }
            let plain = runs.map(\.text).joined()
            let isCut = endsInHyphen(plain)
            let all = Words.split(plain)
            let ending = Array(all.suffix(30))
            guard let found = Words.find(ending, in: text.folded, lastIsCut: isCut)
            else { continue }
            // A few words can match by accident. Both start on this page,
            // so the same words are about as far in, counting paragraphs
            // above that the old text ran together with this one.
            if ending.count < 12 {
                var skipped = 0
                let isInPlace = ([0] + new[..<index].reversed().map { words(of: $0).count })
                    .contains {
                        skipped += $0
                        return abs(found.lowerBound - skipped) <= max(1, skipped / 4)
                    }
                guard isInPlace else { continue }
            }
            guard found.upperBound < text.words.count || isCut else { return new }

            var kept = runs
            var start = text.words[found.upperBound - 1].upperBound
            if isCut {
                // "some-" on the page, "something" in the old text.
                start = text.words[found.upperBound - 1].lowerBound
                kept[kept.count - 1].text = withoutCutWord(kept[kept.count - 1].text)
            }
            var rest = text.markup(from: start)
            if !isCut, let marks = closingMarks(after: plain) {
                rest = rest.replacingOccurrences(
                    of: marks, with: "", options: .regularExpression
                )
            }
            guard found.upperBound < text.words.count
                    || !rest.trimmingCharacters(in: .whitespaces).isEmpty
            else { return new }
            kept.append(InlineRun(
                text.words[(isCut ? found.upperBound - 1 : found.upperBound)...]
                    .map { String(text.source[$0]) }.joined(separator: " "),
                rawXHTML: rest
            ))
            let below = new[(index + 1)...].filter {
                !$0.plainText.allSatisfy { !$0.isLetter }
            }
            return Array(new[..<index]) + [.paragraph(runs: kept)] + below
        }
        return new
    }

    /// The previous page's last paragraph with this page's first lines in
    /// it, and the blocks that are left. Nil when this page starts with a
    /// paragraph of its own.
    private static func joiningHead(
        of new: [Block], to old: String, language: BCP47
    ) -> (paragraph: String, rest: [Block])? {
        let text = MarkedText(old)
        // The first block can be a running head.
        for index in new.indices.prefix(2) {
            guard case .paragraph(let all) = new[index] else { continue }
            if index > 0 {
                let above = words(of: new[0])
                guard above.count <= 10, Words.find(above, in: text.folded) == nil
                else { continue }
            }
            guard let (runs, first, found) = matchingHead(of: all, in: text.folded)
            else { continue }
            // The old text may have run several paragraphs together. They
            // stay as they were.
            let after = Array(text.folded[found.upperBound...])
            let rest = Array(new[(index + 1)...].drop {
                let next = words(of: $0)
                return next.count >= 6 && Words.find(next, in: after) != nil
            })

            var start = text.words[found.lowerBound].lowerBound
            // "some-" on the page before, "thing" here.
            let word = text.source[text.words[found.lowerBound]]
            if let first = first.first, text.folded[found.lowerBound] != first,
               text.folded[found.lowerBound].hasSuffix(first),
               word.count > first.count {
                start = text.source.index(
                    text.words[found.lowerBound].upperBound, offsetBy: -first.count
                )
            }
            var end = text.words[found.upperBound - 1].upperBound
            let plain = runs.map(\.text).joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let marks = closingMarks(after: plain), let range = text.source.range(
                of: marks, options: .regularExpression, range: end..<text.source.endIndex
            ) {
                end = range.upperBound
            }
            var joined = old
            if text.isBalanced(start..<end) {
                joined.replaceSubrange(
                    start..<end,
                    with: XHTMLFragmentRenderer.renderRuns(runs, parentLanguage: language)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            return (joined, rest)
        }
        return nil
    }

    /// The part of a paragraph that stands in `old`, starting at a word that
    /// is really there. A line reader can put the running head in front of
    /// the page's first line: "96 WALDEN. in moonless nights by him".
    private static func matchingHead(
        of runs: [InlineRun], in old: [String]
    ) -> (runs: [InlineRun], words: [String], found: Range<Int>)? {
        let all = Words.split(runs.map(\.text).joined())
        for skipped in 0...10 {
            let words = Array(all.dropFirst(skipped))
            guard !words.isEmpty, skipped == 0 || words.count >= 4 else { return nil }
            guard let found = Words.find(words, in: old, firstIsCut: true),
                  words.count >= 6 || found.upperBound == old.count,
                  Words.isSame(words[0], old[found.lowerBound])
                    || old[found.lowerBound].hasSuffix(words[0]),
                  words.count < 2 || found.count < 2
                    || Words.isSame(words[1], old[found.lowerBound + 1])
            else { continue }
            guard skipped > 0 else { return (runs, words, found) }
            // Cut only inside the first run; anything else stays as it was.
            var kept = runs
            let places = Words.ranges(in: kept[0].text[...])
            guard kept[0].rawXHTML == nil, places.count > skipped else { return nil }
            kept[0].text = String(kept[0].text[places[skipped].lowerBound...])
            return (kept, words, found)
        }
        return nil
    }

    /// A pattern for the marks at the start of the old text that the new
    /// text already ends with. Nil when it ends with a word.
    private static func closingMarks(after text: String) -> String? {
        guard let last = text.last(where: { !$0.isWhitespace }),
              !last.isLetter, !last.isNumber else { return nil }
        return "-–—".contains(last)
            ? #"^(\s*[–—-]|[.,;:!?…)\]”’»"'])+"# : #"^[.,;:!?…)\]”’»"']+"#
    }

    private static func endsInHyphen(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last, "-\u{2010}\u{AD}¬".contains(last) else { return false }
        return trimmed.dropLast().last?.isLetter == true
    }

    private static func withoutCutWord(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"[\p{L}\p{M}]+[-\x{2010}\x{AD}¬]\s*$"#, with: "",
            options: .regularExpression
        )
    }

    /// The contents of the last `<p>`, unless other text came after it and
    /// so it can't run on.
    private static func lastParagraph(in xhtml: String) -> Range<String.Index>? {
        guard let close = xhtml.range(of: "</p>", options: .backwards) else { return nil }
        let after = xhtml[close.upperBound...].replacingOccurrences(
            of: #"<(figure|table)\b[\s\S]*?</\1>"#, with: "",
            options: .regularExpression
        )
        guard Words.split(MarkedText.strippingTags(after)).isEmpty else { return nil }
        var end = close.lowerBound
        while let open = xhtml.range(
            of: "<p", options: .backwards, range: xhtml.startIndex..<end
        ) {
            end = open.lowerBound
            let next = xhtml[open.upperBound]
            guard next == ">" || next.isWhitespace else { continue }
            guard let tagEnd = xhtml.range(
                of: ">", range: open.upperBound..<close.lowerBound
            ) else { return nil }
            return tagEnd.upperBound..<close.lowerBound
        }
        return nil
    }

    private static func words(of block: Block) -> [String] {
        Words.split(block.plainText)
    }

    // MARK: - Figures

    /// The new blocks as XHTML, with the old pictures between them about
    /// as far down the page as they were.
    private static func keepingFigures(
        of old: String, in new: [Block], language: BCP47
    ) -> String {
        var parts = new.map { (words: words(of: $0), xhtml: XHTMLFragmentRenderer.render(
            blocks: [$0], language: language
        )) }
        let figures = old.matches(of: #"<figure\b[\s\S]*?</figure>"#)
        guard !figures.isEmpty else { return parts.map(\.xhtml).joined() }
        let total = max(1, MarkedText(old).words.count)
        let newTotal = parts.reduce(0) { $0 + $1.words.count }
        var placed: [(at: Int, xhtml: String)] = []
        for range in figures {
            let figure = String(old[range])
            let caption = MarkedText(figure).folded
            // The reader saw the caption as a paragraph.
            if let index = parts.firstIndex(where: {
                $0.words.count >= 2 && $0.words.count * 10 >= caption.count * 8
                    && Words.find($0.words, in: caption) != nil
            }) {
                placed.append((index, figure))
                parts[index].xhtml = ""
                continue
            }
            let above = MarkedText(String(old[..<range.lowerBound])).words.count
            let target = Double(above) / Double(total) * Double(newTotal)
            var seen = 0
            var index = 0
            while index < parts.count, Double(seen) + Double(parts[index].words.count) / 2 < target {
                seen += parts[index].words.count
                index += 1
            }
            placed.append((index, figure))
        }
        var out = ""
        for index in 0...parts.count {
            for figure in placed where figure.at == index { out += figure.xhtml + "\n" }
            if index < parts.count { out += parts[index].xhtml }
        }
        return out
    }

    // MARK: - Footnotes

    /// Without new notes the old ones stay, since their text may not be
    /// anywhere else.
    private static func replacingNotes(
        ofPage page: Int, in chapter: String, with notes: [Footnote], language: BCP47
    ) -> String {
        guard !notes.isEmpty else { return chapter }
        var out = chapter
        let fresh = Set(notes.map(\.id))
        for old in noteAsides(in: out).reversed() where old.page == page {
            let link = "href=\"#\(XMLEscape.attribute(old.id))\""
            guard fresh.contains(old.id) || !out.contains(link) else { continue }
            var end = old.range.upperBound
            if end < out.endIndex, out[end] == "\n" { end = out.index(after: end) }
            out.removeSubrange(old.range.lowerBound..<end)
        }
        let xhtml = notes.map {
            XHTMLFragmentRenderer.renderFootnote($0, language: language)
        }.joined()
        if let section = PageContentReplacer.notesSection(in: out),
           let open = out.range(of: ">", range: section..<out.endIndex),
           let close = out.range(of: "</section>", range: open.upperBound..<out.endIndex) {
            // In page order.
            if let next = noteAsides(in: out).first(where: {
                $0.page > page && $0.range.lowerBound > section
            }) {
                out.insert(contentsOf: xhtml, at: next.range.lowerBound)
            } else {
                out.insert(contentsOf: xhtml, at: close.lowerBound)
            }
        } else {
            let end = out.range(of: "</body>", options: [.caseInsensitive, .backwards])?
                .lowerBound ?? out.endIndex
            out.insert(
                contentsOf: XHTMLFragmentRenderer.notesSectionOpen + xhtml + "</section>\n",
                at: end
            )
        }
        return out
    }

    private static func noteAsides(
        in xhtml: String
    ) -> [(range: Range<String.Index>, id: String, page: Int)] {
        xhtml.matches(of: #"<aside\b[^>]*\bid="fn-p\d+-[^"]*"[^>]*>[\s\S]*?</aside>"#)
            .compactMap { range in
                guard let attribute = xhtml.range(
                    of: #"\bid="fn-p\d+-[^"]*""#, options: .regularExpression, range: range
                ) else { return nil }
                let id = xhtml[attribute].dropFirst(4).dropLast()
                guard let page = Int(id.dropFirst(4).prefix(while: \.isNumber)) else { return nil }
                return (range, String(id), page)
            }
    }

    private static func isWellFormed(_ xhtml: String) -> Bool {
        let parser = XMLParser(data: Data(xhtml.utf8))
        parser.shouldResolveExternalEntities = false
        return parser.parse()
    }
}

// MARK: - Words

/// XHTML with the places of its words.
private struct MarkedText {
    let source: String
    let words: [Range<String.Index>]
    let folded: [String]
    private let tags: [Range<String.Index>]

    init(_ source: String) {
        self.source = source
        tags = source.matches(of: #"<[^>]*>|&[#\w]+;"#)
        var words: [Range<String.Index>] = []
        var from = source.startIndex
        // A word may be split by a tag, but that is rare enough to count
        // as two.
        for tag in tags + [source.endIndex..<source.endIndex] {
            words += Words.ranges(in: source[from..<tag.lowerBound])
            from = tag.upperBound
        }
        self.words = words
        folded = words.map { Words.fold(source[$0]) }
    }

    static func strippingTags(_ xhtml: String) -> String {
        xhtml.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
    }

    /// The names of elements opened but not closed in `range`, or nil when
    /// one is closed that was opened before it.
    private func open(in range: Range<String.Index>) -> [Range<String.Index>]? {
        var open: [Range<String.Index>] = []
        for tag in tags where tag.lowerBound >= range.lowerBound && tag.upperBound <= range.upperBound {
            let text = source[tag]
            if text.hasPrefix("</") {
                guard open.popLast() != nil else { return nil }
            } else if text.hasPrefix("<"), !text.hasPrefix("<!"), !text.hasSuffix("/>") {
                open.append(tag)
            }
        }
        return open
    }

    func isBalanced(_ range: Range<String.Index>) -> Bool {
        open(in: range)?.isEmpty == true
    }

    /// Everything from `start` on, inside the same elements.
    func markup(from start: String.Index) -> String {
        let open = self.open(in: source.startIndex..<start) ?? []
        return open.map { String(source[$0]) }.joined() + source[start...]
    }
}

private enum Words {
    static func ranges(in text: Substring) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var start: String.Index?
        for index in text.indices {
            if text[index].isLetter || text[index].isNumber {
                if start == nil { start = index }
            } else if let from = start {
                out.append(from..<index)
                start = nil
            }
        }
        if let from = start { out.append(from..<text.endIndex) }
        return out
    }

    static func fold(_ word: Substring) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func split(_ text: String) -> [String] {
        ranges(in: text[...]).map { fold(text[$0]) }
    }

    /// Where `needle` stands in `hay`, allowing for the differences between
    /// two readings of the same page. A short needle must match exactly.
    static func find(
        _ needle: [String], in hay: [String],
        firstIsCut: Bool = false, lastIsCut: Bool = false
    ) -> Range<Int>? {
        guard !needle.isEmpty, !hay.isEmpty else { return nil }
        // Edit distance over words; the match may start anywhere.
        var cost = [Int](repeating: 0, count: hay.count + 1)
        var start = Array(0...hay.count)
        for (row, word) in needle.enumerated() {
            var next = [Int](repeating: row + 1, count: hay.count + 1)
            var nextStart = start
            for column in 1...hay.count {
                let other = hay[column - 1]
                let same = isSame(word, other)
                    || (firstIsCut && row == 0 && word.count >= 2 && other.hasSuffix(word))
                    || (lastIsCut && row == needle.count - 1 && word.count >= 2
                        && other.hasPrefix(word))
                let swap = cost[column - 1] + (same ? 0 : 1)
                next[column] = swap
                nextStart[column] = start[column - 1]
                if cost[column] + 1 < next[column] {
                    next[column] = cost[column] + 1
                    nextStart[column] = start[column]
                }
                if next[column - 1] + 1 < next[column] {
                    next[column] = next[column - 1] + 1
                    nextStart[column] = nextStart[column - 1]
                }
            }
            cost = next
            start = nextStart
        }
        // The last of equally good places.
        guard let end = (1...hay.count).reversed().min(by: { cost[$0] < cost[$1] })
        else { return nil }
        let allowed = needle.count < 4 ? 0 : needle.count * 3 / 10
        guard cost[end] <= allowed, start[end] < end else { return nil }
        return start[end]..<end
    }

    static func isSame(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let longest = max(a.count, b.count)
        guard longest >= 4, abs(a.count - b.count) <= longest / 4 else { return false }
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 1...max(1, a.count) where i <= a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...max(1, b.count) where j <= b.count {
                let swap = diagonal + (a[i - 1] == b[j - 1] ? 0 : 1)
                diagonal = row[j]
                row[j] = min(swap, row[j] + 1, row[j - 1] + 1)
            }
        }
        return row[b.count] <= longest / 4
    }
}

extension StringProtocol {
    /// Every match of a regular expression, in order.
    fileprivate func matches(of pattern: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = []
        var from = startIndex
        while from < endIndex, let found = range(
            of: pattern, options: .regularExpression, range: from..<endIndex
        ) {
            out.append(found)
            from = found.upperBound > from ? found.upperBound : index(after: from)
        }
        return out
    }
}
