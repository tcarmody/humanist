import Foundation
import CoreGraphics
import Document
import Layout

/// Reads whole pages with Surya 2.5 on this Mac. No key, no cost, and
/// nothing leaves the computer, so it also works in Private mode.
///
/// On 45 scanned test pages it got 3.7% of characters wrong, against 36%
/// for Apple Vision, mostly thanks to columns and tables. It takes about
/// 10 to 20 seconds a page, and it can write a wrong digit or repeat a
/// passage without any sign of doubt.
struct Surya2PageOCREngine: PageOCREngine {
    static let id = "surya-2.5"
    let reader: any Surya2PageReading

    var providerId: String { Self.id }
    var concurrentPages: Int? { Surya2Connection.concurrentPages }
    var findsPictures: Bool { true }

    enum Failure: Error, LocalizedError {
        case imageNotSaved
        /// Part of the page came back empty.
        case incompletePage

        var errorDescription: String? {
            switch self {
            case .imageNotSaved: return "Couldn't save the page image."
            case .incompletePage: return "Surya 2.5 couldn't read all of the page."
            }
        }
    }

    func recognize(
        pageImage: CGImage, pageIndex: Int, languages: [BCP47]
    ) async throws -> ClaudePageResult {
        guard let png = FigureExtractor.encodePNG(pageImage) else {
            throw Failure.imageNotSaved
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("surya2-\(UUID().uuidString).png")
        try png.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let page = try await reader.readPage(imageURL: url)
        // The caller then reads the page with another engine, which
        // beats silently leaving a gap.
        guard !page.blocks.contains(where: \.failed) else {
            throw Failure.incompletePage
        }
        return Surya2PageConverter.result(for: page, pageIndex: pageIndex)
    }
}

/// Turns Surya 2.5's labelled HTML blocks into the book's own blocks.
enum Surya2PageConverter {
    private static let skipped: Set<String> = ["PageHeader", "PageFooter", "BlankPage"]
    private static let pictures: Set<String> = ["Picture", "Figure", "Diagram"]

    static func result(for page: Surya2Page, pageIndex: Int) -> ClaudePageResult {
        var body: [Block] = []
        var notes: [FootnoteLinker.Parsed] = []
        for block in page.blocks where !skipped.contains(block.label) {
            let html = prepare(block.html)
            switch block.label {
            case "Footnote":
                for text in blocks(from: html).map(plainText) {
                    if let (marker, words) = FootnoteLinker.splitMarkerAndBody(text),
                       !notes.contains(where: { $0.marker == marker }) {
                        notes.append(.init(
                            marker: marker, body: words,
                            id: "fn-p\(pageIndex)-\(marker)"
                        ))
                    } else if let last = notes.popLast() {
                        // A second paragraph of the same note.
                        notes.append(.init(
                            marker: last.marker, body: last.body + " " + text, id: last.id
                        ))
                    } else {
                        body.append(.paragraph(runs: [InlineRun(text)]))
                    }
                }
            case "SectionHeader":
                body += blocks(from: html).map { block in
                    guard case .paragraph(let runs) = block else { return block }
                    return .heading(level: 2, runs: runs)
                }
            case "TableOfContents":
                // Lines, so that chapter titles can still be found in it.
                body += blocks(from: html).flatMap { block -> [Block] in
                    guard case .table(let rows, _) = block else { return [block] }
                    return rows.map { row in
                        row.map { $0.runs.map(\.text).joined() }
                            .filter { !$0.isEmpty }.joined(separator: " ")
                    }
                    .filter { !$0.isEmpty }
                    .map { .paragraph(runs: [InlineRun($0)]) }
                }
            default:
                body += blocks(from: html)
            }
        }

        var linked: Set<String> = []
        body = body.map { link($0, to: notes, linked: &linked) }
        // A note that nothing points to would be hidden in the EPUB.
        for note in notes where !linked.contains(note.id) {
            body.append(.paragraph(runs: [InlineRun("\(note.marker) \(note.body)")]))
        }
        return ClaudePageResult(
            blocks: body,
            footnotes: notes.filter { linked.contains($0.id) }.map {
                Footnote(id: $0.id, marker: $0.marker, runs: [InlineRun($0.body)])
            },
            pictures: page.blocks.filter { pictures.contains($0.label) }.map(\.box)
        )
    }

    private static func link(
        _ block: Block, to notes: [FootnoteLinker.Parsed], linked: inout Set<String>
    ) -> Block {
        guard !notes.isEmpty else { return block }
        func splice(_ runs: [InlineRun]) -> [InlineRun] {
            runs.flatMap { run -> [InlineRun] in
                guard !run.isCode else { return [run] }
                return FootnoteLinker.splice(
                    text: run.text, footnotes: notes,
                    isItalic: run.isItalic, isBold: run.isBold
                )
            }
        }
        let out: Block
        let runs: [InlineRun]
        switch block {
        case .paragraph(let old):
            runs = splice(old)
            out = .paragraph(runs: runs)
        case .heading(let level, let old):
            runs = splice(old)
            out = .heading(level: level, runs: runs)
        default:
            return block
        }
        linked.formUnion(runs.compactMap(\.noterefId))
        return out
    }

    // MARK: - HTML

    private static func plainText(_ block: Block) -> String {
        switch block {
        case .paragraph(let runs), .heading(_, let runs):
            return runs.map(\.text).joined()
        case .code(let text, _):
            return text
        case .table(let rows, _):
            return rows.map { row in
                row.map { $0.runs.map(\.text).joined() }.joined(separator: " ")
            }.joined(separator: " ")
        default:
            return ""
        }
    }

    /// Formulas arrive as LaTeX inside `<math>`, which is not MathML.
    /// Turn them into readable text, and drop characters XML forbids.
    private static func prepare(_ html: String) -> String {
        let clean = String(String.UnicodeScalarView(html.unicodeScalars.filter {
            $0.value >= 0x20 || $0 == "\n" || $0 == "\t"
        }))
        return replace(#"<math\b[^>]*>([\s\S]*?)</math>"#, in: clean) { groups in
            escape(LaTeXText.readable(LandingAIParse.decodeEntities(groups[1])))
        }
    }

    /// Blocks for one stretch of HTML. Tables are read on their own,
    /// everything between them as prose.
    static func blocks(from html: String) -> [Block] {
        var out: [Block] = []
        var rest = html[...]
        while let table = rest.range(
            of: #"<table\b[^>]*>[\s\S]*?</table>"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            out += prose(from: String(rest[..<table.lowerBound]))
            out += self.table(from: String(rest[table]))
            rest = rest[table.upperBound...]
        }
        return out + prose(from: String(rest))
    }

    private static func table(from html: String) -> [Block] {
        guard let rows = LandingAIParse.parseHTMLTable(html) else {
            return prose(from: LandingAIParse.cellText(html))
        }
        var caption = ""
        _ = replace(#"<caption\b[^>]*>([\s\S]*?)</caption>"#, in: html) { groups in
            caption = LandingAIParse.cellText(groups[1])
            return ""
        }
        // The parser guesses a heading row when none is marked.
        let hasHeadings = html.range(
            of: #"<th[\s>]"#, options: [.regularExpression, .caseInsensitive]
        ) != nil
        return [.table(
            rows: hasHeadings ? rows : rows.map { row in
                row.map {
                    TableCell(
                        runs: $0.runs, isHeader: false,
                        rowspan: $0.rowspan, colspan: $0.colspan
                    )
                }
            },
            caption: LandingAIParse.plainRuns(caption)
        )]
    }

    private static func prose(from html: String) -> [Block] {
        let plain = LandingAIParse.cellText(html)
        guard !plain.isEmpty else { return [] }
        var source = withoutLists(html)
        if source.range(
            of: #"<(p|h[1-6]|pre)[\s>]"#, options: [.regularExpression, .caseInsensitive]
        ) == nil {
            source = "<p>\(source)</p>"
        }
        let blocks = PageXHTMLParser().parse(source, pageIndex: 0).blocks
        // Text outside any paragraph is dropped by the parser. Keep the
        // words and give up the structure when that would lose some.
        func letters(_ text: String) -> Int {
            text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count
        }
        let kept = blocks.map { letters(plainText($0)) }.reduce(0, +)
        guard kept * 100 >= letters(plain) * 97 else {
            return [.paragraph(runs: [InlineRun(plain)])]
        }
        return blocks
    }

    /// The book has no list blocks. Each item becomes a paragraph that
    /// starts with its bullet or number.
    private static func withoutLists(_ html: String) -> String {
        guard html.range(of: "<li", options: .caseInsensitive) != nil,
              let tags = try? NSRegularExpression(
                  pattern: #"<(/?)(ul|ol|li|p)\b([^>]*)>"#, options: .caseInsensitive
              )
        else { return html }
        var out = ""
        var cursor = html.startIndex
        /// Next number of each open list; nil for bullets.
        var lists: [Int?] = []
        var isOpen = false
        func close() {
            if isOpen { out += "</p>" }
            isOpen = false
        }
        for match in tags.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html),
                  let nameRange = Range(match.range(at: 2), in: html) else { continue }
            let isEnd = match.range(at: 1).length > 0
            let name = html[nameRange].lowercased()
            out += html[cursor..<range.lowerBound]
            cursor = range.upperBound
            switch name {
            case "ul", "ol":
                close()
                if isEnd {
                    _ = lists.popLast()
                } else {
                    lists.append(name == "ol" ? 1 : nil)
                }
            case "li":
                close()
                guard !isEnd else { break }
                out += "<p>"
                isOpen = true
                let next = LandingAIParse.cellText(String(html[cursor...].prefix(80)))
                // The page's own marker is often part of the text.
                let isMarked = next.range(
                    of: #"^([•\-–—*]|\(?[0-9]+[.)]|\(?[A-Za-z][.)]\s)"#,
                    options: .regularExpression
                ) != nil
                if case .some(.some(let number)) = lists.last {
                    lists[lists.count - 1] = number + 1
                    if !isMarked { out += "\(number). " }
                } else if !isMarked {
                    out += "• "
                }
            default:
                // Paragraph tags inside an item would end it early.
                if lists.isEmpty { out += html[range] } else if isEnd { out += " " }
            }
        }
        close()
        return out + html[cursor...]
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func replace(
        _ pattern: String, in text: String, with replacement: ([String]) -> String
    ) -> String {
        LaTeXText.replace(pattern, in: text, with: replacement)
    }
}

/// Makes short LaTeX formulas readable as plain text: `\frac{1}{2}`
/// becomes `1/2`, `x^{2}` becomes `x²`. Anything it doesn't know stays
/// as LaTeX.
enum LaTeXText {
    private static let symbols: [String: String] = [
        "times": "×", "div": "÷", "pm": "±", "cdot": "·", "cdots": "⋯",
        "ldots": "…", "dots": "…", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥",
        "neq": "≠", "ne": "≠", "approx": "≈", "equiv": "≡", "sim": "∼",
        "infty": "∞", "sum": "∑", "prod": "∏", "int": "∫", "partial": "∂",
        "to": "→", "rightarrow": "→", "leftarrow": "←", "degree": "°",
        "circ": "°", "prime": "′", "dagger": "†", "ddagger": "‡",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "lambda": "λ", "mu": "μ",
        "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ",
        "phi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "Gamma": "Γ",
        "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Sigma": "Σ", "Phi": "Φ",
        "Psi": "Ψ", "Omega": "Ω", "quad": " ", "qquad": " ", "left": "",
        "right": "", "displaystyle": "", "pounds": "£", "S": "§", "P": "¶",
    ]
    private static let raised = Dictionary(uniqueKeysWithValues: zip("0123456789+-n", "⁰¹²³⁴⁵⁶⁷⁸⁹⁺⁻ⁿ"))
    private static let lowered = Dictionary(uniqueKeysWithValues: zip("0123456789+-", "₀₁₂₃₄₅₆₇₈₉₊₋"))

    static func readable(_ latex: String) -> String {
        var text = latex.trimmingCharacters(in: .whitespacesAndNewlines)
        // A lone raised mark is a footnote reference, not a formula.
        if let mark = text.range(
            of: #"^(\{\})?\^\{?[^{}^_\\]{1,3}\}?$"#, options: .regularExpression
        ) {
            return String(text[mark].filter { !"{}^".contains($0) })
        }
        text = replace(
            #"\\(?:text|textbf|textit|mathrm|mathbf|mathit|operatorname)\s*\{([^{}]*)\}"#, in: text
        ) { $0[1] }
        // Innermost first, so that nested formulas unfold.
        for _ in 0..<4 {
            text = replace(
                #"\\[dt]?frac\s*\{([^{}\\]*)\}\s*\{([^{}\\]*)\}"#, in: text
            ) { groups in
                func part(_ side: String) -> String {
                    side.contains(where: { "+-− ".contains($0) }) ? "(\(side))" : side
                }
                return part(groups[1]) + "/" + part(groups[2])
            }
            text = replace(#"\\sqrt\s*\{([^{}\\]*)\}"#, in: text) { "√(\($0[1]))" }
            text = script("^", raised, in: text)
            text = script("_", lowered, in: text)
            text = replace(#"\\([A-Za-z]+)[ ]?"#, in: text) { groups in
                symbols[groups[1]] ?? groups[0]
            }
        }
        text = replace(#"\^([°′†‡])"#, in: text) { $0[1] }
        return replace(#"\\([%$&#_{},;: ])"#, in: text) { groups in
            ",;: ".contains(groups[1]) ? " " : groups[1]
        }
    }

    /// Superscripts and subscripts that Unicode has characters for.
    private static func script(
        _ sign: String, _ characters: [Character: Character], in text: String
    ) -> String {
        replace("\\" + sign + #"(?:\{([^{}\\]*)\}|([0-9]))"#, in: text) { groups in
            let inner = groups[1].isEmpty ? groups[2] : groups[1]
            let mapped = inner.compactMap { characters[$0] }
            if !inner.isEmpty, mapped.count == inner.count { return String(mapped) }
            return inner.count == 1 ? sign + inner : sign + "(\(inner))"
        }
    }

    /// Replaces every match. The closure gets the whole match and its
    /// groups; a group that took no part is empty.
    static func replace(
        _ pattern: String, in text: String, with replacement: ([String]) -> String
    ) -> String {
        guard let expression = try? NSRegularExpression(
            pattern: pattern, options: .caseInsensitive
        ) else { return text }
        var out = ""
        var cursor = text.startIndex
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            out += text[cursor..<range.lowerBound]
            out += replacement((0..<match.numberOfRanges).map { group in
                Range(match.range(at: group), in: text).map { String(text[$0]) } ?? ""
            })
            cursor = range.upperBound
        }
        return out + text[cursor...]
    }
}
