import Foundation

/// A value with the time and the Mac it was set on. Of two, the later one
/// counts, on every Mac.
public struct Stamped<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    public private(set) var value: Value
    /// Seconds since 1970. Kept as a number, because dates in JSON lose
    /// what is less than a second.
    public private(set) var at: Double
    public private(set) var by: String

    public init(_ value: Value, by mac: String, at: Double = Date().timeIntervalSince1970) {
        self.value = value
        self.at = at
        by = mac
    }

    /// Later than the value before, even if that came from a Mac whose clock
    /// is ahead.
    public mutating func set(_ new: Value, by mac: String) {
        guard new != value else { return }
        self = Stamped(new, by: mac, at: max(Date().timeIntervalSince1970, at + 0.001))
    }

    mutating func merge(_ other: Self) {
        if (other.at, other.by) > (at, by) { self = other }
    }
}

/// For values that files from older versions don't have.
extension Optional {
    mutating func merge<Value>(_ other: Self) where Wrapped == Stamped<Value> {
        guard let other else { return }
        if self == nil { self = other } else { self?.merge(other) }
    }
}

/// One part, chapter or section.
public struct OutlineItem: Codable, Equatable, Sendable, Identifiable {

    public enum Status: String, CaseIterable, Sendable {
        case toDo, drafted, revised, done
    }

    /// Where the item is. One value, so that a move is never half merged.
    public struct Place: Codable, Equatable, Sendable {
        public var parent: UUID?
        /// Among the items with the same parent.
        public var rank: Double
    }

    public let id: UUID
    public var title: Stamped<String>
    public var synopsis: Stamped<String>
    /// A `Status`, kept as text so that a later version can add one.
    public var statusName: Stamped<String>
    /// Words to aim for.
    public var target: Stamped<Int?>
    /// A `BookRole`, once the user has chosen one. Not in older files.
    var roleName: Stamped<String>?
    public internal(set) var place: Stamped<Place>
    public internal(set) var isDeleted: Stamped<Bool>

    public var status: Status { Status(rawValue: statusName.value) ?? .toDo }

    init(id: UUID = UUID(), title: String, synopsis: String, place: Place, by mac: String) {
        self.id = id
        self.title = Stamped(title, by: mac)
        self.synopsis = Stamped(synopsis, by: mac)
        statusName = Stamped(Status.toDo.rawValue, by: mac)
        target = Stamped(nil, by: mac)
        self.place = Stamped(place, by: mac)
        isDeleted = Stamped(false, by: mac)
    }

    mutating func merge(_ other: OutlineItem) {
        title.merge(other.title)
        synopsis.merge(other.synopsis)
        statusName.merge(other.statusName)
        target.merge(other.target)
        roleName.merge(other.roleName)
        place.merge(other.place)
        isDeleted.merge(other.isDeleted)
    }
}

/// Something gathered for the project: a book, a passage marked in one, or a
/// note of the user's own.
public struct ProjectMaterial: Codable, Equatable, Sendable, Identifiable {

    public enum Kind: String, Sendable { case book, mark, note, source }

    public let id: UUID
    /// A `Kind`, as text for the same reason as an item's status.
    public let kindName: String
    /// The library's id for the book.
    public var bookID: UUID?
    /// The mark in that book.
    public var markID: UUID?
    /// Title and author, kept in case the book leaves the library, and for
    /// sources that aren't in it.
    public var title: String?
    public var author: String?
    /// The passage as it was marked, or a reference as it was imported.
    public var quote: String?
    /// What the user wrote about it.
    public var text: Stamped<String>
    /// The part of the outline it is for. Nil for the whole project.
    public var item: Stamped<UUID?>
    public internal(set) var isDeleted: Stamped<Bool>

    public var kind: Kind? { Kind(rawValue: kindName) }

    public init(
        _ kind: Kind, for item: UUID?, bookID: UUID? = nil, markID: UUID? = nil,
        title: String? = nil, author: String? = nil, quote: String? = nil,
        text: String = "", by mac: String
    ) {
        id = UUID()
        kindName = kind.rawValue
        self.bookID = bookID
        self.markID = markID
        self.title = title
        self.author = author
        self.quote = quote
        self.text = Stamped(text, by: mac)
        self.item = Stamped(item, by: mac)
        isDeleted = Stamped(false, by: mac)
    }

    mutating func merge(_ other: ProjectMaterial) {
        text.merge(other.text)
        item.merge(other.item)
        isDeleted.merge(other.isDeleted)
        bookID = bookID ?? other.bookID
    }
}

/// An essay or a book being written: its outline and what has been gathered
/// for it. The text of each section is a file of its own.
///
/// Every value knows when it was set, so two Macs that changed different
/// things, or the same thing, always end up with the same project.
public struct WritingProject: Codable, Equatable, Sendable, Identifiable {

    public private(set) var id: UUID
    public var title: Stamped<String>
    public var author: Stamped<String>
    public var target: Stamped<Int?>
    /// A `Form`, once the user has chosen one.
    var formName: Stamped<String>?
    public var isDeleted: Stamped<Bool>
    public private(set) var items: [UUID: OutlineItem] = [:]
    public private(set) var materials: [UUID: ProjectMaterial] = [:]
    /// What the project cites or has gathered, as it is written in notes and
    /// the bibliography.
    public internal(set) var sources: [UUID: CitedSource] = [:]

    public init(title: String, author: String = "", by mac: String) {
        id = UUID()
        self.title = Stamped(title, by: mac)
        self.author = Stamped(author, by: mac)
        target = Stamped(nil, by: mac)
        isDeleted = Stamped(false, by: mac)
    }

    /// The same project as another one. What is in it keeps its ids.
    func copy() -> WritingProject {
        var copy = self
        copy.id = UUID()
        return copy
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, author, target, formName, isDeleted, items, materials, sources
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        title = try values.decode(Stamped<String>.self, forKey: .title)
        author = try values.decode(Stamped<String>.self, forKey: .author)
        target = try values.decode(Stamped<Int?>.self, forKey: .target)
        formName = try values.decodeIfPresent(Stamped<String>.self, forKey: .formName)
        isDeleted = try values.decode(Stamped<Bool>.self, forKey: .isDeleted)
        for item in try values.decode([OutlineItem].self, forKey: .items) { items[item.id] = item }
        for material in try values.decode([ProjectMaterial].self, forKey: .materials) {
            materials[material.id] = material
        }
        // Not in files from before there were citations.
        for source in try values.decodeIfPresent([CitedSource].self, forKey: .sources) ?? [] {
            sources[source.id] = source
        }
    }

    /// Lists in a fixed order, so that the same project is the same file.
    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(title, forKey: .title)
        try values.encode(author, forKey: .author)
        try values.encode(target, forKey: .target)
        try values.encodeIfPresent(formName, forKey: .formName)
        try values.encode(isDeleted, forKey: .isDeleted)
        try values.encode(items.values.sorted { $0.id.uuidString < $1.id.uuidString }, forKey: .items)
        try values.encode(
            materials.values.sorted { $0.id.uuidString < $1.id.uuidString }, forKey: .materials
        )
        try values.encode(
            sources.values.sorted { $0.id.uuidString < $1.id.uuidString }, forKey: .sources
        )
    }

    /// Take in another Mac's copy.
    public mutating func merge(_ other: WritingProject) {
        guard other.id == id else { return }
        title.merge(other.title)
        author.merge(other.author)
        target.merge(other.target)
        formName.merge(other.formName)
        isDeleted.merge(other.isDeleted)
        for (id, item) in other.items {
            var merged = items[id] ?? item
            merged.merge(item)
            items[id] = merged
        }
        for (id, material) in other.materials {
            var merged = materials[id] ?? material
            merged.merge(material)
            materials[id] = merged
        }
        for (id, source) in other.sources {
            var merged = sources[id] ?? source
            merged.merge(source)
            sources[id] = merged
        }
    }

    // MARK: - Outline

    public struct Node: Identifiable, Equatable, Sendable {
        public let item: OutlineItem
        public var children: [Node]
        public var id: UUID { item.id }

        /// This item and everything below it, in reading order.
        public var all: [OutlineItem] { [item] + children.flatMap(\.all) }
    }

    /// The outline from the top. An item whose parent is gone, or that two
    /// Macs moved into each other, is put at the top level: nothing the user
    /// didn't delete is ever hidden.
    public var outline: [Node] {
        let living = items.values.filter { !$0.isDeleted.value }
        let ids = Set(living.map(\.id))
        var children: [UUID?: [OutlineItem]] = [:]
        for item in living {
            let parent = item.place.value.parent
            children[parent.flatMap { ids.contains($0) ? $0 : nil }, default: []].append(item)
        }
        var placed: Set<UUID> = []
        func nodes(under parent: UUID?) -> [Node] {
            Self.inOrder(children[parent] ?? []).compactMap { item in
                guard placed.insert(item.id).inserted else { return nil }
                return Node(item: item, children: nodes(under: item.id))
            }
        }
        var top = nodes(under: nil)
        for item in Self.inOrder(living) where !placed.contains(item.id) {
            placed.insert(item.id)
            top.append(Node(item: item, children: nodes(under: item.id)))
        }
        return top
    }

    private static func inOrder(_ items: some Sequence<OutlineItem>) -> [OutlineItem] {
        items.sorted {
            ($0.place.value.rank, $0.id.uuidString) < ($1.place.value.rank, $1.id.uuidString)
        }
    }

    /// Every item in reading order.
    public var itemsInOrder: [OutlineItem] { outline.flatMap(\.all) }

    /// The items directly under this one, or at the top.
    public func children(of parent: UUID?) -> [OutlineItem] {
        func find(_ nodes: [Node]) -> [Node]? {
            for node in nodes {
                if node.id == parent { return node.children }
                if let found = find(node.children) { return found }
            }
            return nil
        }
        let outline = outline
        return (parent == nil ? outline : find(outline) ?? []).map(\.item)
    }

    @discardableResult
    public mutating func add(
        _ title: String, synopsis: String = "", under parent: UUID? = nil,
        at index: Int? = nil, by mac: String
    ) -> UUID {
        let rank = rank(under: parent, at: index, moving: nil, by: mac)
        let item = OutlineItem(
            title: title, synopsis: synopsis, place: .init(parent: parent, rank: rank), by: mac
        )
        items[item.id] = item
        return item.id
    }

    public mutating func change(_ id: UUID, _ change: (inout OutlineItem) -> Void) {
        guard var item = items[id] else { return }
        change(&item)
        items[id] = item
    }

    /// Move an item with everything below it. `index` counts the items that
    /// will be beside it, without the item itself. Returns false if it would
    /// end up inside itself.
    @discardableResult
    public mutating func move(
        _ id: UUID, under parent: UUID?, at index: Int? = nil, by mac: String
    ) -> Bool {
        guard items[id] != nil else { return false }
        if let parent, below(id).contains(parent) { return false }
        let rank = rank(under: parent, at: index, moving: id, by: mac)
        items[id]?.place.set(.init(parent: parent, rank: rank), by: mac)
        return true
    }

    /// Delete an item with everything below it.
    public mutating func delete(_ id: UUID, by mac: String) {
        for id in below(id) { items[id]?.isDeleted.set(true, by: mac) }
    }

    public mutating func restore(_ ids: some Sequence<UUID>, by mac: String) {
        for id in ids { items[id]?.isDeleted.set(false, by: mac) }
    }

    /// Put items back where they were in an earlier copy.
    public mutating func putBack(_ ids: [UUID], as earlier: WritingProject, by mac: String) {
        for id in ids {
            if let place = earlier.items[id]?.place.value { items[id]?.place.set(place, by: mac) }
        }
    }

    /// The item and everything below it.
    public func below(_ id: UUID) -> [UUID] {
        func find(_ nodes: [Node]) -> Node? {
            for node in nodes {
                if node.id == id { return node }
                if let found = find(node.children) { return found }
            }
            return nil
        }
        return find(outline)?.all.map(\.id) ?? []
    }

    /// A rank between the neighbors, so that only the moved item changes.
    private mutating func rank(
        under parent: UUID?, at index: Int?, moving id: UUID?, by mac: String
    ) -> Double {
        let siblings = children(of: parent).filter { $0.id != id }
        let index = min(max(index ?? siblings.count, 0), siblings.count)
        let before = index > 0 ? siblings[index - 1].place.value.rank : nil
        let after = index < siblings.count ? siblings[index].place.value.rank : nil
        switch (before, after) {
        case (nil, nil): return 0
        case (let before?, nil): return before + 1
        case (nil, let after?): return after - 1
        case (let before?, let after?):
            let middle = (before + after) / 2
            if before < middle, middle < after { return middle }
            // No room left, after some fifty moves to one spot, or two Macs
            // chose the same rank. Number them again.
            for (number, sibling) in siblings.enumerated() {
                items[sibling.id]?.place.set(
                    .init(parent: parent, rank: Double(number)), by: mac
                )
            }
            return Double(index) - 0.5
        }
    }

    // MARK: - Materials

    /// What was gathered for an item, or for the whole project. Oldest first.
    public func materials(for item: UUID?) -> [ProjectMaterial] {
        let living = Set(items.values.filter { !$0.isDeleted.value }.map(\.id))
        return materials.values.filter { material in
            // Of a deleted section, it goes back to the project.
            !material.isDeleted.value
                && material.item.value.flatMap { living.contains($0) ? $0 : nil } == item
        }.sorted { ($0.item.at, $0.id.uuidString) < ($1.item.at, $1.id.uuidString) }
    }

    public var allMaterials: [ProjectMaterial] {
        materials.values.filter { !$0.isDeleted.value }
    }

    /// The library books the project draws on.
    public var bookIDs: Set<UUID> { Set(allMaterials.compactMap(\.bookID)) }

    /// Whether the same thing was gathered for the same place.
    public func has(_ material: ProjectMaterial) -> Bool {
        allMaterials.contains {
            $0.kindName == material.kindName && $0.item.value == material.item.value
                && $0.bookID == material.bookID && $0.markID == material.markID
                && $0.quote == material.quote && $0.text.value == material.text.value
        }
    }

    public mutating func add(_ material: ProjectMaterial) { materials[material.id] = material }

    public mutating func change(material id: UUID, _ change: (inout ProjectMaterial) -> Void) {
        guard var material = materials[id] else { return }
        change(&material)
        materials[id] = material
    }

    public mutating func delete(material id: UUID, by mac: String) {
        materials[id]?.isDeleted.set(true, by: mac)
    }
}
