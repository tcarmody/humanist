import Foundation

/// What a chat is told about a draft, so that a question about "this
/// section" can be answered.
public struct DraftBrief: Equatable, Sendable {
    /// The outline, the text of the part asked about, and what was gathered
    /// for it.
    public let text: String
    /// What that part is about, in a few words, to look for passages with.
    public let subject: String

    /// - Parameters:
    ///   - part: The section asked about, with everything inside it. Nil for
    ///     the whole draft.
    ///   - limit: Characters of the draft's text to give at most. Of a
    ///     longer one, each section gives its beginning.
    public init(
        of project: WritingProject, part: UUID?, texts: [UUID: [DraftBlock]], limit: Int = 24_000
    ) {
        let items = project.itemsInOrder
        let inside = part.map { Set(project.below($0)) }
        let chosen = items.filter { inside?.contains($0.id) ?? true }
        func name(_ item: OutlineItem) -> String {
            item.title.value.isEmpty ? "Untitled" : item.title.value
        }

        var outline: [String] = []
        func add(_ nodes: [WritingProject.Node], depth: Int) {
            for node in nodes {
                let words = (texts[node.id] ?? []).wordCount
                var line = String(repeating: "  ", count: depth) + "- \(name(node.item)) (\(words) words)"
                if node.id == part { line += " [THE SECTION ASKED ABOUT]" }
                let synopsis = node.item.synopsis.value.trimmingCharacters(in: .whitespacesAndNewlines)
                // In full for what is asked about.
                if !synopsis.isEmpty {
                    line += ": " + (inside?.contains(node.id) == true ? synopsis : Self.cut(synopsis, to: 200))
                }
                outline.append(line)
                add(node.children, depth: depth + 1)
            }
        }
        add(project.outline, depth: 0)

        let bodies = chosen.map { item in
            (name: name(item), text: Self.text(texts[item.id] ?? [], in: project))
        }.filter { !$0.text.isEmpty }
        let total = bodies.reduce(0) { $0 + $1.text.count }
        let draft = bodies.map { body in
            let share = total <= limit ? body.text.count : body.text.count * limit / max(total, 1)
            let shown = Self.cut(body.text, to: share)
            return "## \(body.name)\n\(shown)"
                + (share < body.text.count ? "\n(The rest of this section isn't shown.)" : "")
        }

        let gathered = project.gathered(for: part, texts: texts).compactMap { one -> String? in
            let material = one.material
            let source = [material.title, material.author].compactMap(\.self).joined(separator: ", ")
            let note = Self.cut(material.text.value, to: 800)
            switch material.kind {
            case .note: return note.isEmpty ? nil : "- The user's note: \(note)"
            case .mark:
                return "- Highlight in \(source) (\(one.isUsed ? "quoted in the draft" : "not quoted yet")): "
                    + "\u{201C}\(Self.cut(material.quote ?? "", to: 800))\u{201D}"
                    + (note.isEmpty ? "" : " The user's note on it: \(note)")
            case .source, .book, nil:
                return "- Source (\(one.isUsed ? "cited in the draft" : "not cited yet")): "
                    + Self.cut(material.quote ?? source, to: 300)
            }
        }

        var parts = ["Project: \(project.title.value) (\(project.form == .book ? "a book" : "an essay"))"]
        parts.append("Outline:\n" + Self.cut(outline.joined(separator: "\n"), to: 8_000))
        parts.append(draft.isEmpty
            ? "Nothing is written here yet." : "The draft:\n" + draft.joined(separator: "\n\n"))
        parts.append(gathered.isEmpty
            ? "Nothing was gathered for this." : "Gathered for it:\n" + Self.cut(gathered.joined(separator: "\n"), to: 10_000))
        text = parts.joined(separator: "\n\n")
        subject = Self.cut(
            (part.flatMap { project.items[$0] }.map { [name($0), $0.synopsis.value] } ?? [project.title.value])
                .filter { !$0.isEmpty }.joined(separator: ". "), to: 500
        )
    }

    /// A text with its notes in brackets.
    private static func text(_ blocks: [DraftBlock], in project: WritingProject) -> String {
        func words(_ spans: [DraftSpan]) -> String {
            spans.map { span in
                if let citation = span.citation {
                    return project.sources[citation.source]?.forms
                        .spans(isFirst: false, pages: citation.pages).map(\.text).joined() ?? citation.text
                }
                if let note = span.note { return " [note: \(note.map(words).joined(separator: " "))]" }
                return span.text
            }.joined()
        }
        return blocks.map { ($0.kind == .quotation ? "> " : "") + words($0.spans) }
            .filter { $0.contains { !$0.isWhitespace } }.joined(separator: "\n")
    }

    private static func cut(_ text: String, to limit: Int) -> String {
        text.count <= limit ? text : text.prefix(max(0, limit)) + "\u{2026}"
    }
}

/// Something gathered, and whether the draft makes use of it.
public struct GatheredMaterial: Equatable, Sendable, Identifiable {
    public let material: ProjectMaterial
    /// A source is used if it is cited, and a highlight if some of it is
    /// quoted. Always false for a note of the user's own, which can't be
    /// told.
    public let isUsed: Bool
    public var id: UUID { material.id }
}

extension WritingProject {
    /// What was gathered for a section and those inside it, or for the whole
    /// project, oldest first.
    public func gathered(for part: UUID?, texts: [UUID: [DraftBlock]]) -> [GatheredMaterial] {
        let inside = part.map { below($0) }
        let materials = inside.map { $0.flatMap { self.materials(for: $0) } }
            ?? (self.materials(for: nil) + itemsInOrder.flatMap { self.materials(for: $0.id) })
        let blocks = (inside ?? itemsInOrder.map(\.id)).map { texts[$0] ?? [] }
        let cited = Set(blocks.flatMap(\.citations).map(\.source))
        let quotations = blocks.flatMap(\.quotations)
        return materials.map { material in
            let isUsed = switch material.kind {
            case .mark:
                material.quote.map { quote in
                    let passage = QuotableText(paragraphs: [quote])
                    return quotations.contains { passage.find($0.text) != .missing }
                } ?? false
            case .note: false
            case .book, .source, nil: material.sourceID.map(cited.contains) ?? false
            }
            return GatheredMaterial(material: material, isUsed: isUsed)
        }
    }
}
