import Foundation
import Document

/// Links marks in the text to the notes of the same page.
///
/// `PageNotes` finds the notes. This type splits a note into its mark and
/// body, and turns the same mark after a word into a link to it.
///
/// Precision over recall, deliberately:
///   * markers are matched only against the markers parsed from
///     footnotes on the *same page*, so unknown digits (years,
///     section numbers) stay plain text;
///   * the inline match requires the marker to be glued to a
///     letter/punctuation on the left and followed by whitespace or
///     punctuation on the right — "page 11" doesn't match marker 11.
enum FootnoteLinker {

    /// One parsed footnote awaiting EPUB emission.
    struct Parsed: Sendable, Equatable {
        let marker: String
        let body: String
        let id: String           // "fn-p{page}-{marker}"
        /// What stands in the text: the marker, or its superscript form.
        let sign: String

        init(marker: String, body: String, id: String, sign: String? = nil) {
            self.marker = marker
            self.body = body
            self.id = id
            self.sign = sign ?? marker
        }
    }

    /// Splice noteref runs into a paragraph string. Returns the original
    /// text as a single run if no markers match (the common case for
    /// pages with footnotes — most paragraphs don't reference one).
    static func splice(
        text: String,
        footnotes: [Parsed],
        isItalic: Bool = false,
        isBold: Bool = false
    ) -> [InlineRun] {
        guard !footnotes.isEmpty, !text.isEmpty else {
            return [InlineRun(text, isItalic: isItalic, isBold: isBold)]
        }
        // Match longer markers first so "11" wins over "1" when both
        // exist on a page.
        let sortedMarkers = footnotes
            .sorted { $0.marker.count > $1.marker.count }

        var runs: [InlineRun] = []
        var cursor = text.startIndex

        // Walk left-to-right, finding the next match across all markers.
        while cursor < text.endIndex {
            var nextMatch: (range: Range<String.Index>, fn: Parsed)? = nil
            for fn in sortedMarkers {
                guard let r = nextInlineMatch(of: fn.sign, in: text, from: cursor) else {
                    continue
                }
                if let cur = nextMatch {
                    if r.lowerBound < cur.range.lowerBound {
                        nextMatch = (r, fn)
                    }
                } else {
                    nextMatch = (r, fn)
                }
            }
            guard let m = nextMatch else { break }
            if cursor < m.range.lowerBound {
                runs.append(InlineRun(
                    String(text[cursor..<m.range.lowerBound]),
                    isItalic: isItalic, isBold: isBold
                ))
            }
            // The noteref marker itself doesn't inherit emphasis —
            // the marker is structural, not part of the surrounding
            // body's typographic style.
            // The link is raised by the style sheet, so a superscript
            // goes back to an ordinary number.
            runs.append(InlineRun(
                String(text[m.range].map { PageNotes.plain($0) }),
                noterefId: m.fn.id
            ))
            cursor = m.range.upperBound
        }
        if cursor < text.endIndex {
            runs.append(InlineRun(
                String(text[cursor..<text.endIndex]),
                isItalic: isItalic, isBold: isBold
            ))
        }
        return runs.isEmpty
            ? [InlineRun(text, isItalic: isItalic, isBold: isBold)]
            : runs
    }

    /// Link the marks in a paragraph, heading, table or caption to `notes`,
    /// and add the ids of the notes that were found to `linked`.
    static func link(
        _ block: Block, to notes: [Parsed], linked: inout Set<String>
    ) -> Block {
        guard !notes.isEmpty else { return block }
        func linkRuns(_ runs: [InlineRun]) -> [InlineRun] {
            runs.flatMap { run -> [InlineRun] in
                guard !run.isCode else { return [run] }
                return splice(
                    text: run.text, footnotes: notes,
                    isItalic: run.isItalic, isBold: run.isBold
                )
            }
        }
        let out: Block
        let runs: [InlineRun]
        switch block {
        case .paragraph(let old):
            runs = linkRuns(old)
            out = .paragraph(runs: runs)
        case .heading(let level, let old):
            runs = linkRuns(old)
            out = .heading(level: level, runs: runs)
        case .table(let rows, let caption):
            let rows = rows.map { row in
                row.map { cell -> TableCell in
                    var cell = cell
                    cell.runs = linkRuns(cell.runs)
                    return cell
                }
            }
            out = .table(rows: rows, caption: linkRuns(caption))
            runs = out.inlineRuns
        default:
            return block
        }
        linked.formUnion(runs.compactMap(\.noterefId))
        return out
    }

    /// Build chapter-level Footnote values from per-page Parsed lists.
    static func footnotesForChapter(_ parsed: [Parsed]) -> [Footnote] {
        parsed.map { p in
            Footnote(
                id: p.id, marker: p.marker,
                runs: [InlineRun(p.body)]
            )
        }
    }

    // MARK: - parsing

    /// Strip the leading marker from a footnote string.
    /// Returns nil when no parseable marker is present.
    static func splitMarkerAndBody(_ text: String) -> (marker: String, body: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        // Numeric: "1.", "12)", "3 ", "5\u{00A0}" (NBSP)
        if let m = leadingNumericMatch(in: trimmed) {
            return m
        }
        // Symbolic single-char marker: * † ‡ § ¶ •
        if let first = trimmed.unicodeScalars.first,
           symbolicMarkers.contains(Character(first)) {
            let marker = String(Character(first))
            let after = trimmed.dropFirst()
            let body = String(after).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return nil }
            return (marker, body)
        }
        return nil
    }

    private static let symbolicMarkers: Set<Character> = ["*", "†", "‡", "§", "¶", "•"]

    /// Match a leading run of digits followed by a marker terminator.
    /// Accept "1.", "1)", "1 ", "1\u{00A0}", or bare digits if the next
    /// char is a capital letter (common in OCR: "1Foucault writes..." —
    /// the period after the marker got eaten).
    private static func leadingNumericMatch(in text: String) -> (marker: String, body: String)? {
        var idx = text.startIndex
        var digits = ""
        while idx < text.endIndex, text[idx].isNumber {
            digits.append(text[idx])
            idx = text.index(after: idx)
        }
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        guard idx < text.endIndex else { return nil }

        let after = text[idx]
        let bodyStart: String.Index
        switch after {
        case ".", ")", ":":
            bodyStart = text.index(after: idx)
        case " ", "\u{00A0}", "\t":
            bodyStart = text.index(after: idx)
        default:
            // Unpunctuated marker is acceptable only when the body looks
            // like prose: next char is a capital letter or quotation mark.
            // (Mid-sentence digits like "1968" are excluded by the
            // 3-digit cap above and by the bodyStart sanity check below.)
            if after.isUppercase || after == "\u{201C}" || after == "\"" || after == "'" {
                bodyStart = idx
            } else {
                return nil
            }
        }
        let body = text[bodyStart...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        return (digits, body)
    }

    // MARK: - inline matching

    /// Find the next inline occurrence of `marker` in `text` starting
    /// from `lower`. Precision-first rules:
    ///
    ///   * The character immediately *before* the marker must be a
    ///     letter or punctuation — not a digit (so "1968" doesn't
    ///     match marker "8") and not whitespace (so " 1 " in "page 1"
    ///     doesn't match marker "1").
    ///   * The character immediately *after* the marker must be
    ///     whitespace, punctuation, or end-of-string — not a digit
    ///     (so "12" doesn't match marker "1").
    ///   * Symbolic markers (*, †, …) may also follow a figure, or a
    ///     space after a word ("Liverpool *"), but still require the
    ///     right-side terminator.
    ///   * A superscript is a marker wherever it follows something, so
    ///     only a longer number rules it out.
    static func nextInlineMatch(
        of marker: String,
        in text: String,
        from lower: String.Index
    ) -> Range<String.Index>? {
        guard !marker.isEmpty, lower < text.endIndex else { return nil }
        func isRaisedDigit(_ character: Character) -> Bool {
            PageNotes.plain(character) != character
        }
        let isRaised = marker.allSatisfy(isRaisedDigit)
        var search = lower
        while search < text.endIndex {
            guard let r = text.range(of: marker, options: .literal, range: search..<text.endIndex)
            else { return nil }
            let leftOK: Bool
            if r.lowerBound == text.startIndex {
                // Marker at start of a string we were handed — almost
                // always a footnote body, not an inline reference.
                leftOK = false
            } else {
                let before = text.index(before: r.lowerBound)
                let prev = text[before]
                if isRaised {
                    leftOK = !prev.isWhitespace && !isRaisedDigit(prev)
                } else if marker.first?.isNumber == true {
                    leftOK = prev.isLetter
                        || prev == "."
                        || prev == ","
                        || prev == ";"
                        || prev == ":"
                        || prev == "!"
                        || prev == "?"
                        || prev == ")"
                        || prev == "]"
                        || prev == "\""
                        || prev == "'"
                        || prev == "\u{201D}"  // right double quote
                        || prev == "\u{2019}"  // right single quote
                } else {
                    // Symbolic marker — may appear after a word or figure
                    // with no intervening space, OR immediately after a
                    // space following one.
                    let isSpaced = prev.isWhitespace && before > text.startIndex
                        && (text[text.index(before: before)].isLetter
                            || text[text.index(before: before)].isNumber)
                    leftOK = isSpaced || prev.isLetter || prev.isNumber || prev == "." || prev == "," || prev == ";"
                        || prev == ":" || prev == "!" || prev == "?"
                        || prev == ")" || prev == "]" || prev == "\""
                        || prev == "'" || prev == "\u{201D}" || prev == "\u{2019}"
                }
            }
            let rightOK: Bool
            if r.upperBound == text.endIndex {
                rightOK = true
            } else {
                let next = text[r.upperBound]
                rightOK = isRaised && !isRaisedDigit(next)
                    || next.isWhitespace
                    || next == "."
                    || next == ","
                    || next == ";"
                    || next == ":"
                    || next == "!"
                    || next == "?"
                    || next == ")"
                    || next == "]"
                    || next == "\""
                    || next == "'"
                    || next == "\u{201D}"
                    || next == "\u{2019}"
                    // accept follow-on text glued to the marker iff the
                    // next char is uppercase (Vision sometimes drops
                    // the trailing space): "case.3In other words" → 3.
                    || next.isUppercase
            }
            if leftOK && rightOK {
                return r
            }
            search = text.index(after: r.lowerBound)
        }
        return nil
    }
}
