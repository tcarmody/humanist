import Foundation

/// The text of a section as a web page, which is how it is stored. Any
/// browser can show it, and an EPUB can take it as it is.
public enum DraftXHTML {

    public enum Failure: Error, LocalizedError {
        case notAPage

        public var errorDescription: String? { "The section's file can't be read." }
    }

    // MARK: - Writing

    /// `head` goes into the page's head as it is.
    static func page(_ blocks: [DraftBlock], title: String, head: String = "") -> String {
        var writer = Writer()
        let body = writer.body(blocks)
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE html>
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
            <head>
            <meta charset="UTF-8"/>
            <title>\(escaped(title))</title>\(head)
            </head>
            <body>
            \(body)
            </body>
            </html>

            """
    }

    private struct Writer {
        var notes: [[[DraftSpan]]] = []

        mutating func body(_ blocks: [DraftBlock]) -> String {
            var lines: [String] = []
            var container: String?
            for block in blocks {
                let (tag, element) = shape(of: block)
                if container != tag {
                    if let container { lines.append("</\(container)>") }
                    if let tag { lines.append("<\(tag)>") }
                    container = tag
                }
                let level = if case .listItem(_, let level) = block.kind, level > 0 {
                    " data-level=\"\(level)\""
                } else { "" }
                lines.append("<\(element)\(level)>\(inline(block.spans))</\(element)>")
            }
            if let container { lines.append("</\(container)>") }
            // A note can't hold a note, so these are all.
            for (index, note) in notes.enumerated() {
                let paragraphs = note.map { "<p>\(inline($0))</p>" }.joined()
                lines.append(
                    "<aside epub:type=\"footnote\" id=\"fn\(index + 1)\">\(paragraphs)</aside>"
                )
            }
            return lines.joined(separator: "\n")
        }

        /// What the block goes in, if anything, and its own element.
        private func shape(of block: DraftBlock) -> (String?, String) {
            switch block.kind {
            case .paragraph: (nil, "p")
            case .heading(let level): (nil, "h\(min(max(level, 1), 6))")
            case .quotation: ("blockquote", "p")
            case .listItem(let isNumbered, _): (isNumbered ? "ol" : "ul", "li")
            }
        }

        private mutating func inline(_ spans: [DraftSpan]) -> String {
            var out = ""
            for span in spans {
                if let note = span.note {
                    notes.append(note)
                    let number = notes.count
                    out += "<a epub:type=\"noteref\" href=\"#fn\(number)\">\(number)</a>"
                    continue
                }
                if let citation = span.citation {
                    // A link without words would be lost in an older version.
                    let text = citation.text.isEmpty ? "[source]" : citation.text
                    out += "<a href=\"\(DraftXHTML.escaped(citation.link))\">\(DraftXHTML.escaped(text))</a>"
                    continue
                }
                var text = DraftXHTML.look(span)
                if let link = span.link { text = "<a href=\"\(DraftXHTML.escaped(link))\">\(text)</a>" }
                out += text
            }
            return out
        }
    }

    /// The words in elements for what they look like, without the link.
    static func look(_ span: DraftSpan) -> String {
        var text = escaped(span.text).replacingOccurrences(of: "\n", with: "<br/>")
        for (look, open, close) in elements where span.look.contains(look) {
            text = "<\(open)>\(text)</\(close)>"
        }
        return text
    }

    private static let elements: [(DraftSpan.Look, String, String)] = [
        (.bold, "strong", "strong"), (.italic, "em", "em"),
        (.smallCaps, "span class=\"small-caps\"", "span"),
        (.superscript, "sup", "sup"), (.subscript, "sub", "sub"),
        (.struckOut, "s", "s"), (.underlined, "u", "u"),
    ]

    static func escaped(_ text: String) -> String {
        // XML has no way to write most control characters.
        String(text.unicodeScalars.filter {
            ($0.value >= 32 || $0 == "\n" || $0 == "\t") && $0.value != 0xFFFE && $0.value != 0xFFFF
        })
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - Reading

    static func document(_ page: Data) -> XMLDocument? {
        SpacedXML.document(page)
    }

    static func blocks(in document: XMLDocument?) throws -> [DraftBlock] {
        guard let body = document?.rootElement()?.child("body") else { throw Failure.notAPage }
        var reader = Reader()
        reader.collectNotes(in: body)
        reader.read(body, as: .paragraph)
        return reader.blocks
    }

    private struct Reader {
        var blocks: [DraftBlock] = []
        var notes: [String: [[DraftSpan]]] = [:]

        mutating func collectNotes(in body: XMLElement) {
            for case let element as XMLElement in body.children ?? []
            where element.localName == "aside" {
                guard let id = element.value(of: "id") else { continue }
                notes[id] = (element.children ?? []).compactMap { $0 as? XMLElement }
                    .map { DraftSpan.joined(spans(in: $0, look: [], link: nil)) }
            }
        }

        mutating func read(_ parent: XMLElement, as kind: DraftBlock.Kind) {
            for case let element as XMLElement in parent.children ?? [] {
                switch element.localName ?? "" {
                case "aside": continue
                case "blockquote": read(element, as: .quotation)
                case "ul": read(element, as: .listItem(isNumbered: false, level: 0))
                case "ol": read(element, as: .listItem(isNumbered: true, level: 0))
                case "section", "div", "article": read(element, as: kind)
                case let name where name.count == 2 && name.hasPrefix("h"):
                    guard let level = Int(name.dropFirst()) else { continue }
                    add(element, .heading(level))
                default:
                    if case .listItem(let isNumbered, _) = kind {
                        let level = element.value(of: "data-level").flatMap { Int($0) } ?? 0
                        add(element, .listItem(isNumbered: isNumbered, level: level))
                    } else {
                        add(element, kind)
                    }
                }
            }
        }

        private mutating func add(_ element: XMLElement, _ kind: DraftBlock.Kind) {
            blocks.append(.init(kind, DraftSpan.joined(spans(in: element, look: [], link: nil))))
        }

        private func spans(
            in element: XMLElement, look: DraftSpan.Look, link: String?
        ) -> [DraftSpan] {
            (element.children ?? []).flatMap { node -> [DraftSpan] in
                guard let child = node as? XMLElement else {
                    return node.kind == .text
                        ? [DraftSpan(SpacedXML.text(node), look, link: link)] : []
                }
                let name = child.localName ?? ""
                if name == "br" { return [DraftSpan("\n", look, link: link)] }
                if name == "a" {
                    let target = child.value(of: "href")
                    if child.value(of: "type") == "noteref" {
                        guard let target, let note = notes[String(target.dropFirst())] else {
                            return []
                        }
                        return [.note(note)]
                    }
                    if let target, let citation = Citation(
                        link: target, text: SpacedXML.text(child)
                    ) { return [.cite(citation)] }
                    return spans(in: child, look: look, link: target ?? link)
                }
                var look = look
                for (known, open, close) in DraftXHTML.elements where close == name {
                    if name != "span" || child.value(of: "class").map({ open.contains($0) }) == true {
                        look.insert(known)
                    }
                }
                return spans(in: child, look: look, link: link)
            }
        }
    }
}

extension XMLElement {
    /// An attribute's value by its name without the prefix.
    func value(of attribute: String) -> String? {
        attributes?.first { $0.localName == attribute }?.stringValue
    }

    /// Child elements with this name, without the prefix.
    func children(named name: String) -> [XMLElement] {
        (children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == name }
    }

    func child(_ name: String) -> XMLElement? { children(named: name).first }
}
