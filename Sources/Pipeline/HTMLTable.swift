import Document
import Foundation

/// Reads the HTML tables that Surya 2.5 writes.
enum HTMLTable {
    /// The first `<table>` in `html`. `<th>` cells are headers; when
    /// there are none, the rows covered by the first row's cells are.
    static func parse(
        _ html: String
    ) -> [[TableCell]]? {
        guard let tableRange = html.range(
            of: #"<table\b[^>]*>[\s\S]*?</table>"#,
            options: [.regularExpression, .caseInsensitive]
        ) else { return nil }
        let table = String(html[tableRange])
        let rowPattern = try! NSRegularExpression(
            pattern: #"<tr\b[^>]*>([\s\S]*?)</tr>"#, options: [.caseInsensitive]
        )
        let cellPattern = try! NSRegularExpression(
            pattern: #"<(td|th)\b([^>]*)>([\s\S]*?)</\1>"#, options: [.caseInsensitive]
        )
        func group(_ m: NSTextCheckingResult, _ i: Int, in s: String) -> String {
            guard let r = Range(m.range(at: i), in: s) else { return "" }
            return String(s[r])
        }
        func span(_ name: String, in attrs: String) -> Int {
            guard let r = attrs.range(
                of: name + #"\s*=\s*["']?(\d+)"#,
                options: [.regularExpression, .caseInsensitive]
            ) else { return 1 }
            let digits = attrs[r].filter(\.isNumber)
            return max(1, Int(digits) ?? 1)
        }
        var raw: [[(isTH: Bool, text: String, rowspan: Int, colspan: Int)]] = []
        let ns = table as NSString
        for rowMatch in rowPattern.matches(in: table, range: NSRange(location: 0, length: ns.length)) {
            let rowHTML = group(rowMatch, 1, in: table)
            let rns = rowHTML as NSString
            let cells = cellPattern.matches(
                in: rowHTML, range: NSRange(location: 0, length: rns.length)
            ).map { m in
                let attrs = group(m, 2, in: rowHTML)
                return (
                    isTH: group(m, 1, in: rowHTML).lowercased() == "th",
                    text: cellText(group(m, 3, in: rowHTML)),
                    rowspan: span("rowspan", in: attrs),
                    colspan: span("colspan", in: attrs)
                )
            }
            if !cells.isEmpty { raw.append(cells) }
        }
        guard !raw.isEmpty else { return nil }
        let anyTH = raw.contains { $0.contains { $0.isTH } }
        let headerRows = raw[0].map(\.rowspan).max() ?? 1
        return raw.enumerated().map { (i, row) in
            row.map { c in
                TableCell(
                    runs: plainRuns(c.text),
                    isHeader: anyTH ? c.isTH : i < headerRows,
                    rowspan: c.rowspan,
                    colspan: c.colspan
                )
            }
        }
    }

    static func plainRuns(_ text: String) -> [InlineRun] {
        text.isEmpty ? [] : [InlineRun(text)]
    }

    /// Cell content as plain text: `<br>` becomes a space, other tags
    /// are dropped, entities decoded, whitespace collapsed.
    static func cellText(_ raw: String) -> String {
        var t = raw.replacingOccurrences(
            of: #"<br\s*/?>"#, with: " ", options: [.regularExpression, .caseInsensitive]
        )
        t = t.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        t = decodeEntities(t)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Decode the HTML entities an HTML table cell can carry: the five
    /// named XML ones, `&nbsp;`, and numeric `&#N;` / `&#xH;`.
    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var rest = s[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[rest.startIndex..<amp]
            let tail = rest[amp...]
            guard let semi = tail.firstIndex(of: ";"),
                  tail.distance(from: amp, to: semi) <= 10 else {
                out.append("&")
                rest = rest[rest.index(after: amp)...]
                continue
            }
            let name = String(tail[tail.index(after: amp)..<semi])
            var decoded: String?
            switch name {
            case "amp": decoded = "&"
            case "lt": decoded = "<"
            case "gt": decoded = ">"
            case "quot": decoded = "\""
            case "apos", "#39": decoded = "'"
            case "nbsp": decoded = "\u{00A0}"
            default:
                if name.hasPrefix("#x") || name.hasPrefix("#X"),
                   let v = UInt32(name.dropFirst(2), radix: 16),
                   let u = Unicode.Scalar(v) {
                    decoded = String(Character(u))
                } else if name.hasPrefix("#"),
                          let v = UInt32(name.dropFirst()),
                          let u = Unicode.Scalar(v) {
                    decoded = String(Character(u))
                }
            }
            if let decoded {
                out += decoded
                rest = rest[rest.index(after: semi)...]
            } else {
                out.append("&")
                rest = rest[rest.index(after: amp)...]
            }
        }
        out += rest
        return out
    }
}
