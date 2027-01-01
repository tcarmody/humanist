import Foundation

/// A draft taken apart at its headings, before it becomes a project.
public struct DraftSection: Equatable, Sendable, Identifiable {
    public let id: UUID
    public var title: String
    /// The text up to the next heading.
    public var blocks: [DraftBlock]
    public var children: [DraftSection]
    /// Text from before the first heading, named by its first words.
    public private(set) var isOpening = false

    public init(_ title: String, _ blocks: [DraftBlock] = [], children: [DraftSection] = []) {
        id = UUID()
        self.title = title
        self.blocks = blocks
        self.children = children
    }

    /// Without the ids, which are new each time.
    public static func == (a: Self, b: Self) -> Bool {
        a.title == b.title && a.blocks == b.blocks && a.children == b.children
    }

    /// This section and everything below it.
    public var all: [DraftSection] { [self] + children.flatMap(\.all) }

    /// The words here and below.
    public var wordCount: Int { all.reduce(0) { $0 + $1.blocks.wordCount } }

    // MARK: - Taking apart

    /// Sections by heading, `depth` levels deep. Lower headings stay in the
    /// text. What comes before the first heading is a section of its own.
    public static func sections(of blocks: [DraftBlock], depth: Int = 3) -> [DraftSection] {
        // A file may skip levels, or begin at the second.
        let levels = Set(blocks.compactMap(\.headingLevel)).sorted().prefix(depth)
        func sections(_ blocks: ArraySlice<DraftBlock>, _ levels: ArraySlice<Int>) -> (
            text: [DraftBlock], sections: [DraftSection]
        ) {
            guard let level = levels.first else { return (Array(blocks), []) }
            let starts = blocks.indices.filter { blocks[$0].headingLevel == level }
            let before = blocks[blocks.startIndex..<(starts.first ?? blocks.endIndex)]
            // Sections of a lower level can come first, or be all there are.
            var (text, found) = sections(before, levels.dropFirst())
            for (number, start) in starts.enumerated() {
                let end = number + 1 < starts.count ? starts[number + 1] : blocks.endIndex
                let inner = sections(blocks[(start + 1)..<end], levels.dropFirst())
                found.append(DraftSection(
                    title(of: blocks[start]), inner.text, children: inner.sections
                ))
            }
            return (text, found)
        }
        let (text, found) = sections(blocks[...], levels[...])
        return text.isEmpty ? found : [opening(text)] + found
    }

    private static func title(of heading: DraftBlock) -> String {
        heading.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The first words, for text without a heading.
    private static func opening(_ blocks: [DraftBlock]) -> DraftSection {
        let words = (blocks.first { !$0.text.isEmpty }?.text ?? "").split(whereSeparator: \.isWhitespace)
        var section = DraftSection(
            words.prefix(6).joined(separator: " ") + (words.count > 6 ? "…" : ""), blocks
        )
        section.isOpening = true
        return section
    }

    /// A draft whose only top heading is its title.
    public static func withoutTitle(
        _ sections: [DraftSection]
    ) -> (title: String?, sections: [DraftSection]) {
        guard sections.count == 1, let only = sections.first, !only.children.isEmpty else {
            return (nil, sections)
        }
        let opening = only.blocks.isEmpty
            ? [] : [opening(only.blocks)]
        return (only.title, opening + only.children)
    }
}

extension WritingProject {

    /// Add sections to the outline. Returns the text of each new item, to be
    /// saved with the project. With `asSynopses` the words are what the
    /// section will be about, as in a proposal, and not its text.
    public mutating func add(
        _ sections: [DraftSection], under parent: UUID? = nil, asSynopses: Bool, by mac: String
    ) -> [UUID: [DraftBlock]] {
        var texts: [UUID: [DraftBlock]] = [:]
        for section in sections {
            let synopsis = asSynopses
                ? section.blocks.map(\.text).joined(separator: "\n\n") : ""
            let id = add(section.title, synopsis: synopsis, under: parent, by: mac)
            if !asSynopses, !section.blocks.isEmpty { texts[id] = section.blocks }
            texts.merge(
                add(section.children, under: id, asSynopses: asSynopses, by: mac)
            ) { first, _ in first }
        }
        return texts
    }

    /// What an exported file has for sections without text.
    public enum Unwritten: Sendable {
        case leaveOut, title, titleAndSynopsis
    }

    /// The whole draft, or one part of it, with the titles as headings.
    public func draft(
        of part: UUID? = nil, texts: [UUID: [DraftBlock]], unwritten: Unwritten
    ) -> [DraftBlock] {
        let drafting = Drafting(texts: texts, unwritten: unwritten)
        let nodes = part.map { node($0).map { [$0] } ?? [] } ?? outline
        return nodes.flatMap { drafting.blocks($0, level: 1) }
    }

    func node(_ id: UUID) -> Node? {
        func find(_ nodes: [Node]) -> Node? {
            for node in nodes {
                if node.id == id { return node }
                if let found = find(node.children) { return found }
            }
            return nil
        }
        return find(outline)
    }

    /// Puts sections and their titles together.
    struct Drafting {
        let texts: [UUID: [DraftBlock]]
        let unwritten: Unwritten

        func includes(_ node: Node) -> Bool { unwritten != .leaveOut || isWritten(node) }

        private func isWritten(_ node: Node) -> Bool {
            texts[node.id]?.isEmpty == false || node.children.contains(where: isWritten)
        }

        /// The section with its title and everything inside it.
        func blocks(_ node: Node, level: Int) -> [DraftBlock] {
            guard includes(node) else { return [] }
            return [DraftBlock(.heading(level), node.item.title.value)]
                + text(of: node, level: level) + children(of: node, level: level)
        }

        func children(of node: Node, level: Int) -> [DraftBlock] {
            node.children.flatMap { blocks($0, level: min(level + 1, 6)) }
        }

        /// The section's own text. `level` is that of its title.
        func text(of node: Node, level: Int) -> [DraftBlock] {
            let text = texts[node.id] ?? []
            let synopsis = node.item.synopsis.value
            if text.isEmpty, unwritten == .titleAndSynopsis {
                return synopsis.split(separator: "\n").map {
                    DraftBlock(.paragraph, [DraftSpan(String($0), .italic)])
                }
            }
            // Headings inside a section go below its own.
            let top = text.compactMap(\.headingLevel).min() ?? 1
            return text.map { block in
                guard let own = block.headingLevel else { return block }
                return DraftBlock(.heading(min(level + 1 + own - top, 6)), block.spans)
            }
        }
    }
}
