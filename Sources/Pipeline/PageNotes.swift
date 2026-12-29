import CoreGraphics
import Foundation
import Document
import OCR

/// Finds the footnotes on a page that has no layout regions, by the mark
/// that opens each one (`*`, `†`, `‡`, `§` or `¶`) near the foot of the
/// page. Numbered notes are not recognised and stay in the text.
///
/// No line is ever lost. A note whose mark also appears in the text
/// becomes a linked footnote, and any other stays as a paragraph.
struct PageNotes {
    /// Notes start in the lowest part of the page.
    static let zone: CGFloat = 0.30
    static let marks: Set<Character> = ["*", "†", "‡", "§", "¶"]
    /// The next line of a note is at most this many line heights below.
    private static let maxLineStep: CGFloat = 2.5

    private struct Note {
        var mark: String
        var words: String
        var lines: [TextObservation]
        var box: CGRect

        var paragraph: Block {
            .paragraph(runs: [InlineRun("\(mark) \(words)")])
        }
    }

    /// The lines that belong to no note.
    let body: [TextObservation]
    private let notes: [Note]

    init(_ observations: [TextObservation]) {
        var notes: [Note] = []
        var taken: Set<Int> = []
        for (index, line) in Self.rows(of: observations).joined() {
            guard line.box.midY < Self.zone, !line.isCodeLine else { continue }
            if let (mark, words) = Self.opening(of: line.text) {
                notes.append(Note(mark: mark, words: words, lines: [line], box: line.box))
                taken.insert(index)
            } else if let owner = notes.lastIndex(where: { Self.continues($0.box, $0.lines, line) }) {
                notes[owner].words = Dehyphenation.join(notes[owner].words, line.text)
                notes[owner].lines.append(line)
                notes[owner].box = notes[owner].box.union(line.box)
                taken.insert(index)
            }
        }
        self.notes = notes
        body = observations.enumerated()
            .filter { !taken.contains($0.offset) }.map(\.element)
    }

    /// OCR may return one printed line in two pieces, and the right-hand
    /// one can sit a little higher.
    private static func rows(
        of observations: [TextObservation]
    ) -> [[(offset: Int, element: TextObservation)]] {
        var rows: [[(offset: Int, element: TextObservation)]] = []
        for line in observations.enumerated().sorted(by: {
            $0.element.box.midY > $1.element.box.midY
        }) {
            if let first = rows.last?.first?.element.box,
               first.midY - line.element.box.midY
                < min(first.height, line.element.box.height) / 2 {
                rows[rows.count - 1].append((line.offset, line.element))
            } else {
                rows.append([(line.offset, line.element)])
            }
        }
        return rows.map { $0.sorted { $0.element.box.minX < $1.element.box.minX } }
    }

    /// Nil for a section number such as "§ 65." and for a row of
    /// asterisks between scenes.
    static func opening(of text: String) -> (mark: String, words: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first, marks.contains(first) else { return nil }
        let mark = String(trimmed.prefix { $0 == first })
        let words = trimmed.dropFirst(mark.count).trimmingCharacters(in: .whitespaces)
        guard mark.count <= 3, words.contains(where: \.isLetter) else { return nil }
        if first == "§" || first == "¶", words.first?.isNumber == true { return nil }
        return (mark, words)
    }

    /// True for a line just below the note, in the same column.
    private static func continues(
        _ box: CGRect, _ lines: [TextObservation], _ next: TextObservation
    ) -> Bool {
        guard let last = lines.last else { return false }
        let height = max(last.box.height, next.box.height)
        return last.box.midY - next.box.midY <= maxLineStep * height
            && min(box.maxX, next.box.maxX) > max(box.minX, next.box.minX)
    }

    /// Links the notes to their marks in `blocks`, the rest of the page.
    /// `unlinked` holds the notes to keep as paragraphs.
    func link(
        in blocks: [Block], pageIndex: Int
    ) -> (blocks: [Block], footnotes: [Footnote], unlinked: [Block]) {
        guard !notes.isEmpty else { return (blocks, [], []) }
        // Two notes with one mark: which is meant where is a guess. They
        // may also be items of a list.
        let counts = Dictionary(notes.map { ($0.mark, 1) }, uniquingKeysWith: +)
        let parsed = notes.filter { counts[$0.mark] == 1 }.map {
            FootnoteLinker.Parsed(
                marker: $0.mark, body: $0.words, id: "fn-p\(pageIndex)-\($0.mark)"
            )
        }
        var linked: Set<String> = []
        let out = blocks.map { FootnoteLinker.link($0, to: parsed, linked: &linked) }
        let isLinked = Set(parsed.filter { linked.contains($0.id) }.map(\.marker))
        return (
            out,
            FootnoteLinker.footnotesForChapter(parsed.filter { isLinked.contains($0.marker) }),
            notes.filter { !isLinked.contains($0.mark) }.map(\.paragraph)
        )
    }
}
