import Foundation
import Document

/// Code syntax shared by the Markdown readers.
enum MarkdownCode {

    /// A fenced listing opening at `lines[start]`, and the index of the
    /// first line after it. A fence that is never closed runs to the end
    /// of the text, as in CommonMark. Nil when no fence opens there.
    static func fencedBlock(
        in lines: [String], at start: Int
    ) -> (block: Block?, next: Int)? {
        let opening = lines[start]
        let indent = opening.prefix { $0 == " " }.count
        let rest = opening.dropFirst(indent)
        guard let mark = rest.first, mark == "`" || mark == "~" else { return nil }
        let length = rest.prefix { $0 == mark }.count
        let info = rest.dropFirst(length).trimmingCharacters(in: .whitespaces)
        // "```x```" on one line is inline code.
        guard length >= 3, !info.contains("`") else { return nil }

        var body: [String] = []
        var i = start + 1
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.count >= length, line.allSatisfy({ $0 == mark }) { break }
            // A fence inside a list is indented along with its contents.
            let extra = lines[i].prefix(indent).prefix { $0 == " " }.count
            body.append(String(lines[i].dropFirst(extra)))
            i += 1
        }
        let text = body.joined(separator: "\n").trimmingBlankEdges()
        let language = info.split(separator: " ").first.map(String.init)
        return (
            text.isEmpty ? nil : .code(text: text, language: language),
            min(i + 1, lines.count)
        )
    }

    /// Split `text` at backtick spans. The spans become code runs; what
    /// lies between them goes to `prose`. Unmatched backticks stay text.
    static func splitInlineCode(
        _ text: String, prose: (String) -> [InlineRun]
    ) -> [InlineRun] {
        var out: [InlineRun] = []
        var pending = ""
        var rest = text[...]
        while let tick = rest.firstIndex(of: "`") {
            pending += rest[..<tick]
            let fence = rest[tick...].prefix { $0 == "`" }
            let after = rest[fence.endIndex...]
            guard let close = closingFence(length: fence.count, in: after) else {
                pending += fence
                rest = after
                continue
            }
            if !pending.isEmpty { out += prose(pending) }
            pending = ""
            var code = String(after[..<close.lowerBound])
            // One space each side only makes room for a backtick.
            if code.hasPrefix(" "), code.hasSuffix(" "),
               code.contains(where: { $0 != " " }) {
                code = String(code.dropFirst().dropLast())
            }
            out.append(InlineRun(code, isCode: true))
            rest = after[close.upperBound...]
        }
        pending += rest
        if !pending.isEmpty { out += prose(pending) }
        return out
    }

    private static func closingFence(
        length: Int, in text: Substring
    ) -> Range<String.Index>? {
        var from = text.startIndex
        while let tick = text[from...].firstIndex(of: "`") {
            let run = text[tick...].prefix { $0 == "`" }
            if run.count == length { return run.startIndex..<run.endIndex }
            from = run.endIndex
        }
        return nil
    }
}
