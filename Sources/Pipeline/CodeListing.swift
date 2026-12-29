import CoreGraphics
import Document
import Foundation
import OCR

/// Rebuilds code from lines whose fixed-width type was measured.
enum CodeListing {

    /// One listing from consecutive lines in reading order. PDF text
    /// has no leading spaces and no blank lines; both are recovered from
    /// where the lines sit.
    static func block(from lines: [TextObservation]) -> Block? {
        // Pieces of one printed line go back on one row.
        var rows: [[TextObservation]] = []
        for line in lines {
            if let last = rows.last?.first,
               abs(last.box.midY - line.box.midY) < 0.5 * min(last.box.height, line.box.height) {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }
        let left = lines.map(\.box.minX).min() ?? 0
        let widths = lines.compactMap(columnWidth).sorted()
        guard !widths.isEmpty else { return nil }
        let column = widths[widths.count / 2]

        let steps = zip(rows, rows.dropFirst())
            .map { $0[0].box.midY - $1[0].box.midY }
        // The tightest common spacing is one line; blank lines are wider.
        let spacing = steps.sorted().dropFirst(steps.count / 4).first ?? 0

        var out: [String] = []
        for (i, row) in rows.enumerated() {
            if i > 0, spacing > 0 {
                let skipped = Int((steps[i - 1] / spacing).rounded()) - 1
                out += Array(repeating: "", count: max(0, min(skipped, 2)))
            }
            var text = ""
            for piece in row {
                let start = Int(((piece.box.minX - left) / column).rounded())
                text += String(
                    repeating: " ",
                    count: min(200, max(text.isEmpty ? 0 : 1, start - text.count))
                )
                text += piece.text
            }
            out.append(text)
        }
        let text = out.joined(separator: "\n").trimmingBlankEdges()
        return text.isEmpty ? nil : .code(text: text, language: nil)
    }

    private static func columnWidth(_ line: TextObservation) -> CGFloat? {
        guard case .line(let width) = line.fixedPitch, width > 0 else { return nil }
        return CGFloat(width)
    }

    /// Join the lines of a paragraph, keeping code inside it apart from
    /// the prose. A word split by a hyphen is rejoined only where both
    /// halves are prose: `--dry-` + `run` needs its hyphen.
    static func joinRuns(_ lines: [TextObservation]) -> [InlineRun] {
        var out: [InlineRun] = []
        for line in lines {
            var next = runs(of: line)
            guard !next.isEmpty else { continue }
            guard let last = out.last else {
                out = next
                continue
            }
            if last.hasSameStyle(as: next[0]), !last.isCode {
                out[out.count - 1].text = Dehyphenation.join(last.text, next[0].text)
                // `join` trims; put back the space before a code word.
                if next.count > 1, next[0].text.last?.isWhitespace == true {
                    out[out.count - 1].text += " "
                }
                next.removeFirst()
            } else if last.isCode, next[0].isCode {
                out.append(InlineRun(" "))
            } else if last.isCode {
                next[0].text = " " + next[0].text
            } else {
                out[out.count - 1].text += " "
            }
            out += next
        }
        return out
    }

    private static func runs(of line: TextObservation) -> [InlineRun] {
        func run(_ text: String, code: Bool) -> InlineRun {
            InlineRun(
                text, isItalic: line.isItalic, isBold: line.isBold, isCode: code
            )
        }
        let spans: [Range<Int>]
        switch line.fixedPitch {
        case .line: return line.text.isEmpty ? [] : [run(line.text, code: true)]
        case .spans(let ranges): spans = ranges.sorted { $0.lowerBound < $1.lowerBound }
        case nil: spans = []
        }
        let characters = Array(line.text)
        var out: [InlineRun] = []
        var at = 0
        for span in spans where span.lowerBound >= at && span.upperBound <= characters.count {
            if at < span.lowerBound {
                out.append(run(String(characters[at..<span.lowerBound]), code: false))
            }
            out.append(run(String(characters[span]), code: true))
            at = span.upperBound
        }
        if at < characters.count {
            out.append(run(String(characters[at...]), code: false))
        }
        return out
    }
}
