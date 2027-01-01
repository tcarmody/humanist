import Foundation

/// A text as the editor's page has it. Its keys are short, because a long
/// section is sent with every change; `Tools/writing-editor/src/blocks.js`
/// is the other side.
public enum DraftJSON {

    private struct Block: Codable {
        /// p, h, q or l: paragraph, heading, quotation, list item.
        var k: String
        /// Level.
        var n: Int?
        /// Numbered.
        var o: Bool?
        var s: [Span]
    }

    private struct Span: Codable {
        var t: String?
        /// `DraftSpan.Look`.
        var f: Int?
        var a: String?
        /// The lines of a note.
        var n: [[Span]]?
        /// The source of a citation, whose pages are `p`, and `t` its text.
        var c: String?
        var p: String?
    }

    public static func encode(_ blocks: [DraftBlock]) throws -> String {
        String(decoding: try JSONEncoder().encode(blocks.map(block)), as: UTF8.self)
    }

    public static func decode(_ json: String) throws -> [DraftBlock] {
        try JSONDecoder().decode([Block].self, from: Data(json.utf8)).map(block)
    }

    private static func block(_ block: DraftBlock) -> Block {
        let spans = block.spans.map(span)
        return switch block.kind {
        case .paragraph: Block(k: "p", s: spans)
        case .heading(let level): Block(k: "h", n: level, s: spans)
        case .quotation: Block(k: "q", s: spans)
        case .listItem(let isNumbered, let level): Block(k: "l", n: level, o: isNumbered, s: spans)
        }
    }

    private static func block(_ block: Block) -> DraftBlock {
        let kind: DraftBlock.Kind = switch block.k {
        case "h": .heading(block.n ?? 1)
        case "q": .quotation
        case "l": .listItem(isNumbered: block.o ?? false, level: block.n ?? 0)
        default: .paragraph
        }
        return DraftBlock(kind, DraftSpan.joined(block.s.map(span)))
    }

    private static func span(_ span: DraftSpan) -> Span {
        if let note = span.note { return Span(n: note.map { $0.map(self.span) }) }
        if let citation = span.citation {
            return Span(t: citation.text, c: citation.source.uuidString, p: citation.pages)
        }
        return Span(t: span.text, f: span.look.isEmpty ? nil : span.look.rawValue, a: span.link)
    }

    private static func span(_ span: Span) -> DraftSpan {
        if let note = span.n { return .note(note.map { DraftSpan.joined($0.map(self.span)) }) }
        if let source = span.c.flatMap(UUID.init) {
            return .cite(Citation(source, pages: span.p ?? "", text: span.t ?? ""))
        }
        return DraftSpan(span.t ?? "", .init(rawValue: span.f ?? 0), link: span.a)
    }
}
