import Foundation
import ZIPFoundation

/// Reads a Word file, from Word, Google Docs, Scrivener or Ulysses, keeping
/// headings, emphasis, quotations, lists and notes.
public struct WordReader {

    public struct Draft: Equatable, Sendable {
        /// From a paragraph in the Title style, or the file's properties.
        public var title: String?
        public var author: String?
        public var blocks: [DraftBlock]
        /// What the file has that a draft can't hold.
        public var leftOut: LeftOut
    }

    public struct LeftOut: Equatable, Sendable {
        public var pictures = 0
        /// Their words are kept, one paragraph per cell.
        public var tables = 0
        public var comments = 0
        /// Changes that were tracked and not yet accepted. They are read as
        /// accepted.
        public var trackedChanges = 0
    }

    public enum Failure: Error, LocalizedError {
        case notWord

        public var errorDescription: String? { "This isn't a Word file that Humanist can read." }
    }

    private struct Style {
        var headingLevel: Int?
        var isTitle = false
        var isQuotation = false
        /// A line in a list of the contents, which the headings give anyway.
        var isContents = false
        var list: (id: String, level: Int)?
        /// Only of character styles, such as Emphasis.
        var look: DraftSpan.Look = []
    }

    private var styles: [String: Style] = [:]
    /// Whether a list is numbered, by list and level.
    private var numbered: [String: [Int: Bool]] = [:]
    private var links: [String: String] = [:]
    private var notes: [String: [[DraftSpan]]] = [:]
    private var leftOut = LeftOut()

    public static func read(_ url: URL) throws -> Draft {
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw Failure.notWord
        }
        return try read { path in
            guard let entry = archive[path] else { return nil }
            var data = Data()
            guard (try? archive.extract(entry) { data.append($0) }) != nil else { return nil }
            return data
        }
    }

    static func read(_ part: (String) -> Data?) throws -> Draft {
        func root(_ path: String) -> XMLElement? {
            part(path).flatMap {
                SpacedXML.document($0)?.rootElement()
            }
        }
        guard let body = root("word/document.xml")?.child("body") else { throw Failure.notWord }
        var reader = WordReader()
        if let styles = root("word/styles.xml") { reader.readStyles(styles) }
        if let lists = root("word/numbering.xml") { reader.readLists(lists) }
        // Links in notes have a list of their own.
        for (kind, name) in [("f", "footnotes"), ("e", "endnotes")] {
            guard let notes = root("word/\(name).xml") else { continue }
            reader.links = Self.links(root("word/_rels/\(name).xml.rels"))
            reader.readNotes(notes, kind: kind)
        }
        reader.links = Self.links(root("word/_rels/document.xml.rels"))

        var title: String?
        var blocks: [DraftBlock] = []
        for paragraph in reader.paragraphs(in: body) {
            guard !reader.isContents(paragraph) else { continue }
            let (block, isTitle) = reader.block(paragraph)
            guard !block.spans.isEmpty else { continue }
            if isTitle, title == nil, blocks.isEmpty { title = block.text } else { blocks.append(block) }
        }
        let properties = root("docProps/core.xml")
        func property(_ name: String) -> String? {
            let text = properties?.child(name)?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text?.isEmpty == false ? text : nil
        }
        return Draft(
            title: title ?? property("title"), author: property("creator"),
            blocks: blocks, leftOut: reader.leftOut
        )
    }

    // MARK: - Styles and lists

    private mutating func readStyles(_ root: XMLElement) {
        var elements: [String: XMLElement] = [:]
        for element in root.children(named: "style") {
            if let id = element.value(of: "styleId") { elements[id] = element }
        }
        for id in elements.keys {
            // From the most general style down to this one.
            var chain: [XMLElement] = [], next: String? = id
            while let current = next, let element = elements[current], chain.count < 20 {
                chain.insert(element, at: 0)
                next = element.child("basedOn")?.value(of: "val")
            }
            var style = Style()
            for element in chain {
                let name = element.child("name")?.value(of: "val")?.lowercased() ?? ""
                let properties = element.child("pPr")
                if name.hasPrefix("heading "), let level = Int(name.dropFirst(8)) {
                    style.headingLevel = level
                } else if let level = properties?.child("outlineLvl")?.number {
                    // 9 means body text.
                    style.headingLevel = level < 9 ? level + 1 : nil
                }
                if name == "title" { style.isTitle = true }
                if name.hasPrefix("toc ") { style.isContents = true }
                if ["quote", "intense quote", "block text", "block quote", "block quotation"]
                    .contains(name) { style.isQuotation = true }
                if let list = properties?.child("numPr"),
                   let listID = list.child("numId")?.value(of: "val") {
                    style.list = (listID, list.child("ilvl")?.number ?? 0)
                }
                if element.value(of: "type") == "character" {
                    style.look = Self.look(element.child("rPr"), from: style.look)
                }
            }
            styles[id] = style
        }
    }

    private mutating func readLists(_ root: XMLElement) {
        var kinds: [String: [Int: Bool]] = [:]
        for list in root.children(named: "abstractNum") {
            guard let id = list.value(of: "abstractNumId") else { continue }
            for level in list.children(named: "lvl") {
                guard let number = level.value(of: "ilvl").flatMap({ Int($0) }) else { continue }
                let format = level.child("numFmt")?.value(of: "val") ?? "decimal"
                kinds[id, default: [:]][number] = format != "bullet" && format != "none"
            }
        }
        for list in root.children(named: "num") {
            guard let id = list.value(of: "numId"),
                  let kind = list.child("abstractNumId")?.value(of: "val") else { continue }
            numbered[id] = kinds[kind]
        }
    }

    private static func links(_ root: XMLElement?) -> [String: String] {
        var out: [String: String] = [:]
        for link in root?.children(named: "Relationship") ?? []
        where link.value(of: "TargetMode") == "External" {
            if let id = link.value(of: "Id") { out[id] = link.value(of: "Target") }
        }
        return out
    }

    private mutating func readNotes(_ root: XMLElement, kind: String) {
        for note in (root.children ?? []).compactMap({ $0 as? XMLElement }) {
            // The line above the notes is a note too, with a type.
            guard let id = note.value(of: "id"),
                  note.value(of: "type").map({ $0 == "normal" }) ?? true else { continue }
            notes[kind + id] = paragraphs(in: note).map { block($0).0.spans }
                .filter { !$0.isEmpty }
        }
    }

    // MARK: - Text

    /// The paragraphs, also those in tables and in frames around text.
    private mutating func paragraphs(in parent: XMLElement) -> [XMLElement] {
        var out: [XMLElement] = []
        for case let element as XMLElement in parent.children ?? [] {
            switch element.localName {
            case "p": out.append(element)
            case "tbl":
                leftOut.tables += 1
                out += paragraphs(in: element)
            case "tr", "tc", "sdt", "sdtContent", "customXml", "ins", "moveTo", "smartTag":
                out += paragraphs(in: element)
            default: continue
            }
        }
        return out
    }

    private func isContents(_ paragraph: XMLElement) -> Bool {
        paragraph.child("pPr")?.child("pStyle")?.value(of: "val")
            .flatMap { styles[$0] }?.isContents ?? false
    }

    private mutating func block(_ paragraph: XMLElement) -> (DraftBlock, isTitle: Bool) {
        let properties = paragraph.child("pPr")
        let style = properties?.child("pStyle")?.value(of: "val").flatMap { styles[$0] } ?? Style()
        let spans = DraftSpan.trimmed(self.spans(in: paragraph, link: nil))
        if style.isTitle { return (.init(.paragraph, spans), true) }

        var level = style.headingLevel
        if let own = properties?.child("outlineLvl")?.number { level = own < 9 ? own + 1 : nil }
        if let level {
            // A heading is all bold anyway.
            let plain = spans.map { span in
                var span = span
                span.look.remove(.bold)
                return span
            }
            return (.init(.heading(min(level, 6)), DraftSpan.joined(plain)), false)
        }

        var list = style.list
        if let own = properties?.child("numPr"),
           let id = own.child("numId")?.value(of: "val") {
            list = (id, own.child("ilvl")?.number ?? 0)
        }
        if let list, list.id != "0" {
            let isNumbered = numbered[list.id]?[list.level] ?? false
            return (.init(.listItem(isNumbered: isNumbered, level: list.level), spans), false)
        }

        // Google Docs has no style for quotations. They are set in from the
        // left, by at least a quarter inch.
        let indent = properties?.child("ind")
        let left = (indent?.value(of: "left") ?? indent?.value(of: "start"))
            .flatMap { Int($0) } ?? 0
        let hanging = indent?.value(of: "hanging").flatMap { Int($0) } ?? 0
        let isSetIn = left >= 360 && hanging == 0
        return (.init(style.isQuotation || isSetIn ? .quotation : .paragraph, spans), false)
    }

    private mutating func spans(in parent: XMLElement, link: String?) -> [DraftSpan] {
        var out: [DraftSpan] = []
        for case let element as XMLElement in parent.children ?? [] {
            switch element.localName {
            case "r": out += run(element, link: link)
            case "hyperlink":
                let target = element.value(of: "id").flatMap { links[$0] }
                out += spans(in: element, link: target ?? link)
            case "ins", "moveTo":
                leftOut.trackedChanges += 1
                out += spans(in: element, link: link)
            case "del", "moveFrom": leftOut.trackedChanges += 1
            case "commentRangeStart": leftOut.comments += 1
            case "sdt", "sdtContent", "smartTag", "fldSimple", "customXml", "dir", "bdo":
                out += spans(in: element, link: link)
            default: continue
            }
        }
        return out
    }

    private mutating func run(_ run: XMLElement, link: String?) -> [DraftSpan] {
        let properties = run.child("rPr")
        let style = properties?.child("rStyle")?.value(of: "val").flatMap { styles[$0] }
        var look = Self.look(properties, from: style?.look ?? [])
        // Links are underlined by themselves.
        if link != nil { look.remove(.underlined) }
        var out: [DraftSpan] = []
        for case let element as XMLElement in run.children ?? [] {
            switch element.localName {
            case "t": out.append(DraftSpan(SpacedXML.text(element), look, link: link))
            case "tab": out.append(DraftSpan(" ", look, link: link))
            case "noBreakHyphen": out.append(DraftSpan("\u{2011}", look, link: link))
            case "br", "cr":
                // Breaks between pages and columns say nothing about the text.
                if element.value(of: "type").map({ $0 == "textWrapping" }) ?? true {
                    out.append(DraftSpan("\n", look, link: link))
                }
            case "footnoteReference", "endnoteReference":
                let kind = element.localName == "footnoteReference" ? "f" : "e"
                if let id = element.value(of: "id"), let note = notes[kind + id], !note.isEmpty {
                    out.append(.note(note))
                }
            case "drawing", "pict", "object", "AlternateContent": leftOut.pictures += 1
            default: continue
            }
        }
        return out
    }

    private static func look(
        _ properties: XMLElement?, from style: DraftSpan.Look
    ) -> DraftSpan.Look {
        guard let properties else { return style }
        var look = style
        func set(_ part: DraftSpan.Look, _ isOn: Bool?) {
            if let isOn { if isOn { look.insert(part) } else { look.remove(part) } }
        }
        func isOn(_ name: String) -> Bool? {
            properties.child(name).map {
                !["0", "false", "off", "none"].contains($0.value(of: "val") ?? "1")
            }
        }
        set(.bold, isOn("b"))
        set(.italic, isOn("i"))
        set(.smallCaps, isOn("smallCaps"))
        set(.struckOut, isOn("strike"))
        set(.underlined, isOn("u"))
        if let position = properties.child("vertAlign")?.value(of: "val") {
            set(.superscript, position == "superscript")
            set(.subscript, position == "subscript")
        }
        return look
    }
}

private extension XMLElement {
    /// The number in `w:val`.
    var number: Int? { value(of: "val").flatMap { Int($0) } }
}
