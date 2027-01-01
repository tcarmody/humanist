import Foundation

/// A project, or a part of it, as it goes into a file.
public struct Manuscript: Sendable {

    /// Something that begins on a new page: a chapter, or a whole essay.
    public struct Piece: Sendable {
        /// Nil in an essay.
        public var place: BookPlace?
        /// Nil for a whole essay, which goes by the project's title, and for
        /// a page that shows none.
        public var title: String?
        /// Of its title. Headings in the text go below it.
        public var level: Int
        public var blocks: [DraftBlock]

        /// "Chapter 3", if that has to be added to the title.
        var label: String? { place?.isNumberInTitle == true ? nil : place?.label }
    }

    /// Of the project or of the part, always the same for the same one.
    public var id: UUID
    public var title: String
    public var author: String
    /// Has a title page. Without it, a whole essay has its title above the
    /// text.
    public var hasTitlePage: Bool
    public var hasContents: Bool
    /// Notes are counted from 1 in each piece of a book.
    public var isBook: Bool
    public var pieces: [Piece]
    /// One reference to a paragraph.
    public var bibliography: [[DraftSpan]]

    /// The pieces that come before the contents, and the others.
    var opening: ArraySlice<Piece> { pieces.prefix { $0.place?.role == .page } }
    var rest: ArraySlice<Piece> { pieces.dropFirst(opening.count) }
}

extension WritingProject {

    public enum BibliographyChoice: Sendable {
        case none, cited
        /// Everything that was gathered for the project too.
        case all
    }

    /// The whole project, or `part` of it, ready to be written to a file.
    public func manuscript(
        of part: UUID? = nil, texts: [UUID: [DraftBlock]], unwritten: Unwritten,
        isNumbered: Bool = true, hasContents: Bool = true, bibliography: BibliographyChoice = .cited
    ) -> Manuscript {
        let places = bookPlaces
        let drafting = Drafting(texts: texts, unwritten: unwritten)
        let isWhole = part == nil
        var pieces: [Manuscript.Piece] = []

        func add(_ node: Node, level: Int) {
            guard drafting.includes(node) else { return }
            var place = places[node.id]
            if !isNumbered, let old = place {
                place = BookPlace(role: old.role, number: nil, isNumberInTitle: false)
            }
            let isPart = place?.role == .part, hasTitle = place?.role != .page
            let inner = drafting.text(of: node, level: level)
                + (isPart ? [] : drafting.children(of: node, level: level))
            if hasTitle || !inner.isEmpty {
                pieces.append(.init(
                    place: place, title: hasTitle ? node.item.title.value : nil,
                    level: level, blocks: inner
                ))
            }
            if isPart { for child in node.children { add(child, level: level + 1) } }
        }

        if isWhole, form == .essay {
            pieces = [.init(
                place: nil, title: nil, level: 0,
                blocks: outline.flatMap { drafting.blocks($0, level: 1) }
            )]
        } else {
            for node in part.map({ node($0).map { [$0] } ?? [] }) ?? outline { add(node, level: 1) }
        }

        // A source is cited in full once in the whole file.
        let blocks = pieces.flatMap(\.blocks)
        var finished = blocks.withCitations(from: sources)[...]
        for index in pieces.indices {
            let count = pieces[index].blocks.count
            pieces[index].blocks = Array(finished.prefix(count))
            finished = finished.dropFirst(count)
        }
        let isBook = form == .book && (isWhole || pieces.count > 1)
        return Manuscript(
            id: part ?? id,
            title: part.flatMap { items[$0]?.title.value } ?? title.value, author: author.value,
            hasTitlePage: isBook && isWhole, hasContents: isBook && isWhole && hasContents,
            isBook: isBook, pieces: pieces,
            bibliography: bibliography == .none ? []
                : self.bibliography(of: blocks.citations, isComplete: bibliography == .all).map(\.text)
        )
    }
}
