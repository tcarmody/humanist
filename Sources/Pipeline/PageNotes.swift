import CoreGraphics
import Foundation
import Document
import OCR

/// Finds the footnotes on a page that has no layout regions, by the mark
/// that opens each one near the foot of the page or right under a table:
/// `*`, `†`, `‡`, `§`, `¶` or a number. A number counts only when the text
/// has it as a superscript, which `NoteMarkFinder` writes. Numbered lists
/// and lines that happen to start with a figure stay as they are.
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

    init(_ observations: [TextObservation], tables: [PageTable] = []) {
        let raised = Self.raisedNumbers(
            in: observations.map(\.text) + tables.flatMap(\.texts)
        )
        func opening(of line: TextObservation, after last: String?) -> (mark: String, words: String)? {
            // The number after the last note's opens a note of its own, even
            // if its mark was not found.
            if let numbered = Self.numberedOpening(of: line.text),
               raised.contains(numbered.number)
                || last.flatMap(Int.init) == numbered.number - 1 {
                return (String(numbered.number), numbered.words)
            }
            return Self.opening(of: line.text)
        }
        var notes: [Note] = []
        var taken: Set<Int> = []
        for (index, line) in Self.rows(of: observations).joined() {
            guard !line.isCodeLine else { continue }
            let isAtFoot = line.box.midY < Self.zone
            if let (mark, words) = opening(of: line, after: notes.last?.mark),
               isAtFoot || tables.contains(where: { $0.isRightAbove(line, mark: mark) }) {
                notes.append(Note(mark: mark, words: words, lines: [line], box: line.box))
                taken.insert(index)
            } else if isAtFoot, let owner = notes.lastIndex(where: { Self.continues($0.box, $0.lines, line) }) {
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

    // MARK: - Numbers

    /// "1 See above", "1. See above" or "¹See above".
    static func numberedOpening(of text: String) -> (number: Int, words: String)? {
        guard let (marker, words) = FootnoteLinker.splitMarkerAndBody(text),
              let number = Int(String(marker.map(plain))),
              words.contains(where: \.isLetter) else { return nil }
        return (number, words)
    }

    private static let superscripts = Array("⁰¹²³⁴⁵⁶⁷⁸⁹")

    /// A superscript digit as an ordinary one; anything else as it is.
    static func plain(_ character: Character) -> Character {
        superscripts.firstIndex(of: character).map { Character(String($0)) } ?? character
    }

    /// A number in superscript digits.
    static func raised(_ number: Int) -> String {
        String(String(number).compactMap { $0.wholeNumberValue.map { superscripts[$0] } })
    }

    /// The word without the punctuation that closes it.
    static func withoutClosing(_ word: String) -> String {
        var word = word
        while let last = word.last, ".,;:!?)]}'’\"”".contains(last) { word.removeLast() }
        return word
    }

    /// The superscript numbers that stand after a word. The one that opens
    /// a note stands before one.
    private static func raisedNumbers(in texts: [String]) -> Set<Int> {
        var out: Set<Int> = []
        for text in texts {
            var digits = "", isAfterWord = false
            var last: Character = " "
            for character in text + " " {
                if superscripts.contains(character) {
                    if digits.isEmpty { isAfterWord = !last.isWhitespace }
                    digits.append(plain(character))
                } else {
                    if isAfterWord, let number = Int(digits) { out.insert(number) }
                    digits = ""
                    isAfterWord = false
                }
                last = character
            }
        }
        return out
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
                marker: $0.mark, body: $0.words, id: "fn-p\(pageIndex)-\($0.mark)",
                sign: Int($0.mark).map(Self.raised)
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
